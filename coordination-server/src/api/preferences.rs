//! Account preference sync HTTP handlers.
//!
//! - `GET /v1/preferences?namespace=&after_revision=&limit=` — incremental
//!   pull, ordered by the account-wide revision.
//! - `POST /v1/preferences` — last-writer-wins writes applied in one
//!   transaction. Other devices of the account whose connection negotiated
//!   [`CapabilitySet::PREFERENCES`] then receive `preferences_changed`.
//!
//! Any malformed request is rejected whole with `400 bad_message`.

use std::collections::HashMap;

use axum::{
    body::Bytes,
    extract::{Json, Query, State},
    http::StatusCode,
};
use serde::Serialize;
use serde_json::{Map, Value};
use uuid::Uuid;

use crate::api::extract::Authenticated;
use crate::errors::{ApiError, CoordinationError};
use crate::protocol::{CapabilitySet, DeviceId, Envelope, Payload, PROTOCOL_VERSION};
use crate::server::AppState;
use crate::storage::models::{AccountPreference, PreferenceWrite, PreferenceWriteResult};
use crate::storage::repository::{AccountRepository, PreferenceRepository};

/// Operations one POST may carry.
pub const MAX_OPERATIONS: usize = 1000;
/// Rows (tombstones included) an account may hold over every namespace.
pub const MAX_ENTRIES_PER_ACCOUNT: u32 = 10_000;
/// How far ahead of the server clock an `updatedAt` may be stored.
pub const MAX_FUTURE_SKEW_MS: i64 = 300_000;

const MAX_OPERATION_ID_LEN: usize = 128;
const MAX_NAMESPACE_LEN: usize = 64;
const MAX_KEY_BYTES: usize = 256;
const MAX_VALUE_BYTES: usize = 4096;
/// `Number.MAX_SAFE_INTEGER`: clients keep timestamps in JS numbers.
const MAX_SAFE_INTEGER: u64 = (1 << 53) - 1;
const DEFAULT_PULL_LIMIT: i64 = 500;
const MAX_PULL_LIMIT: i64 = 1000;

type ApiResult<T> = Result<Json<T>, (StatusCode, Json<ApiError>)>;

/// GET /v1/preferences
pub async fn get_preferences(
    State(state): State<AppState>,
    Authenticated(claims): Authenticated,
    Query(params): Query<HashMap<String, String>>,
) -> ApiResult<PreferencePullResponse> {
    let namespace = match params.get("namespace") {
        Some(namespace) if valid_namespace(namespace) => Some(namespace.as_str()),
        Some(_) => return Err(map_err(bad("invalid namespace"))),
        None => None,
    };
    let after_revision = integer_param(&params, "after_revision", 0)?.max(0);
    let limit = integer_param(&params, "limit", DEFAULT_PULL_LIMIT)?.clamp(1, MAX_PULL_LIMIT);

    state
        .repos
        .accounts
        .find_by_id(claims.account_id)
        .await
        .map_err(map_err)?
        .ok_or_else(|| map_err(CoordinationError::not_found("account not found")))?;
    let page = state
        .repos
        .preferences
        .list_after(claims.account_id, namespace, after_revision, limit as u32)
        .await
        .map_err(map_err)?;
    Ok(Json(PreferencePullResponse {
        entries: page
            .entries
            .into_iter()
            .map(PreferenceEntryDto::from)
            .collect(),
        latest_revision: page.latest_revision,
        has_more: page.has_more,
    }))
}

/// POST /v1/preferences
///
/// The body is read as raw bytes so every malformed shape, not only invalid
/// JSON, answers `400 bad_message`.
pub async fn post_preferences(
    State(state): State<AppState>,
    Authenticated(claims): Authenticated,
    body: Bytes,
) -> ApiResult<PreferencePushResponse> {
    let latest_allowed = chrono::Utc::now().timestamp_millis() + MAX_FUTURE_SKEW_MS;
    let writes = parse_push(&body, latest_allowed).map_err(map_err)?;

    // The repository refuses a deleted account inside its transaction, so a
    // write racing `DELETE /v1/account` cannot leave rows behind.
    let outcome = state
        .repos
        .preferences
        .apply(claims.account_id, &writes, MAX_ENTRIES_PER_ACCOUNT)
        .await
        .map_err(map_err)?;

    if !outcome.written_namespaces.is_empty() {
        broadcast_preferences_changed(
            &state,
            claims.account_id,
            claims.device_id,
            outcome.latest_revision,
            &outcome.written_namespaces,
        );
    }

    Ok(Json(PreferencePushResponse {
        results: outcome
            .results
            .into_iter()
            .map(PreferencePushResult::from)
            .collect(),
        latest_revision: outcome.latest_revision,
    }))
}

/// Tell the account's other live connections that understand preferences
/// that new entries exist. The writing device already has them.
fn broadcast_preferences_changed(
    state: &AppState,
    account_id: Uuid,
    writer: DeviceId,
    latest_revision: i64,
    namespaces: &[String],
) {
    let targets = state
        .realtime
        .online_devices_with_capability(account_id, CapabilitySet::PREFERENCES);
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
            payload: Payload::PreferencesChanged {
                latest_revision,
                namespaces: namespaces.to_vec(),
            },
        };
        let _ = state.realtime.send(target, envelope);
    }
}

