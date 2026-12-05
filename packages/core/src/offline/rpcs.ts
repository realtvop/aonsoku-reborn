import { Effect, Schema } from "effect";
import { Rpc, RpcGroup } from "effect/rpc";
import {
  CachedSongFile,
  OfflineDownloadEntry,
  OfflineEnqueueRequest,
  OfflineError,
  OfflinePolicy,
  OfflineStateSnapshot,
} from "./models.ts";
import { OfflineService } from "./offline-service.ts";

const error = OfflineError;
const song = { songId: Schema.String };

export const OfflineRpcs = RpcGroup.make(
  Rpc.make("Offline.enqueue", {
    payload: OfflineEnqueueRequest,
    success: OfflineDownloadEntry,
    error,
  }),
  Rpc.make("Offline.cancel", { payload: song, error }),
  Rpc.make("Offline.cancelAll", { error }),
  Rpc.make("Offline.getState", { success: OfflineStateSnapshot, error }),
  Rpc.make("Offline.watchState", {
    success: OfflineStateSnapshot,
    stream: true,
    error,
  }),
  Rpc.make("Offline.getCachedSong", {
    payload: song,
    success: Schema.NullOr(CachedSongFile),
    error,
  }),
  Rpc.make("Offline.evict", { payload: song, error }),
  Rpc.make("Offline.setPolicy", { payload: OfflinePolicy, error }),
  Rpc.make("Offline.clearCache", { error }),
);

export const OfflineRpcHandlers = OfflineRpcs.toLayer(
  Effect.gen(function* () {
    const offline = yield* OfflineService;
    return {
      "Offline.enqueue": offline.enqueue,
      "Offline.cancel": ({ songId }) => offline.cancel(songId),
      "Offline.cancelAll": () => offline.cancelAll(),
      "Offline.getState": () => offline.getState,
      "Offline.watchState": () => offline.watchState,
      "Offline.getCachedSong": ({ songId }) => offline.getCachedSong(songId),
      "Offline.evict": ({ songId }) => offline.evict(songId),
      "Offline.setPolicy": offline.setPolicy,
      "Offline.clearCache": () => offline.clearCache(),
    };
  }),
);
