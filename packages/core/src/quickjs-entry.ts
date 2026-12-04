import { layerDuplexProtocol } from "@aonsoku/core-protocol";
import { Effect, Layer, Schema } from "effect";
import { RpcServer } from "effect/rpc";
import { contract } from "./contract.ts";
import { layerLyricsHostBridge } from "./lyrics/host.ts";
import { LyricsService } from "./lyrics/lyrics-service.ts";
import { LyricsError } from "./lyrics/models.ts";
import { LyricsRpcHandlers } from "./lyrics/rpcs.ts";
import { QueueError } from "./queue/models.ts";
import { QueueService } from "./queue/queue-service.ts";
import { QueueRpcHandlers } from "./queue/rpcs.ts";
import { createQuickJsFrameTransport } from "./quickjs-transport.ts";

// Derive tagged domain errors before Effect builds Exit codecs on RPC fibers.
Schema.toCodecJson(QueueError);
Schema.toCodecJson(LyricsError);

const handlers = Layer.merge(
  QueueRpcHandlers.pipe(Layer.provide(QueueService.layer())),
  LyricsRpcHandlers.pipe(
    Layer.provide(LyricsService.layer),
    Layer.provide(layerLyricsHostBridge),
  ),
);

Effect.runFork(
  Effect.scoped(
    RpcServer.make(contract.core, { disableFatalDefects: true }).pipe(
      Effect.provide(handlers),
      Effect.provide(
        layerDuplexProtocol(createQuickJsFrameTransport(), "core"),
      ),
    ),
  ),
);
