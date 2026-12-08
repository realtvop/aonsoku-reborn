import { Schema, SchemaTransformation } from "effect";
import { Rpc, RpcGroup } from "effect/rpc";
import { describe, expect, it } from "vitest";
import {
  type Contract,
  emitKotlin,
  emitSwift,
  emitVectors,
  UnsupportedSchemaError,
  validateContract,
} from "./index.ts";

const Status = Schema.Literals(["playing", "paused"]);
const Event = Schema.Union([
  Schema.TaggedStruct("Changed", { status: Status }),
  Schema.TaggedStruct("Cleared", {}),
]);

class Song extends Schema.Class<Song>("Song")({
  title: Schema.String,
  count: Schema.Int,
  gain: Schema.Finite,
  starred: Schema.Boolean,
  bytes: Schema.Uint8ArrayFromBase64,
  subtitle: Schema.optional(Schema.String),
  note: Schema.NullOr(Schema.String),
  alias: Schema.optional(Schema.NullOr(Schema.String)),
  annotations: Schema.Record(Schema.String, Schema.Array(Schema.String)),
  done: Schema.Void,
  event: Event,
}) {}

class Missing extends Schema.TaggedError<Missing>()("Missing", {
  id: Schema.Int,
}) {}
class Busy extends Schema.TaggedError<Busy>()("Busy", {}) {}

const contract = {
  core: {
    library: RpcGroup.make(
      Rpc.make("Get", {
        payload: { id: Schema.Int },
        success: Song,
        error: Missing,
      }),
      Rpc.make("Watch", {
        success: Event,
        error: Schema.Union([Missing, Busy]),
        stream: true,
      }),
    ),
  },
  host: {
    storage: RpcGroup.make(
      Rpc.make("Clear", { payload: { key: Schema.String } }),
      Rpc.make("Read", {
        success: Schema.Uint8ArrayFromBase64,
        error: Busy,
        stream: true,
      }),
    ),
  },
  schemas: { core: { Song, Status, Other: Schema.Literal("other") } },
} satisfies Contract;

