import {
  allocateName,
  type ContractIR,
  type Field,
  identifier,
  type Model,
  type RpcIR,
  type ValueType,
} from "./ir.ts";

function quoted(value: string): string {
  const escaped = Array.from(value, (character) => {
    if (character === '"' || character === "\\") return `\\${character}`;
    const code = character.codePointAt(0) ?? 0;
    if (code < 32 || code > 126) return `\\u{${code.toString(16)}}`;
    return character;
  }).join("");
  return `"${escaped}"`;
}

function swiftType(type: ValueType): string {
  switch (type.kind) {
    case "string":
      return "String";
    case "number":
      return "Double";
    case "int":
      return "Int64";
    case "boolean":
      return "Bool";
    case "void":
      return "RpcVoid";
    case "bytes":
      return "Data";
    case "nullable":
      return `${swiftType(type.value)}?`;
    case "array":
      return `[${swiftType(type.value)}]`;
    case "record":
      return `[String: ${swiftType(type.value)}]`;
    case "model":
      return type.name;
  }
}

function fieldType(field: Field): string {
  const type = swiftType(field.type);
  return field.optional && field.type.kind !== "nullable" ? `${type}?` : type;
}

function decodeField(field: Field, key: string): string {
  const optional =
    field.type.kind === "nullable" ? field.type.value : field.type;
  return field.optional
    ? `try container.decodeIfPresent(${swiftType(optional)}.self, forKey: .${key})`
    : `try container.decode(${swiftType(field.type)}.self, forKey: .${key})`;
}

function encodeField(field: Field, key: string, value: string): string {
  const method = field.optional ? "encodeIfPresent" : "encode";
  return `try container.${method}(${value}, forKey: .${key})`;
}

function emitStruct(name: string, fields: readonly Field[]): string {
  if (fields.length === 0) {
    return [
      `public struct ${name}: Codable, Sendable, Equatable {`,
      "    private enum CodingKeys: String, CodingKey { case unused }",
      "    public init() {}",
      "    public init(from decoder: Decoder) throws {",
      "        _ = try decoder.container(keyedBy: CodingKeys.self)",
      "    }",
      "    public func encode(to encoder: Encoder) throws {",
      "        _ = encoder.container(keyedBy: CodingKeys.self)",
      "    }",
      "}",
    ].join("\n");
  }
  const properties = fields.map(
    (field) => `    public let ${field.name}: ${fieldType(field)}`,
  );
  const parameters = fields.map(
    (field) =>
      `${field.name}: ${fieldType(field)}${field.optional ? " = nil" : ""}`,
  );
  return [
    `public struct ${name}: Codable, Sendable, Equatable {`,
    ...properties,
    "",
    `    public init(${parameters.join(", ")}) {`,
    ...fields.map(({ name }) => `        self.${name} = ${name}`),
    "    }",
    "",
    "    private enum CodingKeys: String, CodingKey {",
    ...fields.map(
      ({ key }, index) => `        case field${index} = ${quoted(key)}`,
    ),
    "    }",
    "",
    "    public init(from decoder: Decoder) throws {",
    "        let container = try decoder.container(keyedBy: CodingKeys.self)",
    ...fields.map(
      (field, index) =>
        `        self.${field.name} = ${decodeField(field, `field${index}`)}`,
    ),
    "    }",
    "",
    "    public func encode(to encoder: Encoder) throws {",
    "        var container = encoder.container(keyedBy: CodingKeys.self)",
    ...fields.map(
      (field, index) =>
        `        ${encodeField(field, `field${index}`, `self.${field.name}`)}`,
    ),
    "    }",
    "}",
  ].join("\n");
}