fn parse_push(body: &[u8], latest_allowed: i64) -> Result<Vec<PreferenceWrite>, CoordinationError> {
    let body: Value = serde_json::from_slice(body).map_err(|_| bad("body must be JSON"))?;
    let operations = body
        .get("operations")
        .and_then(Value::as_array)
        .ok_or_else(|| bad("operations must be an array"))?;
    if operations.len() > MAX_OPERATIONS {
        return Err(bad("too many operations"));
    }
    operations
        .iter()
        .map(|operation| parse_operation(operation, latest_allowed))
        .collect()
}

fn parse_operation(
    operation: &Value,
    latest_allowed: i64,
) -> Result<PreferenceWrite, CoordinationError> {
    let operation = operation
        .as_object()
        .ok_or_else(|| bad("operation must be an object"))?;

    let operation_id = string_field(operation, "operationId")?;
    if !valid_operation_id(operation_id) {
        return Err(bad("invalid operationId"));
    }
    let namespace = string_field(operation, "namespace")?;
    if !valid_namespace(namespace) {
        return Err(bad("invalid namespace"));
    }
    let key = string_field(operation, "key")?;
    if key.is_empty() || key.len() > MAX_KEY_BYTES {
        return Err(bad("invalid key"));
    }
    let value = operation.get("value").cloned().unwrap_or(Value::Null);
    if value.to_string().len() > MAX_VALUE_BYTES {
        return Err(bad("value too large"));
    }
    let updated_at = operation
        .get("updatedAt")
        .and_then(safe_timestamp)
        .ok_or_else(|| bad("invalid updatedAt"))?;

    Ok(PreferenceWrite {
        operation_id: operation_id.to_owned(),
        namespace: namespace.to_owned(),
        key: key.to_owned(),
        value,
        // Clamp future clocks so one device cannot pin a key forever.
        updated_at: updated_at.min(latest_allowed),
    })
}

fn string_field<'a>(
    object: &'a Map<String, Value>,
    name: &str,
) -> Result<&'a str, CoordinationError> {
    object
        .get(name)
        .and_then(Value::as_str)
        .ok_or_else(|| bad(format!("{name} must be a string")))
}

/// 1..=128 characters of `[A-Za-z0-9_-]`.
fn valid_operation_id(id: &str) -> bool {
    !id.is_empty()
        && id.len() <= MAX_OPERATION_ID_LEN
        && id
            .bytes()
            .all(|b| b.is_ascii_alphanumeric() || b == b'_' || b == b'-')
}

/// 1..=64 characters matching `^[A-Za-z0-9][A-Za-z0-9._-]*$`.
fn valid_namespace(namespace: &str) -> bool {
    let bytes = namespace.as_bytes();
    !bytes.is_empty()
        && bytes.len() <= MAX_NAMESPACE_LEN
        && bytes[0].is_ascii_alphanumeric()
        && bytes[1..]
            .iter()
            .all(|b| b.is_ascii_alphanumeric() || matches!(b, b'.' | b'_' | b'-'))
}

/// A positive safe integer, as JavaScript's `Number.isSafeInteger` sees it
/// (so `1700000000000.0` counts).
fn safe_timestamp(value: &Value) -> Option<i64> {
    let Value::Number(number) = value else {
        return None;
    };
    if let Some(n) = number.as_u64() {
        return (1..=MAX_SAFE_INTEGER).contains(&n).then_some(n as i64);
    }
    let n = number.as_f64()?;
    (n.fract() == 0.0 && n >= 1.0 && n <= MAX_SAFE_INTEGER as f64).then_some(n as i64)
}

fn integer_param(
    params: &HashMap<String, String>,
    name: &str,
    default: i64,
) -> Result<i64, (StatusCode, Json<ApiError>)> {
    match params.get(name) {
        Some(raw) => raw
            .parse::<i64>()
            .map_err(|_| map_err(bad(format!("invalid {name}")))),
        None => Ok(default),
    }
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
pub struct PreferenceEntryDto {
    pub namespace: String,
    pub key: String,
    /// Any JSON value; `null` is a tombstone.
    pub value: Value,
    pub updated_at: i64,
    pub operation_id: String,
    pub revision: i64,
}

impl From<AccountPreference> for PreferenceEntryDto {
    fn from(entry: AccountPreference) -> Self {
        Self {
            namespace: entry.namespace,
            key: entry.key,
            value: entry.value,
            updated_at: entry.updated_at,
            operation_id: entry.operation_id,
            revision: entry.revision,
        }
    }
}

#[derive(Debug, Serialize)]
#[serde(rename_all = "camelCase")]
pub struct PreferencePullResponse {
    pub entries: Vec<PreferenceEntryDto>,
    pub latest_revision: i64,
    pub has_more: bool,
}

#[derive(Debug, Serialize)]
#[serde(rename_all = "camelCase")]
pub struct PreferencePushResult {
    pub operation_id: String,
    pub accepted: bool,
    /// `null`, `"stale"` or `"limit_exceeded"`.
    pub error: Option<&'static str>,
    pub entry: Option<PreferenceEntryDto>,
}

impl From<PreferenceWriteResult> for PreferencePushResult {
    fn from(result: PreferenceWriteResult) -> Self {
        Self {
            operation_id: result.operation_id,
            accepted: result.accepted,
            error: result.rejection.map(|rejection| rejection.as_str()),
            entry: result.entry.map(PreferenceEntryDto::from),
        }
    }
}

#[derive(Debug, Serialize)]
#[serde(rename_all = "camelCase")]
pub struct PreferencePushResponse {
    pub results: Vec<PreferencePushResult>,
    pub latest_revision: i64,
}