describe("@aonsoku/rpc-codegen", () => {
  it("reads the Effect whitelist and both directions of unary and streaming RPCs", () => {
    const ir = validateContract(contract);
    expect(ir.core.channel).toBe(0);
    expect(ir.host.channel).toBe(1);
    expect(
      ir.core.groups[0].rpcs.map(({ tag, stream, error }) => [
        tag,
        stream,
        !!error,
      ]),
    ).toEqual([
      ["Get", false, true],
      ["Watch", true, true],
    ]);
    expect(ir.host.groups[0].rpcs.map(({ stream }) => stream)).toEqual([
      false,
      true,
    ]);
    expect(ir.core.models.find(({ name }) => name === "Song")).toMatchObject({
      kind: "struct",
      fields: expect.arrayContaining([
        { key: "count", name: "count", optional: false, type: { kind: "int" } },
        {
          key: "bytes",
          name: "bytes",
          optional: false,
          type: { kind: "bytes" },
        },
        {
          key: "subtitle",
          name: "subtitle",
          optional: true,
          type: { kind: "string" },
        },
        {
          key: "note",
          name: "note",
          optional: false,
          type: { kind: "nullable", value: { kind: "string" } },
        },
      ]),
    });
  });

  it("uses the exported model name even when another schema references it first", () => {
    const Request = Schema.Struct({ body: Schema.String });
    const Download = Schema.Struct({ request: Request });
    const ir = validateContract({
      core: RpcGroup.make(Rpc.make("Request", { payload: Request })),
      host: {},
      schemas: { core: { Download, Request } },
    });
    expect(ir.core.groups[0].rpcs[0].payload.type).toEqual({
      kind: "model",
      name: "Request",
    });
  });

  it.each([
    [Schema.Date, "Declaration"],
    [Schema.Tuple([Schema.String]), "Arrays"],
    [Schema.Union([Schema.String, Schema.Number]), "Union"],
    [Schema.Number, "Number"],
    [Schema.Number.check(Schema.isGreaterThan(0)), "Number"],
    [
      Schema.String.pipe(
        Schema.decodeTo(
          Schema.String,
          SchemaTransformation.transform({
            decode: (value) => value.toLowerCase(),
            encode: (value) => value,
          }),
        ),
      ),
      "String",
    ],
  ] as const)(
    "rejects schemas outside the whitelist with the RPC field path",
    (schema, tag) => {
      const validate = () =>
        validateContract({
          core: {
            library: RpcGroup.make(
              Rpc.make("Invalid", { payload: { field: schema } }),
            ),
          },
          host: {},
        });
      expect(validate).toThrow(UnsupportedSchemaError);
      expect(validate).toThrow(
        `core.library.Invalid.payload.field: unsupported schema ${tag}`,
      );
    },
  );

  it("encodes finite numbers as JSON numbers and rejects non-finite values", () => {
    const codec = Schema.toCodecJson(Schema.Finite);
    const encode = Schema.encodeUnknownSync(codec);
    const decode = Schema.decodeUnknownSync(codec);
    expect(encode(1.25)).toBe(1.25);
    expect(decode(1.25)).toBe(1.25);
    for (const value of [Infinity, -Infinity, NaN]) {
      expect(() => encode(value)).toThrow();
      expect(() => decode(String(value))).toThrow();
    }
  });

  it("emits stable sources and Effect-encoded vectors", () => {
    const generate = () => {
      const ir = validateContract(contract);
      return {
        swift: emitSwift(ir),
        kotlin: emitKotlin(ir),
        vectors: emitVectors(ir),
      };
    };
    const generated = generate();
    expect(generated).toEqual(generate());
    expect(generated.swift["CoreModels.generated.swift"]).toContain(
      'case tag = "_tag"',
    );
    expect(generated.swift["CoreModels.generated.swift"]).toContain(
      "Error, Codable, Sendable, Equatable",
    );
    expect(generated.swift["CoreRpcClient.generated.swift"]).toContain(
      "async throws -> Song",
    );
    expect(generated.swift["CoreRpcClient.generated.swift"]).toContain(
      "AsyncThrowingStream<",
    );
    expect(generated.swift["HostRpcDispatcher.generated.swift"]).toMatch(
      /HostRpcDispatcher[\s\S]+server\.registerUnary[\s\S]+server\.registerStream/,
    );
    expect(generated.kotlin["CoreModels.generated.kt"]).toContain(
      '@JsonClassDiscriminator("_tag")',
    );
    expect(generated.kotlin["CoreModels.generated.kt"]).toContain(
      "RuntimeException(error.toString())",
    );
    expect(generated.kotlin["CoreRpcClient.generated.kt"]).toContain(
      "suspend fun get",
    );
    expect(generated.kotlin["CoreRpcClient.generated.kt"]).toContain("Flow<");
    expect(generated.kotlin["HostRpcDispatcher.generated.kt"]).toMatch(
      /HostRpcDispatcher[\s\S]+server\.registerUnary[\s\S]+server\.registerStream/,
    );
    const vectors = JSON.parse(generated.vectors);
    expect(vectors.core.schemas.Song[0]).toEqual({
      annotations: {},
      bytes: "AAH+/w==",
      count: 4_294_967_297,
      done: null,
      event: { _tag: "Changed", status: "paused" },
      gain: 1.25,
      note: null,
      starred: true,
      title: "Aonsoku",
    });
    expect(vectors.core.schemas.Song).toContainEqual({
      ...vectors.core.schemas.Song[0],
      subtitle: "Aonsoku",
    });
    expect(vectors.core.groups[0].rpcs[1].success).toContainEqual({
      _tag: "Cleared",
    });
    expect(vectors.core.groups[0].rpcs[1].error).toEqual([
      { _tag: "Missing", id: 4_294_967_297 },
      { _tag: "Busy" },
    ]);
    expect(vectors.host.groups[0].rpcs[0].success).toEqual([null]);
    expect(vectors.host.groups[0].rpcs[1].success).toEqual(["AAH+/w=="]);
  });

  it("lets hosts leave out optional groups", () => {
    const ir = validateContract(
      {
        ...contract,
        host: {
          ...contract.host,
          // Sorts before `storage`, yet its parameter must come last.
          extras: RpcGroup.make(
            Rpc.make("Upload", { payload: { path: Schema.String } }),
          ),
        },
        optionalHost: ["extras"],
      },
      undefined,
    );
    const swift = emitSwift(ir)["HostRpcDispatcher.generated.swift"];
    const kotlin = emitKotlin(ir)["HostRpcDispatcher.generated.kt"];
    expect(swift).toMatch(
      /serviceHostStorageService: any HostStorageService,\n\s+extras serviceHostExtrasService: \(any HostExtrasService\)\? = nil\n/,
    );
    expect(swift).toMatch(
      /if let serviceHostExtrasService \{\n\s+server\.registerUnary/,
    );
    expect(kotlin).toMatch(
      /serviceHostStorageService: HostStorageService,\n\s+serviceHostExtrasService: HostExtrasService\? = null,\n/,
    );
    expect(kotlin).toContain("if (serviceHostExtrasService != null) {");
    expect(() =>
      validateContract({ ...contract, optionalHost: ["nope"] }),
    ).toThrow(/unknown optional group/);
  });
});
