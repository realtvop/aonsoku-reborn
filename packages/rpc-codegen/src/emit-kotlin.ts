import type { ContractIR, Field, Model, RpcIR, ValueType } from "./ir.ts";

const sdkPackage = "github.realtvop.aonsoku.sdk.rpc";

function quoted(value: string): string {
  const escaped = Array.from(value, (character) => {
    if (character === '"' || character === "\\" || character === "$") {
      return `\\${character}`;
    }
    const code = character.charCodeAt(0);
    if (code >= 32 && code <= 126) return character;
    return character
      .split("")
      .map((unit) => `\\u${unit.charCodeAt(0).toString(16).padStart(4, "0")}`)
      .join("");
  }).join("");
  return `"${escaped}"`;
}

function kotlinType(type: ValueType, modelPackage?: string): string {
  // Qualify types inside models so a nested variant cannot shadow another type.
  const kotlin = modelPackage ? "kotlin." : "";
  const collections = modelPackage ? "kotlin.collections." : "";
  const rpc = modelPackage ? `${modelPackage}.` : "";
  switch (type.kind) {
    case "string":
      return `${kotlin}String`;
    case "number":
      return `${kotlin}Double`;
    case "int":
      return `${kotlin}Long`;
    case "boolean":
      return `${kotlin}Boolean`;
    case "void":
      return modelPackage ? `${sdkPackage}.RpcVoid` : "RpcVoid";
    case "bytes":
      return modelPackage
        ? `@Serializable(with = ${rpc}RpcBase64Serializer::class) kotlin.ByteArray`
        : "ByteArray";
    case "nullable":
      return `${kotlinType(type.value, modelPackage)}?`;
    case "array":
      return `${collections}List<${kotlinType(type.value, modelPackage)}>`;
    case "record":
      return `${collections}Map<${kotlin}String, ${kotlinType(type.value, modelPackage)}>`;
    case "model":
      return `${rpc}${type.name}`;
  }
}

function serializer(type: ValueType): string {
  switch (type.kind) {
    case "nullable":
      return `${serializer(type.value)}.nullable`;
    case "array":
      return `ListSerializer(${serializer(type.value)})`;
    case "record":
      return `MapSerializer(String.serializer(), ${serializer(type.value)})`;
    case "bytes":
      return "RpcBase64Serializer";
    default:
      return `${kotlinType(type)}.serializer()`;
  }
}

function fieldDeclaration(
  field: Field,
  indent: string,
  modelPackage: string,
): string[] {
  const type = kotlinType(field.type, modelPackage);
  const optional = field.optional && field.type.kind !== "nullable" ? "?" : "";
  return [
    `${indent}@SerialName(${quoted(field.key)})`,
    `${indent}val ${field.name}: ${type}${optional}${field.optional ? " = null" : ""},`,
  ];
}

function emitModel(model: Model, modelPackage: string): string[] {
  if (model.kind === "struct") {
    if (!model.fields.length)
      return ["@Serializable", `data object ${model.name}`];
    return [
      "@Serializable",
      `data class ${model.name}(`,
      ...model.fields.flatMap((field) =>
        fieldDeclaration(field, "    ", modelPackage),
      ),
      ")",
    ];
  }
  if (model.kind === "literal") {
    return [
      "@Serializable",
      `enum class ${model.name} {`,
      ...model.variants.flatMap(({ name, tag }) => [
        `    @SerialName(${quoted(tag)})`,
        `    ${name},`,
      ]),
      "}",
    ];
  }
  return [
    "@Serializable",
    '@JsonClassDiscriminator("_tag")',
    `sealed interface ${model.name} {`,
    ...model.variants.flatMap(({ name, tag, fields }) => [
      "    @Serializable",
      `    @SerialName(${quoted(tag)})`,
      ...(fields.length
        ? [
            `    data class ${name}(`,
            ...fields.flatMap((field) =>
              fieldDeclaration(field, "        ", modelPackage),
            ),
            `    ) : ${model.name}`,
          ]
        : [`    data object ${name} : ${model.name}`]),
    ]),
    "}",
  ];
}

