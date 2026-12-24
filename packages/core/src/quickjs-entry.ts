import { layerDuplexProtocol } from "@aonsoku/core-protocol";
import { Effect, Layer, Schema } from "effect";
import { Rpc, RpcSchema, RpcServer } from "effect/rpc";
import { CompanionService } from "./companion/companion-service.ts";
import { CompanionError } from "./companion/native.ts";
import { CompanionRpcHandlers } from "./companion/rpcs.ts";
import { contract } from "./contract.ts";
import { CoordinationError } from "./coordination/models.ts";
import { HostError, layerCoreHostBridge } from "./host/index.ts";
import { layerPhase3PlaybackHandlers } from "./library/contract.ts";
import { LibraryError } from "./library/models.ts";
import { layerLyricsStorageHostBridge } from "./lyrics/host.ts";
import { LyricsService } from "./lyrics/lyrics-service.ts";
import { LyricsError } from "./lyrics/models.ts";
import { LyricsRpcHandlers } from "./lyrics/rpcs.ts";
import { OfflineError } from "./offline/models.ts";
import { PlaybackError } from "./playback/models.ts";
import { QueueError } from "./queue/models.ts";
import { createQuickJsFrameTransport } from "./quickjs-transport.ts";

import { SessionError } from "./session/models.ts";
import { SubsonicError } from "./subsonic/models.ts";

// Derive tagged domain errors before Effect builds Exit codecs on RPC fibers.
Schema.toCodecJson(QueueError);
Schema.toCodecJson(LyricsError);
Schema.toCodecJson(HostError);
Schema.toCodecJson(SessionError);
Schema.toCodecJson(SubsonicError);
Schema.toCodecJson(LibraryError);
Schema.toCodecJson(CoordinationError);
Schema.toCodecJson(OfflineError);
Schema.toCodecJson(PlaybackError);
Schema.toCodecJson(CompanionError);

// Deep models can exceed QuickJS's stack limit when first derived inside
// the protocol fiber. Warm both directions' codecs at module evaluation.
for (const group of [contract.core, contract.host]) {
  for (const rpc of group.requests.values()) {
    if (!Rpc.isRpc(rpc)) continue;
    Schema.toCodecJson(rpc.payloadSchema);
    if (RpcSchema.isStreamSchema(rpc.successSchema)) {
      Schema.toCodecJson(rpc.successSchema.success);
    }
    Schema.toCodecJson(Rpc.exitSchema(rpc));
  }
}

const handlers = Layer.mergeAll(
  LyricsRpcHandlers.pipe(
    Layer.provide(LyricsService.layer),
    Layer.provide(layerLyricsStorageHostBridge),
  ),
  // The production native hosts use core-owned storage. Its rows are erased
  // before the next account is admitted.
  // Session.shutdown closes account scopes while this endpoint still serves
  // reverse RPCs and can send the shutdown acknowledgement.
  layerPhase3PlaybackHandlers(
    { eraseAccountData: () => Effect.void },
    // The Companion connection belongs to the device, not the account scope;
    // only finding added songs asks the account's own server.
    CompanionRpcHandlers.pipe(Layer.provide(CompanionService.layer)),
  ),
).pipe(Layer.provide(layerCoreHostBridge));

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
