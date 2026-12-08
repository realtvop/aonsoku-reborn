//! SQLite implementation of [`crate::storage::repository::PreferenceRepository`].
//!
//! One row per (account, namespace, key), last-writer-wins by
//! `(updated_at, operation_id)`. A NULL value is a tombstone. Rows are only
//! removed together with the account, so `MAX(revision)` is the account's
//! monotonic revision counter: every stored write takes `MAX + 1` inside an
//! immediate (write-locked) transaction.

use async_trait::async_trait;
use sqlx::{sqlite::SqliteRow, Row, SqlitePool};
use uuid::Uuid;

use crate::errors::CoordinationError;
use crate::storage::models::{
    AccountPreference, PreferenceApplyOutcome, PreferencePage, PreferenceRejection,
    PreferenceWrite, PreferenceWriteResult,
};
use crate::storage::repository::PreferenceRepository;

#[derive(Clone)]
pub struct SqlitePreferenceRepository {
    pool: SqlitePool,
}

impl SqlitePreferenceRepository {
    pub fn new(pool: SqlitePool) -> Self {
        Self { pool }
    }
}

fn db_err(e: sqlx::Error) -> CoordinationError {
    CoordinationError::internal(e.to_string())
}

fn parse_entry(row: SqliteRow) -> Result<AccountPreference, sqlx::Error> {
    let value = match row.try_get::<Option<String>, _>("value")? {
        Some(text) => serde_json::from_str(&text).map_err(|e| sqlx::Error::Decode(Box::new(e)))?,
        None => serde_json::Value::Null,
    };
    Ok(AccountPreference {
        namespace: row.try_get("namespace")?,
        key: row.try_get("key")?,
        value,
        updated_at: row.try_get("updated_at")?,
        operation_id: row.try_get("operation_id")?,
        revision: row.try_get("revision")?,
    })
}

/// Compact JSON text, or NULL for a tombstone.
fn value_text(value: &serde_json::Value) -> Option<String> {
    (!value.is_null()).then(|| value.to_string())
}

/// The servers' order: a later `updated_at` wins, then the greater
/// operation id (plain byte order; operation ids are ASCII).
fn wins_over(write: &PreferenceWrite, stored: &AccountPreference) -> bool {
    write.updated_at > stored.updated_at
        || (write.updated_at == stored.updated_at && write.operation_id > stored.operation_id)
}

#[async_trait]
impl PreferenceRepository for SqlitePreferenceRepository {
    async fn list_after(
        &self,
        account_id: Uuid,
        namespace: Option<&str>,
        after_revision: i64,
        limit: u32,
    ) -> Result<PreferencePage, CoordinationError> {
        let account = account_id.to_string();
        // One read snapshot: the latest revision must not run ahead of the
        // entries returned, or a client would skip a concurrent write.
        let mut tx = self.pool.begin().await.map_err(db_err)?;
        let (latest_revision,): (i64,) = sqlx::query_as(
            "SELECT COALESCE(MAX(revision), 0) FROM account_preferences WHERE account_id = ?",
        )
        .bind(&account)
        .fetch_one(&mut *tx)
        .await
        .map_err(db_err)?;
        let mut entries = sqlx::query(
            "SELECT namespace, key, value, updated_at, operation_id, revision \
             FROM account_preferences \
             WHERE account_id = ? AND revision > ? AND (? IS NULL OR namespace = ?) \
             ORDER BY revision ASC LIMIT ?",
        )
        .bind(&account)
        .bind(after_revision)
        .bind(namespace)
        .bind(namespace)
        .bind(i64::from(limit) + 1)
        .try_map(parse_entry)
        .fetch_all(&mut *tx)
        .await
        .map_err(db_err)?;
        tx.commit().await.map_err(db_err)?;

        let has_more = entries.len() > limit as usize;
        entries.truncate(limit as usize);
        Ok(PreferencePage {
            entries,
            latest_revision,
            has_more,
        })
    }