function emitException(error: NonNullable<RpcIR["error"]>): string[] {
  const name = error.exception;
  const model = error.type.name;
  return [
    "",
    `@Serializable(with = ${name}.Serializer::class)`,
    `class ${name}(val error: ${model}) : RuntimeException(error.toString()) {`,
    `    object Serializer : KSerializer<${name}> {`,
    `        private val delegate = ${model}.serializer()`,
    "        override val descriptor: SerialDescriptor = delegate.descriptor",
    `        override fun serialize(encoder: Encoder, value: ${name}) =`,
    "            encoder.encodeSerializableValue(delegate, value.error)",
    `        override fun deserialize(decoder: Decoder): ${name} =`,
    `            ${name}(decoder.decodeSerializableValue(delegate))`,
    "    }",
    "}",
  ];
}

function signature(rpc: RpcIR, host: boolean): string {
  const payload =
    rpc.payload.type.kind === "void"
      ? []
      : [`payload: ${kotlinType(rpc.payload.type)}`];
  const result = kotlinType(rpc.success.type);
  if (rpc.stream) {
    if (!host) return `fun ${rpc.name}(${payload.join(", ")}): Flow<${result}>`;
    payload.push(`emit: suspend (List<${result}>) -> Unit`);
  }
  return `suspend fun ${rpc.name}(${payload.join(", ")}): ${rpc.stream || result === "RpcVoid" ? "Unit" : result}`;
}

function emitClientMethod(rpc: RpcIR): string[] {
  const callArgs = [
    `tag = ${quoted(rpc.tag)}`,
    `payload = ${rpc.payload.type.kind === "void" ? "RpcVoid" : "payload"}`,
    `payloadSerializer = ${serializer(rpc.payload.type)}`,
    `${rpc.stream ? "item" : "success"}Serializer = ${serializer(rpc.success.type)}`,
  ];
  if (rpc.error)
    callArgs.push(`errorSerializer = ${rpc.error.exception}.Serializer`);
  const returnsUnit = !rpc.stream && rpc.success.type.kind === "void";
  return [
    `    ${signature(rpc, false)} ${returnsUnit ? "{" : "="}`,
    `        client.${rpc.stream ? "callStream" : "callUnary"}(`,
    ...callArgs.map((arg) => `            ${arg},`),
    "        )",
    ...(returnsUnit ? ["    }"] : []),
  ];
}

function emitCoreClient(core: ContractIR["core"]): string[] {
  const grouped = core.standaloneName === undefined;
  return [
    ...(grouped
      ? [
          "class CoreRpcClient(client: EffectRpcClient) {",
          ...core.groups.map(
            ({ name, member }) => `    val ${member} = ${name}(client)`,
          ),
          "}",
        ]
      : []),
    ...core.groups.flatMap(({ name, rpcs }) => [
      "",
      `class ${name}(private val client: EffectRpcClient) {`,
      ...rpcs.flatMap((rpc) => [...emitClientMethod(rpc), ""]),
      "}",
    ]),
  ];
}

function emitRegistration(rpc: RpcIR, service: string): string[] {
  const hasPayload = rpc.payload.type.kind !== "void";
  const args = [
    `tag = ${quoted(rpc.tag)}`,
    `payloadSerializer = ${serializer(rpc.payload.type)}`,
    `${rpc.stream ? "item" : "success"}Serializer = ${serializer(rpc.success.type)}`,
  ];
  if (rpc.error) {
    args.push(`errorType = ${rpc.error.exception}::class.java`);
    args.push(`errorSerializer = ${rpc.error.exception}.Serializer`);
  }
  const callArgs = hasPayload ? ["payload"] : [];
  if (rpc.stream) callArgs.push("emit");
  const register = rpc.stream ? "registerStream" : "registerUnary";
  const parameters = [hasPayload ? "payload" : "_"];
  if (rpc.stream) parameters.push("emit");
  return [
    `        server.${register}(`,
    ...args.map((arg) => `            ${arg},`),
    `        ) { ${parameters.join(", ")} ->`,
    `            ${service}.${rpc.name}(${callArgs.join(", ")})`,
    ...(!rpc.stream && rpc.success.type.kind === "void"
      ? ["            RpcVoid"]
      : []),
    "        }",
  ];
}

