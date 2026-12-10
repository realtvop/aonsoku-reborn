import { Schema, SchemaAST } from "effect";
import { Rpc, RpcGroup, RpcSchema } from "effect/rpc";
import {
  allocateName,
  type ChannelIR,
  type Contract,
  type ContractGroups,
  type ContractIR,
  compareKeys,
  type ErrorIR,
  type Field,
  identifier,
  type Model,
  type RpcIR,
  type SchemaIR,
  type ValueType,
  type Variant,
} from "./ir.ts";

type AST = SchemaAST.AST;

export class UnsupportedSchemaError extends TypeError {
  readonly path: string;
  readonly astTag: AST["_tag"];

  constructor(path: string, astTag: AST["_tag"], reason: string) {
    super(`${path}: unsupported schema ${astTag} (${reason})`);
    this.name = "UnsupportedSchemaError";
    this.path = path;
    this.astTag = astTag;
  }
}

function unsupported(path: string, ast: AST, reason: string): never {
  throw new UnsupportedSchemaError(path, ast._tag, reason);
}

function checkShape(ast: AST, path: string) {
  if (
    (ast.checks && !isInt(ast) && !isFiniteNumber(ast)) ||
    ("encodingChecks" in ast && ast.encodingChecks)
  ) {
    unsupported(
      path,
      ast,
      "refinements other than Schema.Int or Schema.Finite",
    );
  }
}

function isInt(ast: AST): boolean {
  return hasNumberCheck(ast, "effect/schema/isInt");
}

function isFiniteNumber(ast: AST): boolean {
  return hasNumberCheck(ast, "effect/schema/isFinite");
}

function hasNumberCheck(ast: AST, id: string): boolean {
  return (
    ast._tag === "Number" &&
    ast.checks?.length === 1 &&
    ast.checks[0]._tag === "Filter" &&
    ast.checks[0].annotations?.representation?.id === id
  );
}

const canonicalBytes = Schema.Uint8ArrayFromBase64.ast;

function isBytes(ast: AST): boolean {
  const link = ast.encoding?.[0];
  const canonical = canonicalBytes.encoding?.[0];
  return (
    ast._tag === "Declaration" &&
    ast.run === canonicalBytes.run &&
    ast.encoding?.length === 1 &&
    link !== undefined &&
    canonical !== undefined &&
    link.transformation === canonical.transformation &&
    link.to._tag === "String" &&
    link.to.checks === canonical.to.checks &&
    link.to.encoding === canonical.to.encoding
  );
}

function classShape(
  ast: SchemaAST.Declaration,
  path: string,
): SchemaAST.Objects {
  const link = ast.encoding?.[0];
  // Schema.Class carries its original constructor link in this annotation.
  const constructorAnnotation = ast.annotations?.["~constructor"];
  const descriptor =
    typeof constructorAnnotation === "function"
      ? (constructorAnnotation(ast.typeParameters) as {
          readonly link: SchemaAST.Link;
        })
      : undefined;
  if (
    ast.encoding?.length !== 1 ||
    ast.typeParameters.length !== 1 ||
    !link ||
    !descriptor ||
    link.transformation !== descriptor.link.transformation ||
    link.to._tag !== "Objects" ||
    descriptor.link.to._tag !== "Objects" ||
    link.to.propertySignatures !== descriptor.link.to.propertySignatures ||
    link.to.indexSignatures !== descriptor.link.to.indexSignatures
  ) {
    return unsupported(path, ast, "expected an untransformed Schema.Class");
  }
  checkShape(link.to, path);
  if (link.to.encoding || link.to.indexSignatures.length) {
    unsupported(path, link.to, "expected a struct");
  }
  return link.to;
}

function stringLiteral(
  ast: AST,
): ast is SchemaAST.Literal & { literal: string } {
  return (
    ast._tag === "Literal" &&
    typeof ast.literal === "string" &&
    !ast.encoding &&
    !ast.checks &&
    !SchemaAST.isOptional(ast)
  );
}

