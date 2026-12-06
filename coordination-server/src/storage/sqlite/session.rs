//! SQLite implementation of [`crate::storage::repository::SessionRepository`].

use async_trait::async_trait;
use chrono::{DateTime, Utc};
use sqlx::{sqlite::SqliteRow, Row, SqlitePool};
use uuid::Uuid;

use crate::errors::{CoordinationError, ErrorCode};
use crate::storage::models::{HandoffCommit, PlaybackSession, SessionStatus};
use crate::storage::repository::SessionRepository;

#[derive(Clone)]
pub struct SqliteSessionRepository {
    pool: SqlitePool,
}

impl SqliteSessionRepository {
    pub fn new(pool: SqlitePool) -> Self {
        Self { pool }
    }
}

fn parse_session(row: SqliteRow) -> Result<PlaybackSession, sqlx::Error> {
    let status_str: String = row.get("status");
    let status = SessionStatus::parse(&status_str).expect("valid status in db");
    Ok(PlaybackSession {
        id: Uuid::parse_str(row.get::<&str, _>("id")).expect("valid uuid"),
        device_id: Uuid::parse_str(row.get::<&str, _>("device_id")).expect("valid uuid"),
        account_id: Uuid::parse_str(row.get::<&str, _>("account_id")).expect("valid uuid"),
        generation: row.get("generation"),
        snapshot_revision: row.get("snapshot_revision"),
        status,
        last_snapshot: row.get("last_snapshot"),
        last_snapshot_at: row.get("last_snapshot_at"),
        offline_at: row.get("offline_at"),
        transferred_to_device: row
            .get::<Option<&str>, _>("transferred_to_device")
            .and_then(|s| Uuid::parse_str(s).ok()),
        transferred_to_session: row
            .get::<Option<&str>, _>("transferred_to_session")
            .and_then(|s| Uuid::parse_str(s).ok()),
        created_at: row.get("created_at"),
        updated_at: row.get("updated_at"),
    })
}

#[async_trait]
impl SessionRepository for SqliteSessionRepository {
    async fn upsert_snapshot(
        &self,
        session: &PlaybackSession,
        snapshot_json: &str,
    ) -> Result<PlaybackSession, CoordinationError> {
        let now = Utc::now();
        sqlx::query(
            "INSERT INTO playback_sessions (id, device_id, account_id, generation, snapshot_revision, status, last_snapshot, last_snapshot_at, offline_at, created_at, updated_at)
             VALUES (?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?)
             ON CONFLICT(id) DO UPDATE SET
               device_id = excluded.device_id,
               generation = excluded.generation,
               snapshot_revision = excluded.snapshot_revision,
               status = excluded.status,
               last_snapshot = excluded.last_snapshot,
               last_snapshot_at = excluded.last_snapshot_at,
               offline_at = excluded.offline_at,
               transferred_to_device = NULL,
               transferred_to_session = NULL,
               updated_at = excluded.updated_at
             WHERE playback_sessions.account_id = excluded.account_id
               AND (
                 (playback_sessions.status != 'transferred'
                   AND playback_sessions.device_id = excluded.device_id
                   AND playback_sessions.generation <= excluded.generation
                   AND (playback_sessions.generation != excluded.generation
                     OR playback_sessions.snapshot_revision <= excluded.snapshot_revision))
                 OR (playback_sessions.status = 'transferred'
                   AND playback_sessions.transferred_to_device = excluded.device_id
                   AND playback_sessions.generation = excluded.generation)
               )",
        )
        .bind(session.id.to_string())
        .bind(session.device_id.to_string())
        .bind(session.account_id.to_string())
        .bind(session.generation)
        .bind(session.snapshot_revision)
        .bind(session.status.as_str())
        .bind(snapshot_json)
        .bind(session.last_snapshot_at.unwrap_or(now))
        .bind(session.offline_at)
        .bind(session.created_at)
        .bind(now)
        .execute(&self.pool)
        .await
        .map_err(|e| CoordinationError::internal(e.to_string()))?;
        self.find_by_id(session.id)
            .await?
            .ok_or_else(|| CoordinationError::internal("session upsert failed"))
    }