function emitHostDispatcher(host: ContractIR["host"]): string[] {
  // Optional (opt-in) services come last and default to null, so existing
  // positional calls keep compiling.
  const groups = [
    ...host.groups.filter((group) => !group.optional),
    ...host.groups.filter((group) => group.optional),
  ];
  return [
    ...host.groups.flatMap(({ name, rpcs }) => [
      `interface ${name} {`,
      ...rpcs.map((rpc) => `    ${signature(rpc, true)}`),
      "}",
      "",
    ]),
    `object ${host.standaloneName === undefined ? "HostRpcDispatcher" : `${host.standaloneName}HostDispatcher`} {`,
    "    fun register(",
    "        server: HostRpcServer,",
    ...groups.map(({ name, optional }) =>
      optional
        ? `        service${name}: ${name}? = null,`
        : `        service${name}: ${name},`,
    ),
    "    ) {",
    ...groups.flatMap(({ name, rpcs, optional }) => {
      const lines = rpcs.flatMap((rpc) =>
        emitRegistration(rpc, `service${name}`),
      );
      return optional
        ? [
            `        if (service${name} != null) {`,
            ...lines.map((line) => `    ${line}`),
            "        }",
          ]
        : lines;
    }),
    "    }",
    "}",
  ];
}

const modelImports = [
  "kotlinx.serialization.KSerializer",
  "kotlinx.serialization.SerialName",
  "kotlinx.serialization.Serializable",
  "kotlinx.serialization.descriptors.PrimitiveKind",
  "kotlinx.serialization.descriptors.PrimitiveSerialDescriptor",
  "kotlinx.serialization.descriptors.SerialDescriptor",
  "kotlinx.serialization.encoding.Decoder",
  "kotlinx.serialization.encoding.Encoder",
  "kotlinx.serialization.json.JsonClassDiscriminator",
];

const serializerImports = [
  "kotlinx.serialization.builtins.ListSerializer",
  "kotlinx.serialization.builtins.MapSerializer",
  "kotlinx.serialization.builtins.nullable",
  "kotlinx.serialization.builtins.serializer",
];

const base64Serializer = [
  "internal object RpcBase64Serializer : KSerializer<ByteArray> {",
  '    override val descriptor: SerialDescriptor = PrimitiveSerialDescriptor("RpcBase64", PrimitiveKind.STRING)',
  "    override fun serialize(encoder: Encoder, value: ByteArray) =",
  "        encoder.encodeString(Base64.encode(value))",
  "    override fun deserialize(decoder: Decoder): ByteArray =",
  "        Base64.decode(decoder.decodeString())",
  "}",
  "",
];

function emitModels(
  channel: ContractIR["core"],
  modelPackage: string,
): string[] {
  const errors = channel.groups.flatMap(({ rpcs }) =>
    rpcs.flatMap(({ error }) => (error ? emitException(error) : [])),
  );
  return [
    ...channel.models.flatMap((model) => [
      ...emitModel(model, modelPackage),
      "",
    ]),
    ...errors,
  ];
}

function source(
  packageName: string,
  imports: readonly string[],
  lines: readonly string[],
  models = false,
): string {
  return (
    [
      "// Generated by @aonsoku/rpc-codegen.",
      ...(models
        ? [
            "@file:OptIn(kotlinx.serialization.ExperimentalSerializationApi::class)",
            "",
          ]
        : []),
      `package ${packageName}`,
      "",
      ...imports.map((name) => `import ${name}`),
      "",
      ...lines,
    ]
      .join("\n")
      .trimEnd() + "\n"
  );
}

export function emitKotlin(
  contract: ContractIR,
  packageName = sdkPackage,
): Readonly<Record<string, string>> {
  if (!/^[a-zA-Z_]\w*(\.[a-zA-Z_]\w*)*$/.test(packageName)) {
    throw new TypeError("Expected a dot-separated Kotlin package name");
  }
  const sdkImports = (types: string[]) =>
    packageName === sdkPackage
      ? []
      : types.map((type) => `${sdkPackage}.${type}`);
  return {
    "CoreModels.generated.kt": source(
      packageName,
      ["kotlin.io.encoding.Base64", ...modelImports],
      [...base64Serializer, ...emitModels(contract.core, packageName)],
      true,
    ),
    "HostModels.generated.kt": source(
      packageName,
      modelImports,
      emitModels(contract.host, packageName),
      true,
    ),
    "CoreRpcClient.generated.kt": source(
      packageName,
      [
        ...sdkImports(["EffectRpcClient", "RpcVoid"]),
        "kotlinx.coroutines.flow.Flow",
        ...serializerImports,
      ],
      emitCoreClient(contract.core),
    ),
    "HostRpcDispatcher.generated.kt": source(
      packageName,
      [...sdkImports(["HostRpcServer", "RpcVoid"]), ...serializerImports],
      emitHostDispatcher(contract.host),
    ),
  };
}