function emitModel(model: Model): string {
  if (model.kind === "struct") return emitStruct(model.name, model.fields);
  const caseNames = new Set<string>();
  const caseName = (name: string) =>
    allocateName(identifier(name, false), caseNames);
  if (model.kind === "literal") {
    return [
      `public enum ${model.name}: String, Codable, Sendable, Equatable {`,
      ...model.variants.map(
        ({ name, tag }) => `    case ${caseName(name)} = ${quoted(tag)}`,
      ),
      "}",
    ].join("\n");
  }
  const keys = [
    ...new Set(
      model.variants.flatMap(({ fields }) => fields.map(({ key }) => key)),
    ),
  ];
  const codingKey = (field: Field) => `field${keys.indexOf(field.key)}`;
  const cases = model.variants.map((variant) => {
    const fields = variant.fields.map(
      (field) =>
        `${field.name}: ${fieldType(field)}${field.optional ? " = nil" : ""}`,
    );
    const values = variant.fields.map((field, index) => `value${index}`);
    const name = caseName(variant.name);
    return {
      declaration: `    case ${name}${fields.length ? `(${fields.join(", ")})` : ""}`,
      decode: [
        `        case ${quoted(variant.tag)}:`,
        ...(fields.length
          ? [
              `            self = .${name}(`,
              ...variant.fields.map(
                (field, index) =>
                  `                ${field.name}: ${decodeField(field, codingKey(field))}${index < fields.length - 1 ? "," : ""}`,
              ),
              "            )",
            ]
          : [`            self = .${name}`]),
      ],
      encode: [
        fields.length
          ? `        case let .${name}(${values.join(", ")}):`
          : `        case .${name}:`,
        `            try container.encode(${quoted(variant.tag)}, forKey: .tag)`,
        ...variant.fields.map(
          (field, index) =>
            `            ${encodeField(field, codingKey(field), values[index])}`,
        ),
      ],
    };
  });
  const error = model.kind === "error" ? "Error, " : "";
  return [
    `public enum ${model.name}: ${error}Codable, Sendable, Equatable {`,
    ...cases.map(({ declaration }) => declaration),
    "",
    "    private enum CodingKeys: String, CodingKey {",
    '        case tag = "_tag"',
    ...keys.map((key, index) => `        case field${index} = ${quoted(key)}`),
    "    }",
    "",
    "    public init(from decoder: Decoder) throws {",
    "        let container = try decoder.container(keyedBy: CodingKeys.self)",
    "        let tag = try container.decode(String.self, forKey: .tag)",
    "        switch tag {",
    ...cases.flatMap(({ decode }) => decode),
    "        default:",
    "            throw DecodingError.dataCorruptedError(",
    '                forKey: .tag, in: container, debugDescription: "Unknown RPC discriminator: \\(tag)"',
    "            )",
    "        }",
    "    }",
    "",
    "    public func encode(to encoder: Encoder) throws {",
    "        var container = encoder.container(keyedBy: CodingKeys.self)",
    "        switch self {",
    ...cases.flatMap(({ encode }) => encode),
    "        }",
    "    }",
    "}",
  ].join("\n");
}

function signature(rpc: RpcIR, host: boolean): string {
  const payload =
    rpc.payload.type.kind === "void"
      ? []
      : [`_ payload: ${swiftType(rpc.payload.type)}`];
  const result = swiftType(rpc.success.type);
  if (rpc.stream) {
    if (!host)
      return `func ${rpc.name}(${payload.join(", ")}) -> AsyncThrowingStream<${result}, Error>`;
    payload.push(
      `emit: @escaping @Sendable ([${result}]) async throws -> Void`,
    );
    return `func ${rpc.name}(${payload.join(", ")}) async throws`;
  }
  return `func ${rpc.name}(${payload.join(", ")}) async throws -> ${result === "RpcVoid" ? "Void" : result}`;
}

function emitClientMethod(rpc: RpcIR): string[] {
  const args = [
    `tag: ${quoted(rpc.tag)}`,
    `payload: ${rpc.payload.type.kind === "void" ? "RpcVoid()" : "payload"}`,
  ];
  if (rpc.error) args.push(`errorType: ${rpc.error.type.name}.self`);
  const call = `client.${rpc.stream ? "callStream" : "callUnary"}(${args.join(", ")})`;
  const body = rpc.stream
    ? `return ${call}`
    : rpc.success.type.kind === "void"
      ? `let _: RpcVoid = try await ${call}`
      : `return try await ${call}`;
  return [`    public ${signature(rpc, false)} {`, `        ${body}`, "    }"];
}