    async fn find_by_id(&self, id: Uuid) -> Result<Option<PlaybackSession>, CoordinationError> {
        sqlx::query("SELECT * FROM playback_sessions WHERE id = ?")
            .bind(id.to_string())
            .try_map(parse_session)
            .fetch_optional(&self.pool)
            .await
            .map_err(|e| CoordinationError::internal(e.to_string()))
    }

    async fn find_active_for_device(
        &self,
        device_id: Uuid,
    ) -> Result<Option<PlaybackSession>, CoordinationError> {
        sqlx::query("SELECT * FROM playback_sessions WHERE device_id = ? AND status != 'transferred' ORDER BY updated_at DESC LIMIT 1")
            .bind(device_id.to_string())
            .try_map(parse_session)
            .fetch_optional(&self.pool)
            .await
            .map_err(|e| CoordinationError::internal(e.to_string()))
    }

    async fn list_for_account(
        &self,
        account_id: Uuid,
    ) -> Result<Vec<PlaybackSession>, CoordinationError> {
        sqlx::query("SELECT * FROM playback_sessions WHERE account_id = ? ORDER BY updated_at DESC")
            .bind(account_id.to_string())
            .try_map(parse_session)
            .fetch_all(&self.pool)
            .await
            .map_err(|e| CoordinationError::internal(e.to_string()))
    }

    async fn set_status(
        &self,
        id: Uuid,
        status: SessionStatus,
        at: DateTime<Utc>,
    ) -> Result<(), CoordinationError> {
        let offline_at = if status == SessionStatus::Offline {
            Some(at)
        } else {
            None
        };
        sqlx::query("UPDATE playback_sessions SET status = ?, offline_at = COALESCE(?, offline_at), updated_at = ? WHERE id = ?")
            .bind(status.as_str())
            .bind(offline_at)
            .bind(at)
            .bind(id.to_string())
            .execute(&self.pool)
            .await
            .map_err(|e| CoordinationError::internal(e.to_string()))?;
        Ok(())
    }

    async fn transfer(
        &self,
        id: Uuid,
        new_generation: i64,
        transferred_to_device: Uuid,
        transferred_to_session: Uuid,
    ) -> Result<(), CoordinationError> {
        let now = Utc::now();
        let res = sqlx::query(
            "UPDATE playback_sessions SET status = 'transferred', generation = ?, transferred_to_device = ?, transferred_to_session = ?, updated_at = ? WHERE id = ?",
        )
        .bind(new_generation)
        .bind(transferred_to_device.to_string())
        .bind(transferred_to_session.to_string())
        .bind(now)
        .bind(id.to_string())
        .execute(&self.pool)
        .await
        .map_err(|e| CoordinationError::internal(e.to_string()))?;
        if res.rows_affected() == 0 {
            return Err(CoordinationError::new(
                ErrorCode::NotFound,
                "session not found",
            ));
        }
        Ok(())
    }

    async fn bump_generation(&self, id: Uuid) -> Result<i64, CoordinationError> {
        let now = Utc::now();
        sqlx::query(
            "UPDATE playback_sessions SET generation = generation + 1, updated_at = ? WHERE id = ?",
        )
        .bind(now)
        .bind(id.to_string())
        .execute(&self.pool)
        .await
        .map_err(|e| CoordinationError::internal(e.to_string()))?;
        let row: (i64,) = sqlx::query_as("SELECT generation FROM playback_sessions WHERE id = ?")
            .bind(id.to_string())
            .fetch_one(&self.pool)
            .await
            .map_err(|e| CoordinationError::internal(e.to_string()))?;
        Ok(row.0)
    }

