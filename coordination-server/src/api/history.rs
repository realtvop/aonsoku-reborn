//! Play history sync HTTP handlers.
//!
//! - `GET /v1/history?after_revision=` — the listens stored after a revision,
//!   and the IDs of all the account has.
//! - `POST /v1/history` — a device's limit, clear, removals and listens,
//!   applied in that order in one transaction. Other devices of the account
//!   whose connection negotiated [`CapabilitySet::HISTORY_SYNC`] then receive
//!   `history_changed`.
//!
//! A malformed request is rejected whole with `400 bad_message`; a song that
//! cannot be stored is only refused itself.

use std::collections::HashMap;

use axum::{
    body::Bytes,
    extract::{Json, Query, State},
    http::StatusCode,
};
use serde::Serialize;
use serde_json::Value;
use uuid::Uuid;

use crate::api::extract::Authenticated;
use crate::errors::{ApiError, CoordinationError};
use crate::protocol::{CapabilitySet, DeviceId, Envelope, Payload, PROTOCOL_VERSION};
use crate::server::AppState;
use crate::storage::models::{HistoryAdd, HistoryAddStatus, HistoryPolicy, HistoryPush};
use crate::storage::repository::HistoryRepository;

/// Listens, and removals, one POST may carry.
const MAX_ITEMS: usize = 1000;
const MAX_EVENT_ID_LEN: usize = 128;
const MAX_SONG_BYTES: usize = 16 * 1024;
/// `Number.MAX_SAFE_INTEGER`: clients keep times in JS numbers.
const MAX_SAFE_INTEGER: i64 = (1 << 53) - 1;

type ApiResult<T> = Result<Json<T>, (StatusCode, Json<ApiError>)>;

/// GET /v1/history
pub async fn get_history(
    State(state): State<AppState>,
    Authenticated(claims): Authenticated,
    Query(params): Query<HashMap<String, String>>,
) -> ApiResult<HistoryPullResponse> {
    let after_revision = match params.get("after_revision") {
        Some(raw) => raw
            .parse::<i64>()
            .map_err(|_| map_err(bad("invalid after_revision")))?,
        None => 0,
    };
    let page = state
        .repos
        .history
        .list_after(claims.account_id, after_revision)
        .await
        .map_err(map_err)?;
    Ok(Json(HistoryPullResponse {
        entries: page
            .entries
            .into_iter()
            .map(|entry| HistoryEntryDto {
                event_id: entry.event_id,
                played_at: entry.played_at,
                song: entry.song,
            })
            .collect(),
        event_ids: page.event_ids,
        limit: page.limit,
        latest_revision: page.latest_revision,
    }))
}

/// POST /v1/history
///
/// The body is read as raw bytes so every malformed shape, not only invalid
/// JSON, answers `400 bad_message`.
pub async fn post_history(
    State(state): State<AppState>,
    Authenticated(claims): Authenticated,
    body: Bytes,
) -> ApiResult<HistoryPushResponse> {
    let push = parse_push(&body).map_err(map_err)?;
    let policy = HistoryPolicy {
        now: chrono::Utc::now().timestamp_millis(),
        min_limit: state.config.min_history_limit,
        max_limit: state.config.max_history_limit,
        removed_retention_ms: state.config.tombstone_retention.num_milliseconds(),
    };
    // The repository refuses a deleted account inside its transaction, so a
    // write racing `DELETE /v1/account` cannot leave rows behind.
    let outcome = state
        .repos
        .history
        .apply(claims.account_id, &push, &policy)
        .await
        .map_err(map_err)?;
    if outcome.changed {
        broadcast_history_changed(
            &state,
            claims.account_id,
            claims.device_id,
            outcome.latest_revision,
        );
    }
    Ok(Json(HistoryPushResponse {
        added: outcome
            .added
            .into_iter()
            .map(|result| HistoryAddResultDto {
                event_id: result.event_id,
                status: result.status,
                played_at: result.played_at,
            })
            .collect(),
        limit: outcome.limit,
        latest_revision: outcome.latest_revision,
    }))
}

/// Tell the account's other live connections that understand history sync to
/// pull. The writing device pulls by itself.
fn broadcast_history_changed(
    state: &AppState,
    account_id: Uuid,
    writer: DeviceId,
    latest_revision: i64,
) {
    let targets = state
        .realtime
        .online_devices_with_capability(account_id, CapabilitySet::HISTORY_SYNC);
    for target in targets.into_iter().filter(|target| *target != writer) {
        let envelope = Envelope {
            version: PROTOCOL_VERSION,
            message_id: Uuid::new_v4(),
            connection_id: None,
            source_device_id: None,
            target_device_id: Some(target),
            session_id: None,
            expected_generation: None,
            seq: None,
            server_time: Some(chrono::Utc::now().timestamp()),
            payload: Payload::HistoryChanged { latest_revision },
        };
        let _ = state.realtime.send(target, envelope);
    }
}

