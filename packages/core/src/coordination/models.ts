import { Option, Schema } from "effect";

export const COORDINATION_PROTOCOL_VERSION = 1;

export const CoordinationCapability = {
  NONE: 0,
  HISTORY: 1 << 0,
  OBSERVE: 1 << 1,
  CONTROL: 1 << 2,
  HANDOFF: 1 << 3,
} as const;

export const CoordinationRepeatMode = Schema.Literals(["off", "one", "all"]);
export const HandoffPhase = Schema.Literals([
  "prepare",
  "prepare_relinquish",
  "relinquish",
  "commit",
  "committed",
  "failed",
]);

export const PlaybackSnapshot = Schema.Struct({
  sessionId: Schema.String,
  generation: Schema.optional(Schema.Int),
  logicalPlaybackSessionId: Schema.String,
  mediaKind: Schema.Literal("song"),
  songId: Schema.String,
  progressSeconds: Schema.Finite,
  durationSeconds: Schema.Finite,
  isPlaying: Schema.Boolean,
  sampledAt: Schema.Finite,
  contextQueue: Schema.Array(Schema.String),
  contextIndex: Schema.NullOr(Schema.Int),
  sourceId: Schema.NullOr(Schema.String),
  sourceName: Schema.NullOr(Schema.String),
  userQueue: Schema.Array(Schema.String),
  inUserQueue: Schema.Boolean,
  restorePrevious: Schema.Array(Schema.String),
  shuffle: Schema.Boolean,
  repeat: CoordinationRepeatMode,
  volume: Schema.NullOr(Schema.Finite),
  accumulatedPlaySeconds: Schema.Finite,
  historyWritten: Schema.Boolean,
  nowPlayingSent: Schema.Boolean,
  scrobbleSent: Schema.Boolean,
});
export type PlaybackSnapshot = typeof PlaybackSnapshot.Type;

const collectionOptions = {
  index: Schema.optional(Schema.Int),
  shuffle: Schema.optional(Schema.Boolean),
};
const songIds = Schema.Array(Schema.String);

export const RemoteCommand = Schema.Union([
  Schema.TaggedStruct("play", {}),
  Schema.TaggedStruct("pause", {}),
  Schema.TaggedStruct("togglePlayPause", {}),
  Schema.TaggedStruct("previous", {}),
  Schema.TaggedStruct("next", {}),
  Schema.TaggedStruct("seek", { seconds: Schema.Finite }),
  Schema.TaggedStruct("setVolume", { volume: Schema.Finite }),
  Schema.TaggedStruct("setShuffle", { enabled: Schema.Boolean }),
  Schema.TaggedStruct("setRepeat", { mode: CoordinationRepeatMode }),
  Schema.TaggedStruct("toggleLike", {}),
  Schema.TaggedStruct("playSong", { songId: Schema.String }),
  Schema.TaggedStruct("playAlbum", {
    albumId: Schema.String,
    ...collectionOptions,
  }),
  Schema.TaggedStruct("playPlaylist", {
    playlistId: Schema.String,
    ...collectionOptions,
  }),
  Schema.TaggedStruct("addToQueueNext", { songIds }),
  Schema.TaggedStruct("addToQueueLast", { songIds }),
  Schema.TaggedStruct("removeFromQueue", { songIds }),
  Schema.TaggedStruct("reorderQueue", { from: Schema.Int, to: Schema.Int }),
  Schema.TaggedStruct("clearQueue", {}),
  Schema.TaggedStruct("playAtIndex", { songIds, index: Schema.Int }),
]);
export type RemoteCommand = typeof RemoteCommand.Type;

function snakeCase(value: string) {
  return value.replace(/[A-Z]/g, (letter) => `_${letter.toLowerCase()}`);
}

function camelCase(value: string) {
  return value.replace(/_([a-z])/g, (_, letter: string) =>
    letter.toUpperCase(),
  );
}

export function encodeRemoteCommand({ _tag, ...fields }: RemoteCommand) {
  return {
    ...Object.fromEntries(
      Object.entries(fields).map(([name, value]) => [snakeCase(name), value]),
    ),
    type: snakeCase(_tag),
  };
}

const decodeCommand = Schema.decodeUnknownOption(RemoteCommand);