    async fn commit_handoff(
        &self,
        commit: &HandoffCommit,
    ) -> Result<PlaybackSession, CoordinationError> {
        let json = serde_json::to_string(commit)
            .map_err(|e| CoordinationError::internal(e.to_string()))?;
        let mut tx = self
            .pool
            .begin()
            .await
            .map_err(|e| CoordinationError::internal(e.to_string()))?;
        let now = Utc::now();
        let id = commit.snapshot.session_id.to_string();
        let row = sqlx::query(
            "UPDATE playback_sessions
             SET generation = ?, status = 'transferred', transferred_to_device = ?,
                 transferred_to_session = id, updated_at = ?
             WHERE id = ? AND account_id = ? AND device_id = ? AND generation = ?
               AND status != 'transferred'
             RETURNING *",
        )
        .bind(commit.generation)
        .bind(commit.target.to_string())
        .bind(now)
        .bind(&id)
        .bind(commit.account_id.to_string())
        .bind(commit.source.to_string())
        .bind(commit.generation - 1)
        .fetch_optional(&mut *tx)
        .await
        .map_err(|e| CoordinationError::internal(e.to_string()))?
        .ok_or_else(|| {
            CoordinationError::new(ErrorCode::SourceChanged, "source ownership changed")
        })?;
        let session = parse_session(row).map_err(|e| CoordinationError::internal(e.to_string()))?;
        sqlx::query(
            "INSERT INTO handoff_outcomes (account_id, transaction_id, outcome, committed_at)
             VALUES (?, ?, ?, ?)",
        )
        .bind(commit.account_id.to_string())
        .bind(commit.transaction_id.to_string())
        .bind(json)
        .bind(now)
        .execute(&mut *tx)
        .await
        .map_err(|e| CoordinationError::internal(e.to_string()))?;
        tx.commit()
            .await
            .map_err(|e| CoordinationError::internal(e.to_string()))?;
        Ok(session)
    }

    async fn handoff_outcome(
        &self,
        account_id: Uuid,
        transaction_id: Uuid,
    ) -> Result<Option<HandoffCommit>, CoordinationError> {
        let json: Option<String> = sqlx::query_scalar(
            "SELECT outcome FROM handoff_outcomes WHERE account_id = ? AND transaction_id = ?",
        )
        .bind(account_id.to_string())
        .bind(transaction_id.to_string())
        .fetch_optional(&self.pool)
        .await
        .map_err(|e| CoordinationError::internal(e.to_string()))?;
        json.map(|payload| {
            serde_json::from_str(&payload).map_err(|e| CoordinationError::internal(e.to_string()))
        })
        .transpose()
    }

    async fn delete_transferred_before(
        &self,
        cutoff: DateTime<Utc>,
    ) -> Result<u64, CoordinationError> {
        sqlx::query("DELETE FROM handoff_outcomes WHERE committed_at < ?")
            .bind(cutoff)
            .execute(&self.pool)
            .await
            .map_err(|e| CoordinationError::internal(e.to_string()))?;
        let res = sqlx::query(
            "DELETE FROM playback_sessions WHERE status = 'transferred' AND updated_at < ?",
        )
        .bind(cutoff)
        .execute(&self.pool)
        .await
        .map_err(|e| CoordinationError::internal(e.to_string()))?;
        Ok(res.rows_affected())
    }

    async fn withdraw_snapshots(&self, device_id: Uuid) -> Result<(), CoordinationError> {
        sqlx::query(
            "DELETE FROM playback_sessions WHERE device_id = ? AND status != 'transferred'",
        )
        .bind(device_id.to_string())
        .execute(&self.pool)
        .await
        .map_err(|e| CoordinationError::internal(e.to_string()))?;
        Ok(())
    }

    async fn delete_offline_for_device(
        &self,
        device_id: Uuid,
        keep_session_id: Option<Uuid>,
    ) -> Result<u64, CoordinationError> {
        let res = match keep_session_id {
            Some(keep) => sqlx::query(
                "DELETE FROM playback_sessions
                     WHERE device_id = ? AND status = 'offline' AND id <> ?",
            )
            .bind(device_id.to_string())
            .bind(keep.to_string()),
            None => sqlx::query(
                "DELETE FROM playback_sessions
                     WHERE device_id = ? AND status = 'offline'",
            )
            .bind(device_id.to_string()),
        }
        .execute(&self.pool)
        .await
        .map_err(|e| CoordinationError::internal(e.to_string()))?;
        Ok(res.rows_affected())
    }
}