fn parse_push(body: &[u8]) -> Result<HistoryPush, CoordinationError> {
    let body: Value = serde_json::from_slice(body).map_err(|_| bad("body must be JSON"))?;
    let removed = items(&body, "removed")?
        .iter()
        .map(event_id)
        .collect::<Result<_, _>>()?;
    let added = items(&body, "added")?
        .iter()
        .map(|item| {
            Ok(HistoryAdd {
                event_id: event_id(&item["eventId"])?,
                played_at: positive(&item["playedAt"], "playedAt")?
                    .ok_or_else(|| bad("invalid playedAt"))?,
                song: song_text(&item["song"]),
                replaces: item["replaces"].as_bool().unwrap_or(false),
            })
        })
        .collect::<Result<_, CoordinationError>>()?;
    let limit = |name: &str| -> Result<Option<u32>, CoordinationError> {
        Ok(positive(&body[name], name)?.map(|limit| u32::try_from(limit).unwrap_or(u32::MAX)))
    };
    Ok(HistoryPush {
        limit: limit("limit")?,
        limit_at_least: limit("limitAtLeast")?,
        cleared_at: positive(&body["clearedAt"], "clearedAt")?,
        removed,
        added,
    })
}

fn items<'a>(body: &'a Value, name: &str) -> Result<&'a [Value], CoordinationError> {
    let items = body[name]
        .as_array()
        .ok_or_else(|| bad(format!("{name} must be an array")))?;
    if items.len() > MAX_ITEMS {
        return Err(bad(format!("too many items in {name}")));
    }
    Ok(items)
}

/// 1..=128 characters of `[A-Za-z0-9_-]`.
fn event_id(value: &Value) -> Result<String, CoordinationError> {
    value
        .as_str()
        .filter(|id| {
            !id.is_empty()
                && id.len() <= MAX_EVENT_ID_LEN
                && id
                    .bytes()
                    .all(|b| b.is_ascii_alphanumeric() || b == b'_' || b == b'-')
        })
        .map(str::to_owned)
        .ok_or_else(|| bad("invalid eventId"))
}

/// A positive safe integer; `None` for null or a missing field.
fn positive(value: &Value, name: &str) -> Result<Option<i64>, CoordinationError> {
    if value.is_null() {
        return Ok(None);
    }
    value
        .as_i64()
        .filter(|n| (1..=MAX_SAFE_INTEGER).contains(n))
        .map(Some)
        .ok_or_else(|| bad(format!("invalid {name}")))
}

/// The compact JSON of a song with an ID; `None` if it cannot be stored.
fn song_text(song: &Value) -> Option<String> {
    song["id"].as_str().filter(|id| !id.is_empty())?;
    Some(song.to_string()).filter(|text| text.len() <= MAX_SONG_BYTES)
}

fn bad(reason: impl Into<String>) -> CoordinationError {
    CoordinationError::bad_message(reason)
}

fn map_err(e: CoordinationError) -> (StatusCode, Json<ApiError>) {
    let status = StatusCode::from_u16(e.http_status()).unwrap_or(StatusCode::INTERNAL_SERVER_ERROR);
    (status, Json(ApiError::from(&e)))
}

#[derive(Debug, Serialize)]
#[serde(rename_all = "camelCase")]
pub struct HistoryEntryDto {
    pub event_id: String,
    pub played_at: i64,
    pub song: Value,
}

#[derive(Debug, Serialize)]
#[serde(rename_all = "camelCase")]
pub struct HistoryPullResponse {
    pub entries: Vec<HistoryEntryDto>,
    pub event_ids: Vec<String>,
    pub limit: u32,
    pub latest_revision: i64,
}

#[derive(Debug, Serialize)]
#[serde(rename_all = "camelCase")]
pub struct HistoryAddResultDto {
    pub event_id: String,
    pub status: HistoryAddStatus,
    pub played_at: i64,
}

#[derive(Debug, Serialize)]
#[serde(rename_all = "camelCase")]
pub struct HistoryPushResponse {
    pub added: Vec<HistoryAddResultDto>,
    pub limit: u32,
    pub latest_revision: i64,
}