function plain(ast: AST | undefined, tag: AST["_tag"]): boolean {
  return (
    ast?._tag === tag &&
    !ast.encoding &&
    !ast.checks &&
    !SchemaAST.isOptional(ast)
  );
}

function readField(ast: AST, path: string): { optional: boolean; ast: AST } {
  if (!SchemaAST.isOptional(ast)) return { optional: false, ast };
  checkShape(ast, path);
  const value =
    ast._tag === "Union" &&
    !ast.encoding &&
    ast.types.length === 2 &&
    plain(ast.types[1], "Undefined")
      ? ast.types[0]
      : ast;
  return { optional: true, ast: value };
}

function entries<T>(record: Readonly<Record<string, T>>) {
  return Object.entries(record).sort(([a], [b]) => compareKeys(a, b));
}

class ChannelValidator {
  readonly models: Model[] = [];
  private readonly references = new Map<AST, string>();

  private readonly names: Set<string>;
  private readonly schemaNames: ReadonlyMap<AST, string>;

  constructor(names: Set<string>, schemaNames: ReadonlyMap<AST, string>) {
    this.names = names;
    this.schemaNames = schemaNames;
  }

  private fields(
    ast: SchemaAST.Objects,
    path: string,
    hint: string,
    tagged = false,
  ): Field[] {
    const properties = ast.propertySignatures.map(({ name, type }) => {
      if (typeof name !== "string") {
        unsupported(`${path}[${String(name)}]`, type, "expected a string key");
      }
      return { key: name, type };
    });
    const used = new Set<string>();
    return properties
      .sort((a, b) => compareKeys(a.key, b.key))
      .filter(({ key }) => !tagged || key !== "_tag")
      .map(({ key, type }) => {
        const fieldPath = `${path}.${key}`;
        const field = readField(type, fieldPath);
        return {
          key,
          name: allocateName(identifier(key, false), used),
          optional: field.optional,
          type: this.read(
            field.ast,
            fieldPath,
            hint + identifier(key, true),
            field.optional && field.ast === type,
          ),
        };
      });
  }

  private variant(
    ast: AST,
    path: string,
    hint: string,
    error: boolean,
    optionalKey: boolean,
  ): Variant {
    checkShape(ast, path);
    const shape = ast._tag === "Declaration" ? classShape(ast, path) : ast;
    if (
      (error && ast._tag !== "Declaration") ||
      shape._tag !== "Objects" ||
      shape.encoding ||
      shape.indexSignatures.length ||
      (!optionalKey && SchemaAST.isOptional(ast))
    ) {
      return unsupported(
        path,
        ast,
        error ? "expected Schema.TaggedError" : "expected a tagged struct",
      );
    }
    const tag = shape.propertySignatures.find(
      ({ name }) => name === "_tag",
    )?.type;
    if (!tag || !stringLiteral(tag)) {
      return unsupported(
        `${path}._tag`,
        tag ?? ast,
        "expected a required string literal discriminator",
      );
    }
    return {
      tag: tag.literal,
      name: identifier(tag.literal, true),
      fields: this.fields(
        shape,
        path,
        hint + identifier(tag.literal, true),
        true,
      ),
    };
  }

  private named(
    ast: AST,
    hint: string,
    build: (name: string) => Model,
  ): ValueType {
    const existing = this.references.get(ast);
    if (existing) return { kind: "model", name: existing };
    const name = allocateName(
      identifier(this.schemaNames.get(ast) ?? hint, true),
      this.names,
    );
    this.models.push(build(name));
    this.references.set(ast, name);
    return { kind: "model", name };
  }

  private variants(
    asts: readonly AST[],
    path: string,
    name: string,
    error: boolean,
    optionalKey = false,
  ): Variant[] {
    const tags = new Set<string>();
    const names = new Set([name, "Companion", "Serializer", "CodingKeys"]);
    return asts.map((ast, index) => {
      const variantPath = `${path}[${index}]`;
      const variant = this.variant(ast, variantPath, name, error, optionalKey);
      if (tags.has(variant.tag)) {
        unsupported(variantPath, ast, `duplicate discriminator ${variant.tag}`);
      }
      tags.add(variant.tag);
      return { ...variant, name: allocateName(variant.name, names) };
    });
  }

