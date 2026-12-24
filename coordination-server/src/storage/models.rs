//! Core data models (design §7). Repository implementations live in
//! `repository.rs`; these structs are the in-memory shapes returned to
//! business modules.

use chrono::{DateTime, Utc};
use uuid::Uuid;

/// The outcome is stored atomically with the transfer so either participant can
/// recover it after a dropped connection or a server restart.
#[derive(Debug, Clone, serde::Serialize, serde::Deserialize)]
pub struct HandoffCommit {
    pub transaction_id: Uuid,
    pub account_id: Uuid,
    pub source: Uuid,
    pub target: Uuid,
    pub generation: i64,
    pub snapshot: crate::protocol::PlaybackSnapshot,
}

/// Account row (design §7.1).
#[derive(Debug, Clone)]
pub struct Account {
    pub id: Uuid,
    /// HMAC lookup key over (normalised identity URL, normalised username).
    pub lookup_key: String,
    pub history_limit: u32,
    pub history_generation: i64,
    pub history_revision: i64,
    pub created_at: DateTime<Utc>,
    pub updated_at: DateTime<Utc>,
    pub deleted_at: Option<DateTime<Utc>>,
}

/// Device row (design §7.2).
#[derive(Debug, Clone)]
pub struct Device {
    pub id: Uuid,
    pub account_id: Uuid,
    pub name: String,
    pub platform: String,
    pub client_version: Option<String>,
    pub capabilities: u32,
    pub created_at: DateTime<Utc>,
    pub last_online_at: Option<DateTime<Utc>>,
    pub revoked_at: Option<DateTime<Utc>>,
    pub history_sync_cursor: i64,
    pub legacy_history_imported: bool,
    /// Argon2id-style hash of the refresh token (we use SHA-256 for first
    /// version; hash storage is the contract, not the algorithm).
    pub refresh_token_hash: String,
    /// Rotating refresh token family id.
    pub refresh_token_family: Uuid,
    pub refresh_token_last_used_at: Option<DateTime<Utc>>,
}

/// Playback session row (design §7.3).
#[derive(Debug, Clone)]
pub struct PlaybackSession {
    pub id: Uuid,
    pub device_id: Uuid,
    pub account_id: Uuid,
    pub generation: i64,
    pub snapshot_revision: i64,
    pub status: SessionStatus,
    pub last_snapshot: Option<String>,
    pub last_snapshot_at: Option<DateTime<Utc>>,
    pub offline_at: Option<DateTime<Utc>>,
    pub transferred_to_device: Option<Uuid>,
    pub transferred_to_session: Option<Uuid>,
    pub created_at: DateTime<Utc>,
    pub updated_at: DateTime<Utc>,
}

/// Session lifecycle (design §7.3).
#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub enum SessionStatus {
    Online,
    Offline,
    Transferred,
}

impl SessionStatus {
    pub fn as_str(self) -> &'static str {
        match self {
            SessionStatus::Online => "online",
            SessionStatus::Offline => "offline",
            SessionStatus::Transferred => "transferred",
        }
    }
    pub fn parse(s: &str) -> Option<Self> {
        match s {
            "online" => Some(SessionStatus::Online),
            "offline" => Some(SessionStatus::Offline),
            "transferred" => Some(SessionStatus::Transferred),
            _ => None,
        }
    }
}

/// One listen of an account's play history.
#[derive(Debug, Clone)]
pub struct HistoryEntry {
    pub event_id: String,
    /// When it started, in ms since the Unix epoch.
    pub played_at: i64,
    /// The song as its device sent it.
    pub song: serde_json::Value,
}

/// The listens stored after a revision, and the state of the whole history.
#[derive(Debug, Clone)]
pub struct HistoryPage {
    pub entries: Vec<HistoryEntry>,
    /// Every listen the account has.
    pub event_ids: Vec<String>,
    pub limit: u32,
    pub latest_revision: i64,
}

/// A device's changes, applied in this order.
#[derive(Debug, Clone, Default)]
pub struct HistoryPush {
    pub limit: Option<u32>,
    /// Raises a lower limit, for a device that joins with more listens.
    pub limit_at_least: Option<u32>,
    /// Listens up to this time (ms) are gone.
    pub cleared_at: Option<i64>,
    pub removed: Vec<String>,
    pub added: Vec<HistoryAdd>,
}

