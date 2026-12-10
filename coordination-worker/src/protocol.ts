// Coordination protocol types — mirrored from src/coordination/types.ts.
// Keep the two files in sync when the versioned wire contract changes; this
// local copy keeps Deploy to Cloudflare's subdirectory source self-contained.
// Mirrors the Rust protocol schema in coordination-server/src/protocol.rs.
// Versioned: all messages carry an explicit protocol version (design §9.1).

export const COORDINATION_PROTOCOL_VERSION = 1;

// Capability flags (design §9.1).
export const CoordinationCapability = {
  NONE: 0,
  HISTORY: 1 << 0,
  OBSERVE: 1 << 1,
  CONTROL: 1 << 2,
  HANDOFF: 1 << 3,
  PREFERENCES: 1 << 4,
} as const;

export type CoordinationCapabilities = number;

// Stable identifiers.
export type DeviceId = string;
export type AccountId = string;
export type SessionId = string;
export type LogicalPlaybackSessionId = string;
export type HistoryEventId = string;
export type HistoryOperationId = string;
export type MessageId = string;
export type ConnectionId = string;

export type Revision = number;
export type SessionGeneration = number;
export type SnapshotRevision = number;
export type ConnectionSeq = number;

// Media kinds — first version only supports songs (design §18).
export type MediaKind = "song";

// Playback snapshot (design §7.3).
export interface PlaybackSnapshot {
  sessionId: SessionId;
  logicalPlaybackSessionId: LogicalPlaybackSessionId;
  mediaKind: MediaKind;
  songId: string;
  progressSeconds: number;
  durationSeconds: number;
  isPlaying: boolean;
  /** Meant to play but waiting for audio; older clients leave it out. */
  isWaiting?: boolean;
  sampledAt: number;
  contextQueue: string[];
  contextIndex: number | null;
  sourceId: string | null;
  sourceName: string | null;
  userQueue: string[];
  inUserQueue: boolean;
  restorePrevious: string[];
  shuffle: boolean;
  repeat: "off" | "one" | "all";
  volume: number | null;
  accumulatedPlaySeconds: number;
  historyWritten: boolean;
  nowPlayingSent: boolean;
  scrobbleSent: boolean;
}

// Remote control commands (design §10).
// Field names use snake_case to match the Rust server protocol
// (RemoteCommand enum uses #[serde(rename_all = "snake_case")] without
// rename_all_fields, so all struct fields are snake_case on the wire).
export type RemoteCommand =
  | { type: "play" }
  | { type: "pause" }
  | { type: "toggle_play_pause" }
  | { type: "previous" }
  | { type: "next" }
  | { type: "seek"; seconds: number }
  | { type: "set_volume"; volume: number }
  | { type: "set_shuffle"; enabled: boolean }
  | { type: "set_repeat"; mode: string }
  | { type: "toggle_like" }
  | { type: "play_song"; song_id: string }
  | { type: "play_album"; album_id: string; index?: number; shuffle?: boolean }
  | {
      type: "play_playlist";
      playlist_id: string;
      index?: number;
      shuffle?: boolean;
    }
  | { type: "add_to_queue_next"; song_ids: string[] }
  | { type: "add_to_queue_last"; song_ids: string[] }
  | { type: "remove_from_queue"; song_ids: string[] }
  | { type: "reorder_queue"; from: number; to: number }
  | { type: "clear_queue" }
  | { type: "play_at_index"; song_ids: string[]; index: number };

// Handoff phases (design §11.1, §12.2).
export type HandoffPhase =
  | "prepare"
  | "prepare_relinquish"
  | "relinquish"
  | "commit"
  | "committed"
  | "failed";

// Error codes (design §13) — must match the Rust ErrorCode enum.
export type CoordinationErrorCode =
  | "authentication_failed"
  | "device_revoked"
  | "target_offline"
  | "unsupported_media"
  | "snapshot_expired"
  | "stale_epoch"
  | "handoff_conflict"
  | "source_changed"
  | "source_pause_timeout"
  | "payload_too_large"
  | "protocol_incompatible"
  | "rate_limited"
  | "bad_message"
  | "not_found"
  | "forbidden"
  | "internal"
  | "challenge_expired"
  | "ticket_expired"
  | "invalid_identity"
  | "ssrf_blocked"
  | "verification_failed"
  | "not_ready";

export interface CoordinationError {
  code: CoordinationErrorCode;
  reason: string;
}