  private literals(
    ast: AST,
    hint: string,
    values: readonly string[],
  ): ValueType {
    return this.named(ast, hint, (name) => {
      const names = new Set(["Companion", "Serializer", "CodingKeys"]);
      return {
        kind: "literal",
        name,
        variants: [...new Set(values)].sort(compareKeys).map((tag) => ({
          tag,
          name: allocateName(identifier(tag, true), names),
          fields: [],
        })),
      };
    });
  }

  read(ast: AST, path: string, hint: string, optionalKey = false): ValueType {
    checkShape(ast, path);
    if (!optionalKey && SchemaAST.isOptional(ast)) {
      if (
        ast._tag !== "Union" ||
        ast.encoding ||
        ast.types.length !== 2 ||
        !plain(ast.types[1], "Undefined")
      ) {
        return unsupported(path, ast, "expected Schema.optional");
      }
      const value = this.read(ast.types[0], path, hint);
      return value.kind === "nullable" ? value : { kind: "nullable", value };
    }
    if (isBytes(ast)) return { kind: "bytes" };
    if (ast.encoding && ast._tag !== "Declaration") {
      return unsupported(path, ast, "unexpected transformation");
    }
    switch (ast._tag) {
      case "String":
        return { kind: "string" };
      case "Number":
        if (isInt(ast)) return { kind: "int" };
        if (isFiniteNumber(ast)) return { kind: "number" };
        return unsupported(path, ast, "expected Schema.Finite or Schema.Int");
      case "Boolean":
        return { kind: "boolean" };
      case "Void":
        return { kind: "void" };
      case "Arrays":
        if (ast.elements.length === 0 && ast.rest.length === 1) {
          return {
            kind: "array",
            value: this.read(ast.rest[0], `${path}[]`, `${hint}Item`),
          };
        }
        break;
      case "Objects":
      case "Declaration": {
        const shape = ast._tag === "Declaration" ? classShape(ast, path) : ast;
        if (shape.indexSignatures.length) {
          const index = shape.indexSignatures[0];
          if (
            shape.indexSignatures.length === 1 &&
            shape.propertySignatures.length === 0
          ) {
            if (!plain(index.parameter, "String")) {
              unsupported(
                `${path}[key]`,
                index.parameter,
                "expected a plain string record key",
              );
            }
            return {
              kind: "record",
              value: this.read(index.type, `${path}[value]`, `${hint}Value`),
            };
          }
          break;
        }
        if (
          shape.propertySignatures.some(
            ({ name, type }) => name === "_tag" && stringLiteral(type),
          )
        ) {
          return this.named(ast, hint, (name) => ({
            kind: "tagged",
            name,
            variants: this.variants([ast], path, name, false, optionalKey),
          }));
        }
        return this.named(ast, hint, (name) => ({
          kind: "struct",
          name,
          fields: this.fields(shape, path, name),
        }));
      }
      case "Literal":
        if (typeof ast.literal === "string")
          return this.literals(ast, hint, [ast.literal]);
        break;
      case "Union": {
        const nonNull = ast.types.filter((type) => !plain(type, "Null"));
        if (ast.types.length === 2 && nonNull.length === 1) {
          const value = this.read(nonNull[0], path, hint);
          return value.kind === "nullable"
            ? value
            : { kind: "nullable", value };
        }
        if (ast.types.length > 0 && ast.types.every(stringLiteral)) {
          return this.literals(
            ast,
            hint,
            ast.types.map(({ literal }) => literal),
          );
        }
        if (
          ast.types.length > 0 &&
          ast.types.every(
            (type) => type._tag === "Objects" || type._tag === "Declaration",
          )
        ) {
          return this.named(ast, hint, (name) => ({
            kind: "tagged",
            name,
            variants: this.variants(ast.types, path, name, false),
          }));
        }
        break;
      }
    }
    return unsupported(path, ast, "outside the RPC schema whitelist");
  }

