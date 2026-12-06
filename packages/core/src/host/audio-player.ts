import { Context, type Effect, Schema, type Stream } from "effect";
import { Rpc, RpcGroup } from "effect/rpc";
import { HostError, HostErrorKind, HostHeaders } from "./http.ts";

export const HostAudioSource = Schema.Struct({
  urlOrPath: Schema.String,
  headers: HostHeaders,
  mimeType: Schema.NullOr(Schema.String),
  songId: Schema.String,
});
export type HostAudioSource = typeof HostAudioSource.Type;

export const HostAudioLoadRequest = Schema.Struct({
  source: HostAudioSource,
  loadGeneration: Schema.Int,
  startTimeSec: Schema.Finite,
  autoplay: Schema.Boolean,
});
export type HostAudioLoadRequest = typeof HostAudioLoadRequest.Type;

export const HostAudioPreloadRequest = Schema.Struct({
  source: Schema.NullOr(HostAudioSource),
  loadGeneration: Schema.Int,
});
export type HostAudioPreloadRequest = typeof HostAudioPreloadRequest.Type;

export const HostPlaybackClockAnchor = Schema.Struct({
  // Media position before accounting for output latency.
  baseTimeSec: Schema.Finite,
  // Milliseconds on the host's monotonic clock, as an Int64 decimal string.
  anchorMonotonicMs: Schema.String,
  rate: Schema.Finite,
  outputLatencyMs: Schema.Finite,
  isPlaying: Schema.Boolean,
});
export type HostPlaybackClockAnchor = typeof HostPlaybackClockAnchor.Type;

export const HostAudioPlaybackStatus = Schema.Literals([
  "idle",
  "loading",
  "buffering",
  "playing",
  "paused",
  "ended",
  "failed",
]);
export type HostAudioPlaybackStatus = typeof HostAudioPlaybackStatus.Type;

export const HostAudioPlayerEvent = Schema.Union([
  Schema.TaggedStruct("stateChanged", {
    loadGeneration: Schema.Int,
    status: HostAudioPlaybackStatus,
    durationSec: Schema.NullOr(Schema.Finite),
    sourceIsLocal: Schema.optional(Schema.Boolean),
  }),
  Schema.TaggedStruct("clockAnchor", {
    loadGeneration: Schema.Int,
    anchor: HostPlaybackClockAnchor,
  }),
  Schema.TaggedStruct("buffering", {
    loadGeneration: Schema.Int,
    isBuffering: Schema.Boolean,
    // Buffered position on the media timeline, when known.
    bufferedSec: Schema.NullOr(Schema.Finite),
  }),
  Schema.TaggedStruct("ended", { loadGeneration: Schema.Int }),
  Schema.TaggedStruct("error", {
    loadGeneration: Schema.Int,
    kind: HostErrorKind,
  }),
]);
export type HostAudioPlayerEvent = typeof HostAudioPlayerEvent.Type;

export const HostAudioSeekRequest = Schema.Struct({
  positionSec: Schema.Finite,
});
export type HostAudioSeekRequest = typeof HostAudioSeekRequest.Type;

export const HostAudioGainRequest = Schema.Struct({
  linearGain: Schema.Finite,
});
export type HostAudioGainRequest = typeof HostAudioGainRequest.Type;

export class HostAudioPlayer extends Context.Service<
  HostAudioPlayer,
  {
    readonly load: (
      request: HostAudioLoadRequest,
    ) => Effect.Effect<void, HostError>;
    readonly preloadNext: (
      request: HostAudioPreloadRequest,
    ) => Effect.Effect<void, HostError>;
    readonly play: () => Effect.Effect<void, HostError>;
    readonly pause: () => Effect.Effect<void, HostError>;
    readonly seek: (
      request: HostAudioSeekRequest,
    ) => Effect.Effect<void, HostError>;
    readonly stop: () => Effect.Effect<void, HostError>;
    readonly setGain: (
      request: HostAudioGainRequest,
    ) => Effect.Effect<void, HostError>;
    /** Replay current status and a fresh clock, or the item's terminal ended/error event. */
    readonly events: () => Stream.Stream<HostAudioPlayerEvent, HostError>;
  }
>()("@aonsoku/core/HostAudioPlayer") {}

export const HostAudioPlayerRpcs = RpcGroup.make(
  Rpc.make("HostAudioPlayer.load", {
    payload: HostAudioLoadRequest,
    error: HostError,
  }),
  Rpc.make("HostAudioPlayer.preloadNext", {
    payload: HostAudioPreloadRequest,
    error: HostError,
  }),
  Rpc.make("HostAudioPlayer.play", { error: HostError }),
  Rpc.make("HostAudioPlayer.pause", { error: HostError }),
  Rpc.make("HostAudioPlayer.seek", {
    payload: HostAudioSeekRequest,
    error: HostError,
  }),
  Rpc.make("HostAudioPlayer.stop", { error: HostError }),
  Rpc.make("HostAudioPlayer.setGain", {
    payload: HostAudioGainRequest,
    error: HostError,
  }),
  Rpc.make("HostAudioPlayer.events", {
    stream: true,
    success: HostAudioPlayerEvent,
    error: HostError,
  }),
);