// Realtime envelope (design §9.1). The envelope carries routing metadata and
// a type discriminator matching the payload union.
export interface EnvelopeBase {
  version: number;
  messageId: MessageId;
  connectionId?: ConnectionId | null;
  sourceDeviceId?: DeviceId | null;
  targetDeviceId?: DeviceId | null;
  sessionId?: SessionId | null;
  expectedGeneration?: SessionGeneration | null;
  seq?: ConnectionSeq | null;
  serverTime?: number | null;
}

export type Envelope = EnvelopeBase & Payload;

// Payload types — tagged union (design §9.1, §9.2, §10, §11).
export type Payload =
  | {
      type: "hello";
      protocolVersion: number;
      capabilities: CoordinationCapabilities;
      deviceId?: DeviceId | null;
      ticket: string;
      lastSeq?: ConnectionSeq | null;
    }
  | {
      type: "welcome";
      serverProtocolVersion: number;
      negotiated: CoordinationCapabilities;
      connectionId: ConnectionId;
      deviceId: DeviceId;
      serverTime: number;
    }
  | { type: "heartbeat" }
  | { type: "heartbeat_ack"; serverTime: number }
  | { type: "devices_changed"; devices: DeviceDto[] }
  | { type: "withdraw_snapshot" }
  | { type: "snapshot_withdrawn"; deviceId: DeviceId }
  | {
      type: "snapshot";
      sessionId: SessionId;
      generation: SessionGeneration;
      snapshotRevision: SnapshotRevision;
      snapshot: PlaybackSnapshot;
    }
  | {
      type: "snapshot_projection";
      deviceId: DeviceId;
      sessionId: SessionId;
      generation: SessionGeneration;
      snapshotRevision: SnapshotRevision;
      snapshot: PlaybackSnapshot;
      isOnline: boolean;
      lastConfirmedAt: number;
    }
  | {
      type: "command";
      targetDeviceId: DeviceId;
      expectedGeneration: SessionGeneration;
      command: RemoteCommand;
    }
  | { type: "command_ack"; messageId: MessageId; result: CommandResult }
  | {
      type: "handoff_candidate_request";
      sourceDeviceId: DeviceId;
      expectedGeneration: SessionGeneration;
      expectedSnapshotRevision: SnapshotRevision;
    }
  | {
      type: "handoff_candidate";
      transactionId: string;
      snapshot: PlaybackSnapshot;
      generation: SessionGeneration;
      snapshotRevision: SnapshotRevision;
      deadline: number;
    }
  | {
      type: "target_ready";
      transactionId: string;
      generation: SessionGeneration;
      snapshotRevision: SnapshotRevision;
      sourceDeviceId?: DeviceId | null;
      sessionId?: SessionId | null;
    }
  | {
      type: "prepare_relinquish";
      transactionId: string;
      expectedSnapshotRevision: SnapshotRevision;
      deadline: number;
    }
  | {
      type: "relinquish_ack";
      transactionId: string;
      snapshot: PlaybackSnapshot;
    }
  | {
      type: "handoff_status_request";
      transactionId: string;
      sourceSessionId?: SessionId;
      sourceGeneration?: SessionGeneration;
    }
  | {
      type: "handoff_relinquish_pending";
      transactionId: string;
      deadline: number;
    }
  | {
      type: "handoff_relinquished";
      transactionId: string;
      newGeneration: SessionGeneration;
      transferredToDevice: DeviceId;
    }
  | {
      type: "handoff_committed";
      transactionId: string;
      newGeneration: SessionGeneration;
      snapshot: PlaybackSnapshot;
    }
  | {
      type: "handoff_failed";
      transactionId: string;
      code: CoordinationErrorCode;
    }
  | {
      type: "error";
      code: CoordinationErrorCode;
      reason: string;
      requestId?: string;
    }
  | { type: "capability_disabled"; feature: string }
  | {
      type: "session_superseded";
      supersededGeneration: SessionGeneration;
      transferredToDevice?: DeviceId | null;
    }
  | {
      type: "control_session_begin";
      targetDeviceId: DeviceId;
    }
  | { type: "control_session_end" }
  | { type: "request_snapshots" }
  // Server -> client only, to sockets that negotiated PREFERENCES, after
  // another device wrote account preferences.
  | {
      type: "preferences_changed";
      latestRevision: Revision;
      namespaces: string[];
    };

export type CommandResult =
  | { status: "ok" }
  | { status: "error"; code: CoordinationErrorCode; reason: string };

// HTTP API request/response types (design §6, §8).
export interface ChallengeRequest {
  identityUrl: string;
  username: string;
}
export interface ChallengeResponse {
  challengeId: string;
}

