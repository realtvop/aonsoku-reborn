//! SQLite implementation of [`crate::storage::repository::HistoryRepository`].

use async_trait::async_trait;
use sqlx::{Row, Sqlite, SqlitePool, Transaction};
use uuid::Uuid;

use crate::errors::CoordinationError;
use crate::storage::models::{
    HistoryAddResult, HistoryAddStatus, HistoryEntry, HistoryPage, HistoryPolicy, HistoryPush,
    HistoryPushOutcome,
};
use crate::storage::repository::HistoryRepository;

#[derive(Clone)]
pub struct SqliteHistoryRepository {
    pool: SqlitePool,
}

impl SqliteHistoryRepository {
    pub fn new(pool: SqlitePool) -> Self {
        Self { pool }
    }
}

fn db_err(e: sqlx::Error) -> CoordinationError {
    CoordinationError::internal(e.to_string())
}

/// What the account row says about its history.
struct AccountHistory {
    revision: i64,
    limit: u32,
    cleared_at: i64,
}

/// Fails with `not_found` once `DELETE /v1/account` soft-deleted the account.
async fn account_history(
    tx: &mut Transaction<'_, Sqlite>,
    account: &str,
) -> Result<AccountHistory, CoordinationError> {
    let row = sqlx::query(
        "SELECT history_revision, history_limit, history_cleared_at \
         FROM accounts WHERE id = ? AND deleted_at IS NULL",
    )
    .bind(account)
    .fetch_optional(&mut **tx)
    .await
    .map_err(db_err)?
    .ok_or_else(|| CoordinationError::not_found("account not found"))?;
    Ok(AccountHistory {
        revision: row.get("history_revision"),
        limit: row.get::<i64, _>("history_limit") as u32,
        cleared_at: row.get("history_cleared_at"),
    })
}

#[async_trait]
impl HistoryRepository for SqliteHistoryRepository {
    async fn list_after(
        &self,
        account_id: Uuid,
        after_revision: i64,
    ) -> Result<HistoryPage, CoordinationError> {
        let account = account_id.to_string();
        // One read snapshot, so the entries, IDs and revision agree.
        let mut tx = self.pool.begin().await.map_err(db_err)?;
        let state = account_history(&mut tx, &account).await?;
        let rows = sqlx::query(
            "SELECT event_id, played_at, revision, \
             CASE WHEN revision > ? THEN song END AS song \
             FROM play_history WHERE account_id = ? ORDER BY played_at DESC",
        )
        .bind(after_revision)
        .bind(&account)
        .fetch_all(&mut *tx)
        .await
        .map_err(db_err)?;
        tx.commit().await.map_err(db_err)?;

        let mut entries = Vec::new();
        let mut event_ids = Vec::with_capacity(rows.len());
        for row in rows {
            let event_id: String = row.get("event_id");
            if let Some(song) = row.get::<Option<String>, _>("song") {
                entries.push(HistoryEntry {
                    event_id: event_id.clone(),
                    played_at: row.get("played_at"),
                    song: serde_json::from_str(&song)
                        .map_err(|e| CoordinationError::internal(e.to_string()))?,
                });
            }
            event_ids.push(event_id);
        }
        Ok(HistoryPage {
            entries,
            event_ids,
            limit: state.limit,
            latest_revision: state.revision,
        })
    }