  error(ast: AST, path: string, hint: string): ErrorIR | undefined {
    checkShape(ast, path);
    if (plain(ast, "Never")) return undefined;
    if (
      ast._tag !== "Declaration" &&
      (ast._tag !== "Union" ||
        ast.encoding ||
        SchemaAST.isOptional(ast) ||
        ast.types.length === 0)
    ) {
      return unsupported(
        path,
        ast,
        "expected Schema.TaggedError or a union of tagged errors",
      );
    }
    const name = allocateName(hint, this.names);
    // Reserve the Kotlin throwable adapter's name in the same type scope.
    const exception = allocateName(`${name}Exception`, this.names);
    this.models.push({
      kind: "error",
      name,
      variants: this.variants(
        ast._tag === "Union" ? ast.types : [ast],
        path,
        name,
        true,
      ),
    });
    return { ast, type: { kind: "model", name }, exception };
  }
}

function isRpcGroup(groups: ContractGroups): groups is RpcGroup.Any {
  return "requests" in groups && groups.requests instanceof Map;
}

function groupByTagPrefix(
  input: RpcGroup.Any,
): Readonly<Record<string, RpcGroup.Any>> {
  if (!("requests" in input) || !(input.requests instanceof Map)) {
    throw new TypeError("Expected an Effect RpcGroup");
  }
  const requests: ReadonlyMap<string, unknown> = input.requests;
  const groups = new Map<string, Rpc.Any[]>();
  for (const [tag, rpc] of requests) {
    const separator = tag.indexOf(".");
    if (separator < 1 || separator === tag.length - 1 || !Rpc.isRpc(rpc)) {
      throw new TypeError(`${tag}: expected a qualified RPC tag`);
    }
    const prefix = tag.slice(0, separator);
    const group = groups.get(prefix);
    if (group) group.push(rpc);
    else groups.set(prefix, [rpc]);
  }
  return Object.fromEntries(
    [...groups].map(([prefix, rpcs]) => [prefix, RpcGroup.make(...rpcs)]),
  );
}

