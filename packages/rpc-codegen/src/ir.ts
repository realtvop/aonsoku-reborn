import type { Schema, SchemaAST } from "effect";
import type { RpcGroup } from "effect/rpc";

export type ContractGroups =
  | RpcGroup.Any
  | Readonly<Record<string, RpcGroup.Any>>;

export interface Contract {
  readonly core: ContractGroups;
  readonly host: ContractGroups;
  /**
   * Host groups a host may leave out (opt-in ports). Their dispatcher
   * parameter is optional; an absent service is not registered, so the
   * core's call fails with a defect it can map to "not supported".
   */
  readonly optionalHost?: readonly string[];
  readonly schemas?: {
    readonly core?: Readonly<Record<string, Schema.Constraint>>;
    readonly host?: Readonly<Record<string, Schema.Constraint>>;
  };
}

export type ValueType =
  | {
      readonly kind: "string" | "number" | "int" | "boolean" | "void" | "bytes";
    }
  | {
      readonly kind: "nullable" | "array" | "record";
      readonly value: ValueType;
    }
  | { readonly kind: "model"; readonly name: string };

export interface Field {
  readonly key: string;
  readonly name: string;
  readonly optional: boolean;
  readonly type: ValueType;
}

export interface Variant {
  readonly tag: string;
  readonly name: string;
  readonly fields: readonly Field[];
}

export type Model =
  | {
      readonly kind: "struct";
      readonly name: string;
      readonly fields: readonly Field[];
    }
  | {
      readonly kind: "literal" | "tagged" | "error";
      readonly name: string;
      readonly variants: readonly Variant[];
    };

export interface SchemaIR {
  readonly type: ValueType;
  readonly ast: SchemaAST.AST;
}

export interface ErrorIR extends SchemaIR {
  readonly type: { readonly kind: "model"; readonly name: string };
  readonly exception: string;
}

export interface RpcIR {
  readonly tag: string;
  readonly name: string;
  readonly stream: boolean;
  readonly payload: SchemaIR;
  readonly success: SchemaIR;
  readonly error?: ErrorIR;
}

export interface GroupIR {
  readonly name: string;
  readonly member: string;
  readonly optional?: boolean;
  readonly rpcs: readonly RpcIR[];
}

export interface ChannelIR {
  readonly channel: 0 | 1;
  readonly standaloneName?: string;
  readonly groups: readonly GroupIR[];
  readonly models: readonly Model[];
  readonly schemas: Readonly<Record<string, SchemaIR>>;
}

export interface ContractIR {
  readonly core: ChannelIR;
  readonly host: ChannelIR;
}

const reserved = new Set(
  (
    "actor any as associatedtype async await break by case catch class companion " +
    "const constructor continue convenience data default defer deinit do dynamic " +
    "else enum explicit extension false fallthrough fileprivate final finally for " +
    "fun func guard if implements import in indirect infix init inline inout " +
    "interface internal is it lateinit let mutating new nil nonisolated null " +
    "object open operator out override package postfix prefix private protected " +
    "protocol public repeat rethrows return sealed self static struct subscript " +
    "super suspend switch then this throw throws true try typealias typeof var " +
    "when where while willSet with yield rawValue allCases entries name ordinal " +
    "serializer copy component1 client encode hashValue description register"
  ).split(" "),
);

export function identifier(value: string, upper: boolean): string {
  const words = value.match(/[a-zA-Z0-9]+/g) ?? ["value"];
  const name = words
    .map(
      (word, index) =>
        (upper || index > 0 ? word[0].toUpperCase() : word[0].toLowerCase()) +
        word.slice(1),
    )
    .join("");
  if (/^[0-9]/.test(name) || reserved.has(name)) {
    return upper ? `Rpc${name}` : `rpc${name[0].toUpperCase()}${name.slice(1)}`;
  }
  return name;
}

export function allocateName(preferred: string, used: Set<string>): string {
  let name = preferred;
  for (let suffix = 2; used.has(name); suffix++) name = `${preferred}${suffix}`;
  used.add(name);
  return name;
}

export function compareKeys(left: string, right: string): number {
  return left < right ? -1 : left === right ? 0 : 1;
}