    async fn apply(
        &self,
        account_id: Uuid,
        push: &HistoryPush,
        policy: &HistoryPolicy,
    ) -> Result<HistoryPushOutcome, CoordinationError> {
        let account = account_id.to_string();
        let now = policy.now;
        // Take the write lock up front so the revision read below cannot be
        // overtaken by another writer before this transaction commits.
        let mut tx = self
            .pool
            .begin_with("BEGIN IMMEDIATE")
            .await
            .map_err(db_err)?;
        let stored = account_history(&mut tx, &account).await?;
        // Everything written here takes the same revision.
        let revision = stored.revision + 1;
        let mut changed = false;

        let mut limit = push.limit.unwrap_or(stored.limit);
        limit = limit.max(push.limit_at_least.unwrap_or(0));
        limit = limit.clamp(policy.min_limit, policy.max_limit);
        changed |= limit != stored.limit;

        let mut cleared_at = stored.cleared_at;
        if let Some(until) = push.cleared_at.map(|until| until.min(now)) {
            if until > cleared_at {
                cleared_at = until;
                changed = true;
                sqlx::query("DELETE FROM play_history WHERE account_id = ? AND played_at <= ?")
                    .bind(&account)
                    .bind(until)
                    .execute(&mut *tx)
                    .await
                    .map_err(db_err)?;
            }
        }

        for event_id in &push.removed {
            sqlx::query(
                "INSERT INTO play_history_removed (account_id, event_id, removed_at) \
                 VALUES (?, ?, ?) ON CONFLICT DO NOTHING",
            )
            .bind(&account)
            .bind(event_id)
            .bind(now)
            .execute(&mut *tx)
            .await
            .map_err(db_err)?;
            let deleted =
                sqlx::query("DELETE FROM play_history WHERE account_id = ? AND event_id = ?")
                    .bind(&account)
                    .bind(event_id)
                    .execute(&mut *tx)
                    .await
                    .map_err(db_err)?;
            changed |= deleted.rows_affected() > 0;
        }

        let mut results = Vec::with_capacity(push.added.len());
        for add in &push.added {
            // A clock that is ahead must not keep its listens on top.
            let mut played_at = add.played_at.min(now);
            let Some(song) = &add.song else {
                results.push(HistoryAddResult {
                    event_id: add.event_id.clone(),
                    status: HistoryAddStatus::Refused,
                    played_at,
                });
                continue;
            };
            let existing = sqlx::query(
                "SELECT played_at, song FROM play_history WHERE account_id = ? AND event_id = ?",
            )
            .bind(&account)
            .bind(&add.event_id)
            .fetch_optional(&mut *tx)
            .await
            .map_err(db_err)?;
            let status = if let Some(row) = existing {
                played_at = row.get("played_at");
                if add.replaces && row.get::<String, _>("song") != *song {
                    changed = true;
                    sqlx::query(
                        "UPDATE play_history SET song = ?, revision = ? \
                         WHERE account_id = ? AND event_id = ?",
                    )
                    .bind(song)
                    .bind(revision)
                    .bind(&account)
                    .bind(&add.event_id)
                    .execute(&mut *tx)
                    .await
                    .map_err(db_err)?;
                }
                HistoryAddStatus::Stored
            } else {
                let removed: Option<(i64,)> = sqlx::query_as(
                    "SELECT 1 FROM play_history_removed WHERE account_id = ? AND event_id = ?",
                )
                .bind(&account)
                .bind(&add.event_id)
                .fetch_optional(&mut *tx)
                .await
                .map_err(db_err)?;
                if removed.is_some() || played_at <= cleared_at {
                    HistoryAddStatus::Removed
                } else {
                    changed = true;
                    sqlx::query(
                        "INSERT INTO play_history \
                         (account_id, event_id, played_at, song, revision) \
                         VALUES (?, ?, ?, ?, ?)",
                    )
                    .bind(&account)
                    .bind(&add.event_id)
                    .bind(played_at)
                    .bind(song)
                    .bind(revision)
                    .execute(&mut *tx)
                    .await
                    .map_err(db_err)?;
                    HistoryAddStatus::Stored
                }
            };
            results.push(HistoryAddResult {
                event_id: add.event_id.clone(),
                status,
                played_at,
            });
        }

        if changed {
            sqlx::query(
                "DELETE FROM play_history WHERE account_id = ? AND event_id IN ( \
                 SELECT event_id FROM play_history WHERE account_id = ? \
                 ORDER BY played_at DESC, event_id DESC LIMIT -1 OFFSET ?)",
            )
            .bind(&account)
            .bind(&account)
            .bind(i64::from(limit))
            .execute(&mut *tx)
            .await
            .map_err(db_err)?;
            sqlx::query(
                "UPDATE accounts SET history_revision = ?, history_limit = ?, \
                 history_cleared_at = ? WHERE id = ?",
            )
            .bind(revision)
            .bind(i64::from(limit))
            .bind(cleared_at)
            .bind(&account)
            .execute(&mut *tx)
            .await
            .map_err(db_err)?;
        }
        sqlx::query("DELETE FROM play_history_removed WHERE account_id = ? AND removed_at < ?")
            .bind(&account)
            .bind(now - policy.removed_retention_ms)
            .execute(&mut *tx)
            .await
            .map_err(db_err)?;
        tx.commit().await.map_err(db_err)?;

        Ok(HistoryPushOutcome {
            added: results,
            limit,
            latest_revision: if changed { revision } else { stored.revision },
            changed,
        })
    }

    async fn delete_for_account(&self, account_id: Uuid) -> Result<(), CoordinationError> {
        let account = account_id.to_string();
        let mut tx = self.pool.begin().await.map_err(db_err)?;
        for table in ["play_history", "play_history_removed"] {
            sqlx::query(&format!("DELETE FROM {table} WHERE account_id = ?"))
                .bind(&account)
                .execute(&mut *tx)
                .await
                .map_err(db_err)?;
        }
        tx.commit().await.map_err(db_err)
    }
}