function channel(
  id: 0 | 1,
  input: ContractGroups,
  schemas: Readonly<Record<string, Schema.Constraint>>,
  names: Set<string>,
  prefix: string,
  groupedByPrefix: boolean,
  optional: readonly string[] = [],
): ChannelIR {
  const side = id === 0 ? "core" : "host";
  const standalone = isRpcGroup(input) && !groupedByPrefix;
  const groups = isRpcGroup(input)
    ? groupedByPrefix
      ? groupByTagPrefix(input)
      : { [side]: input }
    : input;
  const standaloneName = standalone ? prefix : undefined;
  const namedSchemas = entries(schemas);
  const validator = new ChannelValidator(
    names,
    new Map(namedSchemas.map(([name, schema]) => [schema.ast, name])),
  );
  const schemaIR = (ast: AST, path: string, hint: string): SchemaIR => ({
    ast,
    type: validator.read(ast, path, hint),
  });
  const named = namedSchemas.map(([name, schema]) => [
    name,
    schemaIR(schema.ast, `${side}.schemas.${name}`, name),
  ]);
  const tags = new Set<string>();
  const members = new Set<string>();
  const groupIR = entries(groups).map(([key, group]) => {
    if (!("requests" in group) || !(group.requests instanceof Map)) {
      throw new TypeError(`${side}.${key}: expected an Effect RpcGroup`);
    }
    const groupName = identifier(key, true);
    const hostName =
      groupedByPrefix && key.startsWith("Host")
        ? groupName
        : `Host${groupName}`;
    const name = allocateName(
      standalone
        ? id === 0
          ? `${prefix}CoreClient`
          : `${prefix}HostService`
        : id === 0
          ? `${groupName}Client`
          : `${hostName}Service`,
      names,
    );
    const methods = new Set<string>();
    const requests: ReadonlyMap<string, unknown> = group.requests;
    const rpcs = [...requests]
      .sort(([a], [b]) => compareKeys(a, b))
      .map(([tag, candidate]): RpcIR => {
        const path = `${side}.${key}.${tag}`;
        if (!Rpc.isRpc(candidate) || candidate._tag !== tag) {
          throw new TypeError(
            `${path}: expected an Effect Rpc with tag ${tag}`,
          );
        }
        const rpc = candidate as Rpc.AnyWithProps;
        if (tags.has(tag))
          throw new TypeError(`${path}: duplicate RPC tag on channel ${id}`);
        tags.add(tag);
        const method =
          standalone || groupedByPrefix ? tag.replace(/^[^.]+\./, "") : tag;
        const name = allocateName(identifier(method, false), methods);
        const hint = identifier(key, true) + identifier(method, true);
        const stream = RpcSchema.isStreamSchema(rpc.successSchema)
          ? rpc.successSchema
          : undefined;
        for (const middleware of rpc.middlewares) {
          if (!plain(middleware.error.ast, "Never")) {
            unsupported(
              `${path}.middleware.error`,
              middleware.error.ast,
              "RPC middleware errors are outside the whitelist",
            );
          }
        }
        if (stream && !plain(rpc.errorSchema.ast, "Never")) {
          unsupported(
            `${path}.error`,
            rpc.errorSchema.ast,
            "stream errors must be declared inside RpcSchema.Stream",
          );
        }
        return {
          tag,
          name,
          stream: stream !== undefined,
          payload: schemaIR(
            rpc.payloadSchema.ast,
            `${path}.payload`,
            `${hint}Payload`,
          ),
          success: schemaIR(
            (stream?.success ?? rpc.successSchema).ast,
            `${path}.success`,
            `${hint}Success`,
          ),
          error: validator.error(
            (stream?.error ?? rpc.errorSchema).ast,
            `${path}.error`,
            `${hint}Error`,
          ),
        };
      });
    return {
      name,
      member: allocateName(identifier(key, false), members),
      ...(optional.includes(key) ? { optional: true } : {}),
      rpcs,
    };
  });
  for (const key of optional) {
    if (!(key in groups)) {
      throw new TypeError(`${side}.${key}: unknown optional group`);
    }
  }
  return {
    channel: id,
    standaloneName,
    groups: groupIR,
    models: validator.models,
    schemas: Object.fromEntries(named),
  };
}

export function validateContract(
  contract: Contract,
  name?: string,
  groupByPrefix = false,
): ContractIR {
  const prefix = name === undefined ? "" : identifier(name, true);
  const names = new Set([
    "Any",
    "Array",
    "ArrayList",
    "AsyncThrowingStream",
    "Bool",
    "Boolean",
    "ByteArray",
    "Codable",
    "CodingKey",
    "CodingKeys",
    "CoreRpcClient",
    "Data",
    "Decodable",
    "Decoder",
    "DecodingError",
    "Dictionary",
    "Double",
    "EffectRpcClient",
    "Encoder",
    "Equatable",
    "Error",
    "Flow",
    "HostRpcDispatcher",
    "HostRpcServer",
    "Int",
    "Int64",
    "KSerializer",
    "List",
    "Long",
    "Map",
    "Nothing",
    "Optional",
    "RpcBase64Serializer",
    "RpcVoid",
    "RuntimeException",
    "Self",
    "Sendable",
    "SerialDescriptor",
    "String",
    "Unit",
    "Void",
    `${prefix}HostDispatcher`,
  ]);
  return {
    core: channel(
      0,
      contract.core,
      contract.schemas?.core ?? {},
      names,
      prefix,
      groupByPrefix && isRpcGroup(contract.core),
    ),
    host: channel(
      1,
      contract.host,
      contract.schemas?.host ?? {},
      names,
      prefix,
      groupByPrefix && isRpcGroup(contract.host),
      contract.optionalHost,
    ),
  };
}