#[cfg(test)]
mod tests {
    use super::*;
    use crate::storage::models::SessionStatus;
    use crate::storage::open_pool;
    use crate::storage::repository::{AccountRepository, DeviceRepository, SessionRepository};
    use crate::storage::sqlite::{SqliteAccountRepository, SqliteDeviceRepository};

    async fn setup() -> (tempfile::TempDir, SqlitePool, Uuid, Uuid) {
        let dir = tempfile::tempdir().unwrap();
        let url = format!("sqlite://{}/test.db", dir.path().display());
        let pool = open_pool(&url).await.unwrap();
        sqlx::migrate!("./migrations").run(&pool).await.unwrap();
        let acc = SqliteAccountRepository::new(pool.clone())
            .upsert_by_lookup_key("k", 100)
            .await
            .unwrap();
        let dev = SqliteDeviceRepository::new(pool.clone())
            .create(acc.id, "P", "web", None, 0, "h", Uuid::new_v4())
            .await
            .unwrap();
        (dir, pool, acc.id, dev.id)
    }

    fn new_session(device: Uuid, account: Uuid) -> PlaybackSession {
        PlaybackSession {
            id: Uuid::new_v4(),
            device_id: device,
            account_id: account,
            generation: 1,
            snapshot_revision: 0,
            status: SessionStatus::Online,
            last_snapshot: None,
            last_snapshot_at: None,
            offline_at: None,
            transferred_to_device: None,
            transferred_to_session: None,
            created_at: Utc::now(),
            updated_at: Utc::now(),
        }
    }

    #[tokio::test]
    async fn upsert_creates_and_updates_snapshot() {
        let (_dir, pool, acc, dev) = setup().await;
        let repo = SqliteSessionRepository::new(pool);
        let mut s = new_session(dev, acc);
        s = repo.upsert_snapshot(&s, "{}").await.unwrap();
        assert_eq!(s.snapshot_revision, 0);
        let mut s2 = s.clone();
        s2.snapshot_revision = 5;
        let s2_back = repo.upsert_snapshot(&s2, "{\"v\":5}").await.unwrap();
        assert_eq!(s2_back.snapshot_revision, 5);
    }

    #[tokio::test]
    async fn transfer_marks_transferred() {
        let (_dir, pool, acc, dev) = setup().await;
        let repo = SqliteSessionRepository::new(pool.clone());
        let s = new_session(dev, acc);
        repo.upsert_snapshot(&s, "{}").await.unwrap();
        // Create a second real device and a real target session to transfer to.
        let new_dev = SqliteDeviceRepository::new(pool.clone())
            .create(acc, "P2", "web", None, 0, "h2", Uuid::new_v4())
            .await
            .unwrap();
        let target = new_session(new_dev.id, acc);
        repo.upsert_snapshot(&target, "{}").await.unwrap();
        repo.transfer(s.id, 2, new_dev.id, target.id).await.unwrap();
        let back = repo.find_by_id(s.id).await.unwrap().unwrap();
        assert_eq!(back.status, SessionStatus::Transferred);
    }