    async fn apply(
        &self,
        account_id: Uuid,
        writes: &[PreferenceWrite],
        max_entries: u32,
    ) -> Result<PreferenceApplyOutcome, CoordinationError> {
        let account = account_id.to_string();
        // Take the write lock up front so the revision read below cannot be
        // overtaken by another writer before this transaction commits.
        let mut tx = self
            .pool
            .begin_with("BEGIN IMMEDIATE")
            .await
            .map_err(db_err)?;
        // Checked under the write lock: once `DELETE /v1/account` has
        // soft-deleted the account, no write can add rows after its cleanup.
        let live: Option<(i64,)> =
            sqlx::query_as("SELECT 1 FROM accounts WHERE id = ? AND deleted_at IS NULL")
                .bind(&account)
                .fetch_optional(&mut *tx)
                .await
                .map_err(db_err)?;
        if live.is_none() {
            return Err(CoordinationError::not_found("account not found"));
        }
        let (mut revision,): (i64,) = sqlx::query_as(
            "SELECT COALESCE(MAX(revision), 0) FROM account_preferences WHERE account_id = ?",
        )
        .bind(&account)
        .fetch_one(&mut *tx)
        .await
        .map_err(db_err)?;
        let (mut stored_count,): (i64,) =
            sqlx::query_as("SELECT COUNT(*) FROM account_preferences WHERE account_id = ?")
                .bind(&account)
                .fetch_one(&mut *tx)
                .await
                .map_err(db_err)?;

        let mut results = Vec::with_capacity(writes.len());
        let mut written_namespaces: Vec<String> = Vec::new();
        for write in writes {
            let stored = sqlx::query(
                "SELECT namespace, key, value, updated_at, operation_id, revision \
                 FROM account_preferences \
                 WHERE account_id = ? AND namespace = ? AND key = ?",
            )
            .bind(&account)
            .bind(&write.namespace)
            .bind(&write.key)
            .try_map(parse_entry)
            .fetch_optional(&mut *tx)
            .await
            .map_err(db_err)?;

            let result = match stored {
                // A retried operation: report what it stored, write nothing.
                Some(stored) if stored.operation_id == write.operation_id => {
                    PreferenceWriteResult {
                        operation_id: write.operation_id.clone(),
                        accepted: true,
                        rejection: None,
                        entry: Some(stored),
                    }
                }
                Some(stored) if !wins_over(write, &stored) => PreferenceWriteResult {
                    operation_id: write.operation_id.clone(),
                    accepted: false,
                    rejection: Some(PreferenceRejection::Stale),
                    entry: Some(stored),
                },
                None if stored_count >= i64::from(max_entries) => PreferenceWriteResult {
                    operation_id: write.operation_id.clone(),
                    accepted: false,
                    rejection: Some(PreferenceRejection::LimitExceeded),
                    entry: None,
                },
                stored => {
                    revision += 1;
                    sqlx::query(
                        "INSERT INTO account_preferences \
                         (account_id, namespace, key, value, updated_at, operation_id, revision) \
                         VALUES (?, ?, ?, ?, ?, ?, ?) \
                         ON CONFLICT(account_id, namespace, key) DO UPDATE SET \
                         value = excluded.value, updated_at = excluded.updated_at, \
                         operation_id = excluded.operation_id, revision = excluded.revision",
                    )
                    .bind(&account)
                    .bind(&write.namespace)
                    .bind(&write.key)
                    .bind(value_text(&write.value))
                    .bind(write.updated_at)
                    .bind(&write.operation_id)
                    .bind(revision)
                    .execute(&mut *tx)
                    .await
                    .map_err(db_err)?;
                    if stored.is_none() {
                        stored_count += 1;
                    }
                    if !written_namespaces.contains(&write.namespace) {
                        written_namespaces.push(write.namespace.clone());
                    }
                    PreferenceWriteResult {
                        operation_id: write.operation_id.clone(),
                        accepted: true,
                        rejection: None,
                        entry: Some(AccountPreference {
                            namespace: write.namespace.clone(),
                            key: write.key.clone(),
                            value: write.value.clone(),
                            updated_at: write.updated_at,
                            operation_id: write.operation_id.clone(),
                            revision,
                        }),
                    }
                }
            };
            results.push(result);
        }
        tx.commit().await.map_err(db_err)?;

        Ok(PreferenceApplyOutcome {
            results,
            latest_revision: revision,
            written_namespaces,
        })
    }

    async fn delete_for_account(&self, account_id: Uuid) -> Result<u64, CoordinationError> {
        let res = sqlx::query("DELETE FROM account_preferences WHERE account_id = ?")
            .bind(account_id.to_string())
            .execute(&self.pool)
            .await
            .map_err(db_err)?;
        Ok(res.rows_affected())
    }
}
