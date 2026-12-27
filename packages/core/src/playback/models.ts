import { Schema } from "effect";
import { PlaybackSnapshot } from "../coordination/models.ts";
import {
  HostAudioPlaybackStatus,
  HostPlaybackClockAnchor,
  isSqlInt64,
} from "../host/index.ts";
import { HandoffQueueState, QueueSong } from "../queue/models.ts";

export { QueueSongReplayGain } from "../queue/models.ts";

export const PlaybackErrorKind = Schema.Literals([
  "player",
  "network",
  "storage",
  "notSignedIn",
  "invalidInput",
  "cancelled",
]);
export type PlaybackErrorKind = typeof PlaybackErrorKind.Type;

export class PlaybackError extends Schema.TaggedError<PlaybackError>()(
  "PlaybackError",
  { kind: PlaybackErrorKind },
) {}

export const ReplayGainMode = Schema.Literals(["off", "track", "album"]);
export type ReplayGainMode = typeof ReplayGainMode.Type;

export const ReplayGainSettings = Schema.Struct({
  mode: ReplayGainMode,
  preAmpDb: Schema.Finite,
  defaultGainDb: Schema.Finite,
});
export type ReplayGainSettings = typeof ReplayGainSettings.Type;

export const SleepTimerState = Schema.Union([
  Schema.TaggedStruct("inactive", {}),
  Schema.TaggedStruct("duration", { endsAtMs: Schema.String }),
  Schema.TaggedStruct("endOfTrack", {}),
]);
export type SleepTimerState = typeof SleepTimerState.Type;

export const SleepTimerInput = Schema.Union([
  Schema.TaggedStruct("duration", { durationMs: Schema.Int }),
  Schema.TaggedStruct("endOfTrack", {}),
]);
export type SleepTimerInput = typeof SleepTimerInput.Type;

export const PlaybackSourceMode = Schema.Literals([
  "none",
  "localFile",
  "remoteStream",
]);
export type PlaybackSourceMode = typeof PlaybackSourceMode.Type;

export const PlaybackState = Schema.Struct({
  status: HostAudioPlaybackStatus,
  currentSong: Schema.NullOr(QueueSong),
  positionSec: Schema.Finite,
  durationSec: Schema.Finite,
  bufferedSec: Schema.Finite,
  volume: Schema.Finite,
  effectiveGain: Schema.Finite,
  clockAnchor: Schema.NullOr(HostPlaybackClockAnchor),
  sleepTimer: SleepTimerState,
  sourceMode: PlaybackSourceMode,
  errorMessage: Schema.NullOr(Schema.String),
  /** False once no address of the server answers. */
  serverReachable: Schema.optional(Schema.Boolean),
  /**
   * Grows when playback moves on to a song kept on the device because the
   * server does not answer, once for each time the server goes away.
   */
  offlineSkips: Schema.optional(Schema.Int),
});
export type PlaybackState = typeof PlaybackState.Type;

export const CommittedHandoffInput = Schema.Struct({
  snapshot: PlaybackSnapshot,
  songs: Schema.Array(QueueSong),
  generation: Schema.Int,
  autoplay: Schema.Boolean,
});
export type CommittedHandoffInput = typeof CommittedHandoffInput.Type;

export const PlaybackEpisodeRecord = Schema.Struct({
  id: Schema.String,
  startedAtMs: Schema.String,
  accumulatedPlaySeconds: Schema.Finite,
  historyWritten: Schema.Boolean,
  nowPlayingSent: Schema.Boolean,
  scrobbleSent: Schema.Boolean,
  nowPlayingOutcome: Schema.optional(Schema.Literals(["pending", "acknowledged", "uncertain", "rejected"])),
  ownership: Schema.optional(Schema.Literals(["local", "preparing", "relinquishing", "transferred"])),
});
export type PlaybackEpisodeRecord = typeof PlaybackEpisodeRecord.Type;

export const PlaybackPersistRecord = Schema.Struct({
  queue: HandoffQueueState,
  currentSong: Schema.NullOr(QueueSong),
  positionSec: Schema.Finite,
  savedAtMs: Schema.String,
  volume: Schema.Finite,
  sourceMode: PlaybackSourceMode,
  replayGain: ReplayGainSettings,
  episode: Schema.NullOr(PlaybackEpisodeRecord),
  sessionId: Schema.optional(Schema.String),
  generation: Schema.optional(Schema.Int),
});
export type PlaybackPersistRecord = typeof PlaybackPersistRecord.Type;

export function isPlaybackTimestamp(value: string): boolean {
  return !value.startsWith("-") && isSqlInt64(value);
}