#[derive(Debug, Clone)]
pub struct HistoryAdd {
    pub event_id: String,
    pub played_at: i64,
    /// Compact JSON; `None` refuses the listen.
    pub song: Option<String>,
    /// Puts the song in the place of the one stored for the listen.
    pub replaces: bool,
}

/// The server's side of a push. Times are in ms.
#[derive(Debug, Clone)]
pub struct HistoryPolicy {
    pub now: i64,
    pub min_limit: u32,
    pub max_limit: u32,
    /// How long a removed listen cannot be added again.
    pub removed_retention_ms: i64,
}

#[derive(Debug, Clone, Copy, PartialEq, Eq, serde::Serialize)]
#[serde(rename_all = "snake_case")]
pub enum HistoryAddStatus {
    Stored,
    /// Removed or cleared by another device meanwhile.
    Removed,
    Refused,
}

/// Outcome of one listen, in request order.
#[derive(Debug, Clone)]
pub struct HistoryAddResult {
    pub event_id: String,
    pub status: HistoryAddStatus,
    /// As stored: never later than the server's clock.
    pub played_at: i64,
}

#[derive(Debug, Clone)]
pub struct HistoryPushOutcome {
    pub added: Vec<HistoryAddResult>,
    pub limit: u32,
    pub latest_revision: i64,
    /// Whether the other devices have something to pull.
    pub changed: bool,
}

/// Device presence / connection metadata kept in SQLite (design §9.2,
/// §14 "service restart recovery").
#[derive(Debug, Clone)]
pub struct DevicePresence {
    pub device_id: Uuid,
    pub account_id: Uuid,
    pub is_online: bool,
    pub last_seen_at: Option<DateTime<Utc>>,
    pub last_seq: i64,
}

/// One synced account preference: a last-writer-wins JSON value per
/// (account, namespace, key). A `Null` value is a tombstone; tombstones are
/// kept so removals reach every device.
#[derive(Debug, Clone, PartialEq)]
pub struct AccountPreference {
    pub namespace: String,
    pub key: String,
    pub value: serde_json::Value,
    /// Milliseconds since the Unix epoch, as written (future clocks clamped).
    pub updated_at: i64,
    pub operation_id: String,
    /// Account-wide revision shared by every namespace.
    pub revision: i64,
}

/// A validated preference write, `updated_at` already clamped by the server.
#[derive(Debug, Clone)]
pub struct PreferenceWrite {
    pub operation_id: String,
    pub namespace: String,
    pub key: String,
    pub value: serde_json::Value,
    pub updated_at: i64,
}

/// Why a preference write was not applied.
#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub enum PreferenceRejection {
    /// The stored entry is newer (or the same moment with a greater
    /// operation id).
    Stale,
    /// The account already holds the maximum number of entries.
    LimitExceeded,
}

impl PreferenceRejection {
    pub fn as_str(self) -> &'static str {
        match self {
            PreferenceRejection::Stale => "stale",
            PreferenceRejection::LimitExceeded => "limit_exceeded",
        }
    }
}

/// Outcome of one write, in request order.
#[derive(Debug, Clone)]
pub struct PreferenceWriteResult {
    pub operation_id: String,
    pub accepted: bool,
    pub rejection: Option<PreferenceRejection>,
    /// The entry the server now holds for the key, if any.
    pub entry: Option<AccountPreference>,
}

/// Outcome of a batch of writes applied in one transaction.
#[derive(Debug, Clone)]
pub struct PreferenceApplyOutcome {
    pub results: Vec<PreferenceWriteResult>,
    pub latest_revision: i64,
    /// Distinct namespaces that received a new row version, in write order.
    pub written_namespaces: Vec<String>,
}

/// One page of an incremental preference pull.
#[derive(Debug, Clone)]
pub struct PreferencePage {
    pub entries: Vec<AccountPreference>,
    /// The account's latest revision over every namespace (0 when none).
    pub latest_revision: i64,
    pub has_more: bool,
}
