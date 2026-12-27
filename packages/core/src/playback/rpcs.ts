import { Effect, Schema } from "effect";
import { Rpc, RpcGroup } from "effect/rpc";
import { PlaybackSnapshot } from "../coordination/models.ts";
import { HandoffQueueState, QueueSong, QueueTier } from "../queue/models.ts";
import {
  CommittedHandoffInput, PlaybackError, PlaybackState, ReplayGainSettings, SleepTimerInput,
} from "./models.ts";
import { PlaybackOrchestrator } from "./playback-orchestrator.ts";

const error = { error: PlaybackError };
export const PlaybackRpcs = RpcGroup.make(
  Rpc.make("Playback.getState", { ...error, success: PlaybackState }),
  Rpc.make("Playback.watchState", { ...error, success: PlaybackState, stream: true }),
  Rpc.make("Playback.play", { ...error, payload: { songId: Schema.optional(Schema.String) } }),
  Rpc.make("Playback.pause", error),
  Rpc.make("Playback.togglePlayPause", error),
  Rpc.make("Playback.seek", { ...error, payload: { positionSec: Schema.Finite } }),
  Rpc.make("Playback.next", error),
  Rpc.make("Playback.previous", error),
  Rpc.make("Playback.playAtIndex", {
    ...error,
    payload: {
      index: Schema.Int,
      tier: Schema.optional(QueueTier),
      startTime: Schema.optional(Schema.Finite),
    },
  }),
  Rpc.make("Playback.stop", error),
  Rpc.make("Playback.clear", error),
  Rpc.make("Playback.setVolume", { ...error, payload: { volume: Schema.Finite } }),
  Rpc.make("Playback.setReplayGainConfig", { ...error, payload: ReplayGainSettings }),
  Rpc.make("Playback.setSleepTimer", { ...error, payload: { timer: SleepTimerInput } }),
  Rpc.make("Playback.clearSleepTimer", error),
  Rpc.make("Playback.setServerReachable", {
    ...error,
    payload: {
      reachable: Schema.Boolean,
      /** Songs the host can play from files the Offline domain does not know. */
      localSongIds: Schema.Array(Schema.String),
    },
  }),
  Rpc.make("Playback.restorePersistedState", { ...error, success: PlaybackState }),
  Rpc.make("Playback.importLegacyQueue", {
    ...error, payload: { queue: HandoffQueueState, positionSec: Schema.Finite },
  }),
  Rpc.make("Playback.exportHandoffSnapshot", { ...error, success: Schema.NullOr(PlaybackSnapshot) }),
  Rpc.make("Playback.applyHandoffSnapshot", {
    ...error,
    payload: {
      snapshot: PlaybackSnapshot,
      songs: Schema.Array(QueueSong),
      prepare: Schema.optional(Schema.Boolean),
    },
  }),
  Rpc.make("Playback.applyCommittedHandoffSnapshot", {
    ...error,
    payload: CommittedHandoffInput,
  }),
);

export const PlaybackRpcHandlers = PlaybackRpcs.toLayer(Effect.gen(function* () {
  const playback = yield* PlaybackOrchestrator;
  return {
    "Playback.getState": () => playback.getState,
    "Playback.watchState": () => playback.watchState,
    "Playback.play": ({ songId }) => playback.play(songId),
    "Playback.pause": () => playback.pause,
    "Playback.togglePlayPause": () => playback.togglePlayPause,
    "Playback.seek": ({ positionSec }) => playback.seek(positionSec),
    "Playback.next": () => playback.next,
    "Playback.previous": () => playback.previous,
    "Playback.playAtIndex": (options) => playback.playAtIndex(options),
    "Playback.stop": () => playback.stop,
    "Playback.clear": () => playback.clear,
    "Playback.setVolume": ({ volume }) => playback.setVolume(volume),
    "Playback.setReplayGainConfig": (settings) => playback.setReplayGainConfig(settings),
    "Playback.setSleepTimer": ({ timer }) => playback.setSleepTimer(timer),
    "Playback.clearSleepTimer": () => playback.clearSleepTimer,
    "Playback.setServerReachable": ({ reachable, localSongIds }) =>
      playback.setServerReachable(reachable, localSongIds),
    "Playback.restorePersistedState": () => playback.restorePersistedState,
    "Playback.importLegacyQueue": ({ queue, positionSec }) => playback.importLegacyQueue(queue, positionSec),
    "Playback.exportHandoffSnapshot": () => playback.exportHandoffSnapshot,
    "Playback.applyHandoffSnapshot": ({ snapshot, songs, prepare }) => playback.applyHandoffSnapshot(snapshot, songs, prepare),
    "Playback.applyCommittedHandoffSnapshot": playback.applyCommittedHandoffSnapshot,
  };
}));
