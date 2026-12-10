import { Schema } from "effect";

export const QueueSourceId = Schema.Union([
  Schema.TaggedStruct("album", { id: Schema.String }),
  Schema.TaggedStruct("playlist", { id: Schema.String }),
  Schema.TaggedStruct("radio", { id: Schema.String }),
  Schema.TaggedStruct("artist", { id: Schema.String }),
  Schema.TaggedStruct("genre", { id: Schema.String }),
]);
export type QueueSourceId = typeof QueueSourceId.Type;

export const LoopState = Schema.Literals(["off", "one", "all"]);
export type LoopState = typeof LoopState.Type;

export const UserQueuePosition = Schema.Literals(["next", "last"]);
export type UserQueuePosition = typeof UserQueuePosition.Type;

export const QueueTier = Schema.Literals(["context", "user"]);
export type QueueTier = typeof QueueTier.Type;

export const QueueAdvanceReason = Schema.Literals([
  "next",
  "previous",
  "ended",
  "skip",
]);
export type QueueAdvanceReason = typeof QueueAdvanceReason.Type;

export const QueueContentsReason = Schema.Literals([
  "shuffle",
  "unshuffle",
  "user-queue-consumed",
  "queue-edit",
]);
export type QueueContentsReason = typeof QueueContentsReason.Type;

const OptionalString = Schema.optional(Schema.NullOr(Schema.String));
const OptionalNumber = Schema.optional(Schema.NullOr(Schema.Finite));

export const QueueSongReplayGain = Schema.Struct({
  trackGain: OptionalNumber,
  trackPeak: OptionalNumber,
  albumGain: OptionalNumber,
  albumPeak: OptionalNumber,
});
export type QueueSongReplayGain = typeof QueueSongReplayGain.Type;

export const QueueSong = Schema.Struct({
  id: Schema.String,
  title: Schema.String,
  artist: Schema.String,
  artistId: OptionalString,
  album: Schema.String,
  albumId: OptionalString,
  duration: Schema.Finite,
  coverArtId: OptionalString,
  streamUrl: Schema.String,
  cachedFileUri: OptionalString,
  replayGain: Schema.optional(Schema.NullOr(QueueSongReplayGain)),
  extraJson: OptionalString,
});
export type QueueSong = typeof QueueSong.Type;

/**
 * What the next shuffle leaves out (`Queue.setShuffleSkip`): the account's
 * marked songs and albums, and whether playlists honour them on this device.
 */
export const QueueShuffleSkip = Schema.Struct({
  songIds: Schema.Array(Schema.String),
  albumIds: Schema.Array(Schema.String),
  skipInPlaylists: Schema.Boolean,
});
export type QueueShuffleSkip = typeof QueueShuffleSkip.Type;

export const QueueContextState = Schema.Struct({
  songs: Schema.Array(QueueSong),
  currentIndex: Schema.Int,
  sourceId: Schema.NullOr(QueueSourceId),
  sourceName: Schema.NullOr(Schema.String),
});
export type QueueContextState = typeof QueueContextState.Type;

export const HandoffQueueState = Schema.Struct({
  contextQueue: QueueContextState,
  userQueue: Schema.Array(QueueSong),
  originalContextSongs: Schema.Array(QueueSong),
  originalUserSongs: Schema.Array(QueueSong),
  shuffleHistory: Schema.Array(Schema.String),
  shuffleStartHistory: Schema.Array(Schema.String),
  playedUserQueueHistory: Schema.Array(QueueSong),
  isInUserQueue: Schema.Boolean,
  isShuffleActive: Schema.Boolean,
  loopState: LoopState,
});
export type HandoffQueueState = typeof HandoffQueueState.Type;

export const QueueFullState = Schema.Struct({
  ...HandoffQueueState.fields,
  currentSongId: Schema.NullOr(Schema.String),
  isRestored: Schema.Boolean,
});
export type QueueFullState = typeof QueueFullState.Type;

export const QueueActionEffect = Schema.Union([
  Schema.TaggedStruct("loadSong", {
    song: QueueSong,
    // An omitted autoplay preserves the player's current intent.
    autoplay: Schema.optional(Schema.Boolean),
    startTime: Schema.optional(Schema.Finite),
  }),
  Schema.TaggedStruct("seekToStart", { song: QueueSong }),
  Schema.TaggedStruct("exhausted", {}),
]);
export type QueueActionEffect = typeof QueueActionEffect.Type;

export const QueueEvent = Schema.Union([
  Schema.TaggedStruct("queueStateChanged", {
    currentIndex: Schema.Int,
    songId: Schema.String,
    reason: QueueAdvanceReason,
    isInUserQueue: Schema.Boolean,
  }),
  Schema.TaggedStruct("queueContentsChanged", { reason: QueueContentsReason }),
]);
export type QueueEvent = typeof QueueEvent.Type;

export const QueueMutationResult = Schema.Struct({
  state: QueueFullState,
  action: Schema.NullOr(QueueActionEffect),
  events: Schema.Array(QueueEvent),
});
export type QueueMutationResult = typeof QueueMutationResult.Type;

export class QueueError extends Schema.TaggedError<QueueError>()("QueueError", {
  message: Schema.String,
}) {}
