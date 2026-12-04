import { Context, Effect, Layer, Schema, Stream } from "effect";
import { Rpc, RpcClient, RpcGroup, RpcServer } from "effect/rpc";
import {
  layerDuplexProtocol,
  type RpcFrameTransport,
} from "../../../../../packages/core-protocol/src/index";

declare function __host_post_frame(frame: string): void;

const transport: RpcFrameTransport = {
  sendFrame: __host_post_frame,
  onFrame(handler) {
    Object.assign(globalThis, { __qjs_on_frame: handler });
    return () => Reflect.deleteProperty(globalThis, "__qjs_on_frame");
  },
};

const coreRpcs = RpcGroup.make(
  Rpc.make("bridge", { payload: { text: Schema.String }, success: Schema.String }),
  Rpc.make("numbers", { success: Schema.Number, stream: true }),
  Rpc.make("reverseNumbers", { success: Schema.Array(Schema.Number) }),
  Rpc.make("wait"),
);
const hostRpcs = RpcGroup.make(
  Rpc.make("label", { success: Schema.String }),
  Rpc.make("numbers", { success: Schema.Number, stream: true }),
  Rpc.make("wait"),
);

Effect.runFork(
  Effect.scoped(
    Effect.gen(function* () {
      const duplex = yield* Layer.build(layerDuplexProtocol(transport, "core"));
      const host = yield* RpcClient.make(hostRpcs).pipe(
        Effect.provideService(RpcClient.Protocol, Context.get(duplex, RpcClient.Protocol)),
      );
      yield* RpcServer.make(coreRpcs).pipe(
        Effect.provide(coreRpcs.toLayer({
          bridge: ({ text }) => Effect.gen(function* () {
            const label = yield* host.label().pipe(Effect.orDie);
            return yield* Effect.promise(() => new Promise<string>((resolve, reject) => {
              const start = performance.now();
              const cleared = setTimeout(() => reject(new Error("Cleared timer fired")), 0);
              clearTimeout(cleared);
              setTimeout(() => {
                void Promise.resolve().then(() => {
                  const bytes = crypto.getRandomValues(new Uint8Array(16));
                  if (performance.now() < start || bytes.length !== 16) {
                    throw new Error("Invalid native clock or RNG result");
                  }
                  console.info("fixture timer completed");
                  return `${label}:${text}:${bytes.length}`;
                }).then(resolve, reject);
              }, 1);
            }));
          }),
          numbers: () => Stream.fromArrays([1, 2], [3]),
          reverseNumbers: () => Stream.runCollect(host.numbers()).pipe(Effect.orDie),
          wait: () => host.wait().pipe(Effect.orDie),
        })),
        Effect.provideService(RpcServer.Protocol, Context.get(duplex, RpcServer.Protocol)),
      );
    }),
  ),
);