export interface RegisterRequest {
  challengeId: string;
  identityUrl: string;
  username: string;
  authMode: "token" | "password";
  token?: string;
  salt?: string;
  password?: string;
  deviceName: string;
  platform: string;
  clientVersion?: string;
  capabilities?: number;
}
export interface RegisterResponse {
  deviceId: DeviceId;
  accountId: AccountId;
  accessToken: string;
  refreshToken: string;
  expiresIn: number;
  historyLimit: number;
}

export interface TokenRefreshRequest {
  deviceId: DeviceId;
  refreshToken: string;
  challengeId?: string;
  identityUrl?: string;
  username?: string;
  authMode?: "token" | "password";
  token?: string;
  salt?: string;
  password?: string;
}
export interface TokenRefreshResponse {
  accessToken: string;
  refreshToken: string;
  expiresIn: number;
}

export interface WsTicketResponse {
  ticket: string;
  expiresIn: number;
}

export interface DeviceDto {
  id: DeviceId;
  name: string;
  platform: string;
  clientVersion: string | null;
  capabilities: number;
  createdAt: string;
  lastOnlineAt: string | null;
  revokedAt: string | null;
  historySyncCursor: number;
  legacyHistoryImported: boolean;
  isControlling?: boolean;
}

export interface HistoryEntryDto {
  eventId: HistoryEventId;
  revision: Revision;
  logicalPlaybackSessionId: LogicalPlaybackSessionId;
  songId: string;
  songTitle: string | null;
  songArtist: string | null;
  songAlbum: string | null;
  songDuration: number | null;
  clientEnteredAt: string;
  serverClockOffset: number | null;
  serverReceivedAt: string;
  deleted: boolean;
}

export interface HistoryTombstoneDto {
  eventId: HistoryEventId;
  revision: Revision;
  createdAt: string;
}

export interface HistoryPullResponse {
  entries: HistoryEntryDto[];
  tombstones: HistoryTombstoneDto[];
  historyGeneration: number;
  latestRevision: number;
  historyLimit: number;
}

export interface HistoryOperationInput {
  operationId: HistoryOperationId;
  kind: "add" | "delete_one" | "clear" | "set_limit";
  eventId?: HistoryEventId;
  logicalPlaybackSessionId?: LogicalPlaybackSessionId;
  songId?: string;
  songTitle?: string;
  songArtist?: string;
  songAlbum?: string;
  songDuration?: number;
  clientEnteredAt?: string;
  serverClockOffset?: number;
  historyLimit?: number;
}

export interface HistoryPushResult {
  operationId: HistoryOperationId;
  revision: Revision;
  accepted: boolean;
  error: string | null;
}

export interface HistoryPushResponse {
  results: HistoryPushResult[];
}

export interface LegacyImportRequest {
  entries: {
    songId: string;
    songTitle?: string;
    songArtist?: string;
    songAlbum?: string;
    songDuration?: number;
  }[];
}
export interface LegacyImportResponse {
  mergedSongIds: string[];
  isFirstDevice: boolean;
}

// Account preferences: (namespace, key) -> JSON value, last writer wins by
// (updatedAt, operationId). A null value is a tombstone. Mirrored from
// packages/core/src/coordination/preferences.ts.
export interface PreferenceEntry {
  namespace: string;
  key: string;
  /** Any JSON value; null marks a removed key. */
  value: unknown;
  /** Milliseconds since the Unix epoch. */
  updatedAt: number;
  operationId: string;
  revision: Revision;
}

/** `GET /v1/preferences?namespace=&after_revision=&limit=` */
export interface PreferencePullResponse {
  entries: PreferenceEntry[];
  /** The account's latest revision across every namespace. */
  latestRevision: Revision;
  hasMore: boolean;
}

export interface PreferenceOperationInput {
  operationId: string;
  namespace: string;
  key: string;
  /** Any JSON value; missing or null removes the key. */
  value?: unknown;
  updatedAt: number;
}

/** `POST /v1/preferences` body. */
export interface PreferencePushRequest {
  operations: PreferenceOperationInput[];
}

export interface PreferencePushResult {
  operationId: string;
  accepted: boolean;
  error: "stale" | "limit_exceeded" | null;
  /** The entry the server holds for the key after the operation, if any. */
  entry: PreferenceEntry | null;
}

export interface PreferencePushResponse {
  results: PreferencePushResult[];
  latestRevision: Revision;
}
