import {
  layerDuplexProtocol,
  type RpcFrameTransport,
} from "@aonsoku/core-protocol";
import { Context, Effect, Layer, Schema, Stream } from "effect";
import { RpcClient, RpcServer } from "effect/rpc";
import { contract, Phase0Error } from "./phase0-contract.ts";

type QuickJsGlobal = typeof globalThis & {
  __host_post_frame(frame: string): void;
  __qjs_on_frame?: (frame: string) => void;
};

function createQuickJsFrameTransport(): RpcFrameTransport {
  const globals = globalThis as QuickJsGlobal;
  return {
    sendFrame: (frame) => globals.__host_post_frame(frame),
    onFrame(handler) {
      globals.__qjs_on_frame = handler;
      return () => {
        delete globals.__qjs_on_frame;
      };
    },
  };
}

// Derive the nested domain error before Effect builds its Exit codec on the RPC fiber.
Schema.toCodecJson(Phase0Error);

Effect.runFork(
  Effect.scoped(
    Effect.gen(function* () {
      const duplex = yield* Layer.build(
        layerDuplexProtocol(createQuickJsFrameTransport(), "core"),
      );
      const host = yield* RpcClient.make(contract.host).pipe(
        Effect.provideService(
          RpcClient.Protocol,
          Context.get(duplex, RpcClient.Protocol),
        ),
      );
      let completedCleanups = 0;
      const handlers = contract.core.toLayer({
        echo: ({ text }) => Effect.succeed(text),
        callHost: ({ text }) =>
          host["Host.fetchLabel"]({ text }).pipe(
            Effect.mapError(
              (error) =>
                new Phase0Error({
                  message: error.message,
                  event: { _tag: "LabelChanged", status: "unavailable" },
                }),
            ),
          ),
        streamSongs: ({ count }) =>
          Stream.range(1, count, 200).pipe(
            Stream.map((index) => ({
              id: `song-${index}`,
              title: `夜の曲 ${index}`,
              artist: `Artist ${index % 64}`,
              album: `Album ${Math.ceil(index / 12)}`,
              duration: 160 + (index % 180),
              track: index % 13 === 0 ? null : ((index - 1) % 12) + 1,
              coverArtId:
                index % 17 === 0 ? null : `cover-${Math.ceil(index / 12)}`,
              starred: index % 7 === 0,
            })),
          ),
        slowCancellable: ({ label }) =>
          host["Host.awaitCancel"]({ label }).pipe(
            Effect.orDie,
            Effect.ensuring(
              Effect.sync(() => {
                completedCleanups++;
              }),
            ),
          ),
        cleanupCount: () => Effect.sync(() => completedCleanups),
      });
      yield* RpcServer.make(contract.core).pipe(
        Effect.provide(handlers),
        Effect.provideService(
          RpcServer.Protocol,
          Context.get(duplex, RpcServer.Protocol),
        ),
      );
    }),
  ),
);