function emitCoreClient(core: ContractIR["core"]): string[] {
  const grouped = core.standaloneName === undefined;
  return [
    ...(grouped
      ? [
          "public struct CoreRpcClient: Sendable {",
          ...core.groups.map(
            ({ name, member }) => `    public let ${member}: ${name}`,
          ),
          "",
          "    public init(client: EffectRpcClient) {",
          ...core.groups.map(
            ({ name, member }) =>
              `        self.${member} = ${name}(client: client)`,
          ),
          "    }",
          "}",
        ]
      : []),
    ...core.groups.flatMap(({ name, rpcs }) => [
      "",
      `public struct ${name}: Sendable {`,
      "    private let client: EffectRpcClient",
      "",
      "    public init(client: EffectRpcClient) { self.client = client }",
      ...rpcs.flatMap((rpc) => ["", ...emitClientMethod(rpc)]),
      "}",
    ]),
  ];
}

function emitRegistration(rpc: RpcIR, service: string): string[] {
  const hasPayload = rpc.payload.type.kind !== "void";
  const args = [
    `tag: ${quoted(rpc.tag)}`,
    `payloadType: ${swiftType(rpc.payload.type)}.self`,
  ];
  if (rpc.error) args.push(`errorType: ${rpc.error.type.name}.self`);
  const callArgs = hasPayload ? ["payload"] : [];
  if (rpc.stream) callArgs.push("emit: emit");
  const call = `try await ${service}.${rpc.name}(${callArgs.join(", ")})`;
  const parameters = [hasPayload ? "payload" : "_"];
  if (rpc.stream) parameters.push("emit");
  const register = rpc.stream ? "registerStream" : "registerUnary";
  const returnsValue = !rpc.stream && rpc.success.type.kind !== "void";
  return [
    `        server.${register}(`,
    ...args.map(
      (arg, index) => `            ${arg}${index < args.length - 1 ? "," : ""}`,
    ),
    `        ) { ${parameters.join(", ")} in`,
    `            ${returnsValue ? "return " : ""}${call}`,
    ...(!rpc.stream && !returnsValue ? ["            return RpcVoid()"] : []),
    "        }",
  ];
}

function emitHostDispatcher(host: ContractIR["host"]): string[] {
  // Optional (opt-in) services come last and default to nil.
  const groups = [
    ...host.groups.filter((group) => !group.optional),
    ...host.groups.filter((group) => group.optional),
  ];
  return [
    ...host.groups.flatMap(({ name, rpcs }) => [
      `public protocol ${name}: Sendable {`,
      ...rpcs.map((rpc) => `    ${signature(rpc, true)}`),
      "}",
      "",
    ]),
    `public enum ${host.standaloneName === undefined ? "HostRpcDispatcher" : `${host.standaloneName}HostDispatcher`} {`,
    "    public static func register(",
    ...[
      "on server: HostRpcServer",
      ...groups.map(({ name, member, optional }) =>
        optional
          ? `${member} service${name}: (any ${name})? = nil`
          : `${member} service${name}: any ${name}`,
      ),
    ].map(
      (parameter, index) =>
        `        ${parameter}${index < groups.length ? "," : ""}`,
    ),
    "    ) {",
    ...groups.flatMap(({ name, rpcs, optional }) => {
      const lines = rpcs.flatMap((rpc) =>
        emitRegistration(rpc, `service${name}`),
      );
      return optional
        ? [
            `        if let service${name} {`,
            ...lines.map((line) => `    ${line}`),
            "        }",
          ]
        : lines;
    }),
    "    }",
    "}",
  ];
}

function source(lines: readonly string[]): string {
  return [
    "// Generated by @aonsoku/rpc-codegen.",
    "import EffectRpcSDK",
    "import Foundation",
    "",
    ...lines,
    "",
  ].join("\n");
}

export function emitSwift(
  contract: ContractIR,
): Readonly<Record<string, string>> {
  return {
    "CoreModels.generated.swift": source(
      contract.core.models.flatMap((model) => [emitModel(model), ""]),
    ),
    "HostModels.generated.swift": source(
      contract.host.models.flatMap((model) => [emitModel(model), ""]),
    ),
    "CoreRpcClient.generated.swift": source(emitCoreClient(contract.core)),
    "HostRpcDispatcher.generated.swift": source(
      emitHostDispatcher(contract.host),
    ),
  };
}