    #[tokio::test]
    async fn delete_transferred_before_removes_old_transferred_only() {
        let (_dir, pool, acc, dev) = setup().await;
        let repo = SqliteSessionRepository::new(pool.clone());
        let new_dev = SqliteDeviceRepository::new(pool.clone())
            .create(acc, "P2", "web", None, 0, "h2", Uuid::new_v4())
            .await
            .unwrap();

        // Old transferred session (updated_at in the past).
        let old_s = new_session(dev, acc);
        repo.upsert_snapshot(&old_s, "{}").await.unwrap();
        let old_target = new_session(new_dev.id, acc);
        repo.upsert_snapshot(&old_target, "{}").await.unwrap();
        repo.transfer(old_s.id, 2, new_dev.id, old_target.id)
            .await
            .unwrap();
        // Manually backdate updated_at to 10 days ago.
        let ten_days_ago = Utc::now() - chrono::Duration::days(10);
        sqlx::query("UPDATE playback_sessions SET updated_at = ? WHERE id = ?")
            .bind(ten_days_ago)
            .bind(old_s.id.to_string())
            .execute(&pool)
            .await
            .unwrap();

        // Recent transferred session.
        let recent_s = new_session(dev, acc);
        repo.upsert_snapshot(&recent_s, "{}").await.unwrap();
        let recent_target = new_session(new_dev.id, acc);
        repo.upsert_snapshot(&recent_target, "{}").await.unwrap();
        repo.transfer(recent_s.id, 2, new_dev.id, recent_target.id)
            .await
            .unwrap();

        // Online session that should never be touched.
        let online_s = new_session(dev, acc);
        repo.upsert_snapshot(&online_s, "{}").await.unwrap();

        let cutoff = Utc::now() - chrono::Duration::days(7);
        let removed = repo.delete_transferred_before(cutoff).await.unwrap();
        assert_eq!(removed, 1);
        assert!(repo.find_by_id(old_s.id).await.unwrap().is_none());
        assert!(repo.find_by_id(recent_s.id).await.unwrap().is_some());
        assert!(repo.find_by_id(online_s.id).await.unwrap().is_some());
    }

    #[tokio::test]
    async fn delete_offline_for_device_keeps_current_and_online() {
        let (_dir, pool, acc, dev) = setup().await;
        let repo = SqliteSessionRepository::new(pool.clone());
        let new_dev = SqliteDeviceRepository::new(pool.clone())
            .create(acc, "P2", "web", None, 0, "h2", Uuid::new_v4())
            .await
            .unwrap();

        // Two stale Offline sessions from dev (left by prior disconnects).
        let off1 = new_session(dev, acc);
        repo.upsert_snapshot(&off1, "{}").await.unwrap();
        repo.set_status(off1.id, SessionStatus::Offline, Utc::now())
            .await
            .unwrap();
        let off2 = new_session(dev, acc);
        repo.upsert_snapshot(&off2, "{}").await.unwrap();
        repo.set_status(off2.id, SessionStatus::Offline, Utc::now())
            .await
            .unwrap();

        // The fresh Online session from dev — the new activity to keep.
        let online = new_session(dev, acc);
        repo.upsert_snapshot(&online, "{}").await.unwrap();

        // A transferred session from dev must be left untouched (GC owns it).
        let target = new_session(new_dev.id, acc);
        repo.upsert_snapshot(&target, "{}").await.unwrap();
        let xfer = new_session(dev, acc);
        repo.upsert_snapshot(&xfer, "{}").await.unwrap();
        repo.transfer(xfer.id, 2, new_dev.id, target.id)
            .await
            .unwrap();

        // Publish a fresh snapshot for `online`; cleanup keeps online.id.
        let removed = repo
            .delete_offline_for_device(dev, Some(online.id))
            .await
            .unwrap();
        assert_eq!(removed, 2);
        assert!(repo.find_by_id(off1.id).await.unwrap().is_none());
        assert!(repo.find_by_id(off2.id).await.unwrap().is_none());
        // Online and Transferred rows survive.
        assert!(repo.find_by_id(online.id).await.unwrap().is_some());
        assert!(repo.find_by_id(xfer.id).await.unwrap().is_some());
    }

    #[tokio::test]
    async fn delete_offline_for_device_without_keep_removes_all_offline() {
        let (_dir, pool, acc, dev) = setup().await;
        let repo = SqliteSessionRepository::new(pool);

        let off1 = new_session(dev, acc);
        repo.upsert_snapshot(&off1, "{}").await.unwrap();
        repo.set_status(off1.id, SessionStatus::Offline, Utc::now())
            .await
            .unwrap();
        let off2 = new_session(dev, acc);
        repo.upsert_snapshot(&off2, "{}").await.unwrap();
        repo.set_status(off2.id, SessionStatus::Offline, Utc::now())
            .await
            .unwrap();

        let removed = repo.delete_offline_for_device(dev, None).await.unwrap();
        assert_eq!(removed, 2);
        assert!(repo.find_by_id(off1.id).await.unwrap().is_none());
        assert!(repo.find_by_id(off2.id).await.unwrap().is_none());
    }
}