export function decodeRemoteCommand(wire: unknown): RemoteCommand | undefined {
  if (!wire || typeof wire !== "object" || !("type" in wire)) return;
  const { type, ...fields } = wire;
  if (typeof type !== "string" || !/^[a-z]+(?:_[a-z]+)*$/.test(type)) return;
  return Option.getOrUndefined(
    decodeCommand({
      ...Object.fromEntries(
        Object.entries(fields)
          .filter(
            ([name, value]) =>
              /^[a-z]+(?:_[a-z]+)*$/.test(name) &&
              // Rust serializes absent collection options as null.
              !(
                value === null &&
                (name === "index" || name === "shuffle") &&
                (type === "play_album" || type === "play_playlist")
              ),
          )
          .map(([name, value]) => [camelCase(name), value]),
      ),
      _tag: camelCase(type),
    }),
  );
}

export const CoordinationDevice = Schema.Struct({
  id: Schema.String,
  name: Schema.String,
  platform: Schema.String,
  clientVersion: Schema.NullOr(Schema.String),
  capabilities: Schema.Int,
  createdAt: Schema.String,
  lastOnlineAt: Schema.NullOr(Schema.String),
  revokedAt: Schema.NullOr(Schema.String),
  historySyncCursor: Schema.Int,
  legacyHistoryImported: Schema.Boolean,
  isControlling: Schema.optional(Schema.Boolean),
});

export const CoordinationProjection = Schema.Struct({
  deviceId: Schema.String,
  sessionId: Schema.String,
  generation: Schema.Int,
  snapshotRevision: Schema.Int,
  snapshot: PlaybackSnapshot,
  isOnline: Schema.Boolean,
  lastConfirmedAt: Schema.Finite,
});
export type CoordinationProjection = typeof CoordinationProjection.Type;

export const CoordinationConnectionState = Schema.Literals([
  "disconnected",
  "connecting",
  "authenticating",
  "connected",
  "reconnecting",
  "error",
]);

export const CoordinationErrorCode = Schema.Literals([
  "authentication_failed",
  "device_revoked",
  "target_offline",
  "unsupported_media",
  "snapshot_expired",
  "stale_epoch",
  "handoff_conflict",
  "source_changed",
  "source_pause_timeout",
  "payload_too_large",
  "protocol_incompatible",
  "rate_limited",
  "bad_message",
  "not_found",
  "forbidden",
  "internal",
  "challenge_expired",
  "ticket_expired",
  "invalid_identity",
  "ssrf_blocked",
  "verification_failed",
  "not_ready",
  "not_connected",
  "not_signed_in",
  "timeout",
  "storage",
  "transport",
]);
export type CoordinationErrorCode = typeof CoordinationErrorCode.Type;

export class CoordinationError extends Schema.TaggedError<CoordinationError>()(
  "CoordinationError",
  { code: CoordinationErrorCode },
) {}

export const CoordinationState = Schema.Struct({
  connectionState: CoordinationConnectionState,
  deviceId: Schema.NullOr(Schema.String),
  accountId: Schema.NullOr(Schema.String),
  devices: Schema.Array(CoordinationDevice),
  deviceSnapshots: Schema.Record(Schema.String, CoordinationProjection),
  localSnapshot: Schema.NullOr(PlaybackSnapshot),
  generation: Schema.Int,
  snapshotRevision: Schema.Int,
  handoffPhase: Schema.NullOr(HandoffPhase),
  lastError: Schema.NullOr(CoordinationErrorCode),
});
export type CoordinationState = typeof CoordinationState.Type;

export const CoordinationEvent = Schema.Union([
  Schema.TaggedStruct("remoteCommand", {
    messageId: Schema.String,
    command: RemoteCommand,
    sourceDeviceId: Schema.NullOr(Schema.String),
  }),
  Schema.TaggedStruct("sessionSuperseded", {
    supersededGeneration: Schema.Int,
    transferredToDevice: Schema.NullOr(Schema.String),
  }),
  Schema.TaggedStruct("handoffPrepared", {
    transactionId: Schema.String,
    role: Schema.Literals(["source", "target"]),
    snapshot: PlaybackSnapshot,
    deadline: Schema.Finite,
  }),
  Schema.TaggedStruct("handoffCommitted", {
    transactionId: Schema.String,
    newGeneration: Schema.Int,
    autoplay: Schema.Boolean,
    snapshot: PlaybackSnapshot,
  }),
  Schema.TaggedStruct("handoffFailed", {
    transactionId: Schema.NullOr(Schema.String),
    code: CoordinationErrorCode,
    rollbackSnapshot: Schema.NullOr(PlaybackSnapshot),
  }),
  Schema.TaggedStruct("deviceRevoked", {
    deviceId: Schema.NullOr(Schema.String),
  }),
]);
export type CoordinationEvent = typeof CoordinationEvent.Type;
