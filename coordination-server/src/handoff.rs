//! Handoff state machine (design §11).
//!
//! The handoff is a server-authoritative two-phase transaction:
//!
//! 1. B requests A's candidate snapshot (handled in realtime::conn).
//! 2. B preloads, then sends `target_ready`.
//! 3. Server validates A hasn't changed, creates a transaction, sends
//!    `prepare_relinquish` to A.
//! 4. A pauses and confirms with a final snapshot (`relinquish_ack`).
//! 5. Server compare-and-swaps A's generation in a single SQLite transaction,
//!    marks A's session transferred, and grants the logical session to B.
//! 6. Server sends the committed outcome to both participants.
//!
//! Concurrent handoff attempts on the same A session return
//! `handoff_conflict`. The CAS ensures only one transaction commits.

use std::collections::HashMap;
use std::sync::Arc;

use chrono::Utc;
use parking_lot::RwLock;
use uuid::Uuid;

use crate::errors::{CoordinationError, ErrorCode};
use crate::protocol::{
    HandoffPhase, HandoffState, PlaybackSnapshot, SessionGeneration, SnapshotRevision,
};
use crate::realtime::registry::ConnectionRegistry;
use crate::storage::models::{HandoffCommit, SessionStatus};
use crate::storage::repository::SessionRepository;

/// In-flight handoff transactions keyed by transaction id.
#[derive(Default)]
pub struct HandoffCoordinator {
    transactions: RwLock<HashMap<Uuid, HandoffState>>,
    // Realtime handlers serialize snapshot ownership checks with handoff transitions.
    pub(crate) serial: tokio::sync::Mutex<()>,
}

impl HandoffCoordinator {
    pub fn new() -> Self {
        Self::default()
    }

    /// Start a handoff transaction after B sends `target_ready` (design §11.1 step 3-4).
    ///
    /// Checks that A's session generation still matches what B observed,
    /// then creates a pending transaction and sends `prepare_relinquish` to A.
    #[allow(clippy::too_many_arguments)]
    pub async fn start_transaction(
        &self,
        session_repo: &impl SessionRepository,
        registry: &Arc<ConnectionRegistry>,
        transaction_id: Uuid,
        source_device_id: Uuid,
        source_session_id: Uuid,
        expected_generation: SessionGeneration,
        expected_snapshot_revision: SnapshotRevision,
        target_device_id: Uuid,
        prepare_deadline_seconds: i64,
        sender_account_id: Uuid,
    ) -> Result<HandoffState, CoordinationError> {
        // Check that no other active transaction targets the same source session.
        {
            let mut txns = self.transactions.write();
            txns.retain(|_, txn| txn.deadline > Utc::now().timestamp());
            for txn in txns.values() {
                if txn.source_session_id == source_session_id
                    && matches!(
                        txn.phase,
                        HandoffPhase::Prepare
                            | HandoffPhase::PrepareRelinquish
                            | HandoffPhase::Relinquish
                    )
                {
                    return Err(CoordinationError::new(
                        ErrorCode::HandoffConflict,
                        "another handoff transaction is in progress for this session",
                    ));
                }
            }
        }

        // Verify the source session still matches.
        let session = session_repo
            .find_by_id(source_session_id)
            .await?
            .ok_or_else(|| {
                CoordinationError::new(ErrorCode::NotFound, "source session not found")
            })?;
        // Defense in depth: the source session must belong to the sender's
        // account. The realtime handler already checks this, but a direct
        // caller of start_transaction must not be able to handoff across
        // accounts (design §10).
        if session.account_id != sender_account_id {
            return Err(CoordinationError::new(
                ErrorCode::Forbidden,
                "source session does not belong to this account",
            ));
        }
        if session.generation != expected_generation {
            return Err(CoordinationError::new(
                ErrorCode::StaleEpoch,
                "source session generation has changed",
            ));
        }
        if session.status != SessionStatus::Online || session.transferred_to_device.is_some() {
            return Err(CoordinationError::new(
                ErrorCode::HandoffConflict,
                "source session is no longer available for handoff",
            ));
        }

        let deadline = Utc::now().timestamp() + prepare_deadline_seconds;
        let state = HandoffState {
            transaction_id,
            source_device_id,
            source_session_id,
            source_generation: expected_generation,
            source_snapshot_revision: expected_snapshot_revision,
            target_device_id,
            phase: HandoffPhase::PrepareRelinquish,
            deadline,
            error_code: None,
        };
        self.transactions
            .write()
            .insert(transaction_id, state.clone());

        // Send prepare_relinquish to A.
        let prepare = crate::protocol::Envelope {
            version: crate::protocol::PROTOCOL_VERSION,
            message_id: Uuid::new_v4(),
            connection_id: None,
            source_device_id: None,
            target_device_id: Some(source_device_id),
            session_id: Some(source_session_id),
            expected_generation: Some(expected_generation),
            seq: None,
            server_time: Some(Utc::now().timestamp()),
            payload: crate::protocol::Payload::PrepareRelinquish {
                transaction_id,
                expected_snapshot_revision,
                deadline,
            },
        };
        let _ = registry.send(source_device_id, prepare);

        Self::send_pending(registry, target_device_id, &state);
        Ok(state)
    }

    /// Handle A's relinquish acknowledgement with a final snapshot (design §11.1 step 5-6).
    ///
    /// Compare-and-swap: verify the session's generation hasn't changed,
    /// then in a single SQLite transaction mark the source session transferred
    /// and bump the generation.
    pub async fn commit_relinquish(
        &self,
        session_repo: &impl SessionRepository,
        registry: &Arc<ConnectionRegistry>,
        transaction_id: Uuid,
        final_snapshot: PlaybackSnapshot,
    ) -> Result<SessionGeneration, CoordinationError> {
        let txn = {
            self.transactions
                .read()
                .get(&transaction_id)
                .cloned()
                .ok_or_else(|| {
                    CoordinationError::new(ErrorCode::NotFound, "transaction not found")
                })?
        };

        if txn.deadline <= Utc::now().timestamp() {
            return Err(CoordinationError::new(
                ErrorCode::SourcePauseTimeout,
                "relinquish deadline passed",
            ));
        }

        if txn.phase != HandoffPhase::PrepareRelinquish {
            return Err(CoordinationError::new(
                ErrorCode::HandoffConflict,
                "transaction is not in prepare_relinquish phase",
            ));
        }

        // CAS: re-read the source session and verify generation hasn't changed.
        let session = session_repo
            .find_by_id(txn.source_session_id)
            .await?
            .ok_or_else(|| {
                CoordinationError::new(ErrorCode::NotFound, "source session not found")
            })?;
        if session.generation != txn.source_generation {
            return Err(CoordinationError::new(
                ErrorCode::SourceChanged,
                "source session generation changed during relinquish",
            ));
        }
        if session.status == SessionStatus::Transferred || session.transferred_to_device.is_some() {
            return Err(CoordinationError::new(
                ErrorCode::HandoffConflict,
                "source session was already transferred",
            ));
        }

        let previous = session
            .last_snapshot
            .as_deref()
            .and_then(|json| serde_json::from_str::<PlaybackSnapshot>(json).ok());
        if final_snapshot.session_id != txn.source_session_id
            || final_snapshot.is_playing
            || previous.is_some_and(|snapshot| {
                snapshot.logical_playback_session_id != final_snapshot.logical_playback_session_id
            })
        {
            return Err(CoordinationError::new(
                ErrorCode::SourceChanged,
                "final snapshot does not match the paused source",
            ));
        }
        let commit = HandoffCommit {
            transaction_id,
            account_id: session.account_id,
            source: txn.source_device_id,
            target: txn.target_device_id,
            generation: txn.source_generation + 1,
            snapshot: final_snapshot,
        };
        session_repo.commit_handoff(&commit).await?;
        self.transactions.write().remove(&transaction_id);
        Self::send_outcome(registry, commit.target, &commit);
        Self::send_outcome(registry, commit.source, &commit);

        Ok(commit.generation)
    }

    pub fn send_outcome(registry: &ConnectionRegistry, device: Uuid, commit: &HandoffCommit) {
        let payload = if device == commit.target {
            crate::protocol::Payload::HandoffCommitted {
                transaction_id: commit.transaction_id,
                new_generation: commit.generation,
                snapshot: commit.snapshot.clone(),
            }
        } else if device == commit.source {
            crate::protocol::Payload::HandoffRelinquished {
                transaction_id: commit.transaction_id,
                new_generation: commit.generation,
                transferred_to_device: commit.target,
            }
        } else {
            return;
        };
        let envelope = crate::protocol::Envelope {
            version: crate::protocol::PROTOCOL_VERSION,
            message_id: Uuid::new_v4(),
            connection_id: None,
            source_device_id: Some(commit.source),
            target_device_id: Some(device),
            session_id: Some(commit.snapshot.session_id),
            expected_generation: Some(commit.generation),
            seq: None,
            server_time: Some(Utc::now().timestamp()),
            payload,
        };
        let _ = registry.send(device, envelope.clone());
        if device == commit.source {
            let _ = registry.send(
                device,
                crate::protocol::Envelope {
                    message_id: Uuid::new_v4(),
                    payload: crate::protocol::Payload::SessionSuperseded {
                        superseded_generation: commit.generation,
                        transferred_to_device: Some(commit.target),
                    },
                    ..envelope
                },
            );
        }
    }

    pub fn send_pending(registry: &ConnectionRegistry, device: Uuid, txn: &HandoffState) {
        let _ = registry.send(
            device,
            crate::protocol::Envelope {
                version: crate::protocol::PROTOCOL_VERSION,
                message_id: Uuid::new_v4(),
                connection_id: None,
                source_device_id: Some(txn.source_device_id),
                target_device_id: Some(device),
                session_id: Some(txn.source_session_id),
                expected_generation: Some(txn.source_generation),
                seq: None,
                server_time: Some(Utc::now().timestamp()),
                payload: crate::protocol::Payload::HandoffRelinquishPending {
                    transaction_id: txn.transaction_id,
                    deadline: txn.deadline,
                },
            },
        );
    }

    pub fn send_failure_to_target(
        registry: &Arc<ConnectionRegistry>,
        target_device_id: Uuid,
        transaction_id: Uuid,
        code: ErrorCode,
        source_device_id: Option<Uuid>,
        session_id: Option<Uuid>,
    ) {
        let failed = crate::protocol::Envelope {
            version: crate::protocol::PROTOCOL_VERSION,
            message_id: Uuid::new_v4(),
            connection_id: None,
            source_device_id,
            target_device_id: Some(target_device_id),
            session_id,
            expected_generation: None,
            seq: None,
            server_time: Some(Utc::now().timestamp()),
            payload: crate::protocol::Payload::HandoffFailed {
                transaction_id,
                code,
            },
        };
        let _ = registry.send(target_device_id, failed);
    }

    pub fn fail_transaction(
        &self,
        registry: &Arc<ConnectionRegistry>,
        transaction_id: Uuid,
        code: ErrorCode,
    ) {
        let txn = {
            let mut txns = self.transactions.write();
            if let Some(t) = txns.get_mut(&transaction_id) {
                t.phase = HandoffPhase::Failed;
                t.error_code = Some(code);
            }
            txns.remove(&transaction_id)
        };
        if let Some(txn) = txn {
            Self::send_failure_to_target(
                registry,
                txn.target_device_id,
                transaction_id,
                code,
                Some(txn.source_device_id),
                Some(txn.source_session_id),
            );
            Self::send_failure_to_target(
                registry,
                txn.source_device_id,
                transaction_id,
                code,
                Some(txn.source_device_id),
                Some(txn.source_session_id),
            );
        }
    }

    /// Handle offline handoff (design §11.3). B takes over A's frozen
    /// snapshot when A is offline and the snapshot is within the 8-hour window.
    #[allow(clippy::too_many_arguments)]
    pub async fn offline_handoff(
        &self,
        session_repo: &impl SessionRepository,
        registry: &Arc<ConnectionRegistry>,
        transaction_id: Uuid,
        source_device_id: Uuid,
        source_session_id: Uuid,
        target_device_id: Uuid,
        offline_snapshot_ttl: chrono::Duration,
        sender_account_id: Uuid,
    ) -> Result<HandoffCommit, CoordinationError> {
        // A must be offline.
        if registry.is_online(source_device_id) {
            return Err(CoordinationError::new(
                ErrorCode::BadMessage,
                "source device is online; use online handoff instead",
            ));
        }
        let session = session_repo
            .find_by_id(source_session_id)
            .await?
            .ok_or_else(|| {
                CoordinationError::new(ErrorCode::NotFound, "source session not found")
            })?;
        // Defense in depth: the source session must belong to the sender's
        // account (design §10). The realtime handler already checks this.
        if session.account_id != sender_account_id {
            return Err(CoordinationError::new(
                ErrorCode::Forbidden,
                "source session does not belong to this account",
            ));
        }
        if session.status != crate::storage::models::SessionStatus::Offline {
            return Err(CoordinationError::new(
                ErrorCode::BadMessage,
                "source session is not offline",
            ));
        }
        // Check the 8-hour retention window.
        if let Some(offline_at) = session.offline_at {
            if Utc::now() - offline_at > offline_snapshot_ttl {
                return Err(CoordinationError::new(
                    ErrorCode::SnapshotExpired,
                    "offline snapshot has expired (8h window passed)",
                ));
            }
        }
        if session.transferred_to_device.is_some() {
            return Err(CoordinationError::new(
                ErrorCode::SnapshotExpired,
                "session has already been transferred",
            ));
        }

        let snapshot = session
            .last_snapshot
            .as_deref()
            .and_then(|json| serde_json::from_str::<PlaybackSnapshot>(json).ok())
            .ok_or_else(|| {
                CoordinationError::new(ErrorCode::NotFound, "source snapshot missing")
            })?;
        let commit = HandoffCommit {
            transaction_id,
            account_id: sender_account_id,
            source: source_device_id,
            target: target_device_id,
            generation: session.generation + 1,
            snapshot,
        };
        session_repo.commit_handoff(&commit).await?;
        Ok(commit)
    }

    /// Mark a transaction as failed and remove it without notifying peers.
    pub fn mark_failed(&self, transaction_id: Uuid, code: ErrorCode) {
        {
            let mut txns = self.transactions.write();
            if let Some(t) = txns.get_mut(&transaction_id) {
                t.phase = HandoffPhase::Failed;
                t.error_code = Some(code);
            }
        }
        self.transactions.write().remove(&transaction_id);
    }

    /// Get the current state of a transaction.
    pub fn get_state(&self, transaction_id: Uuid) -> Option<HandoffState> {
        self.transactions.read().get(&transaction_id).cloned()
    }

    /// Cancel a transaction (e.g. B cancels or A's user overrides).
    pub fn cancel(&self, transaction_id: Uuid) {
        self.transactions.write().remove(&transaction_id);
    }

    /// Number of in-flight transactions (for observability).
    pub fn active_count(&self) -> usize {
        self.transactions.read().len()
    }
}

#[cfg(test)]
mod tests {
    use super::*;
    use crate::protocol::{MediaKind, Payload, PROTOCOL_VERSION};
    use crate::realtime::registry::DeviceConnection;
    use crate::storage::models::{PlaybackSession, SessionStatus};
    use crate::storage::repository::{AccountRepository, DeviceRepository, SessionRepository};
    use crate::storage::sqlite::SqliteSessionRepository;
    use tokio::sync::mpsc;

    async fn setup_session_repo() -> (
        tempfile::TempDir,
        SqliteSessionRepository,
        uuid::Uuid,
        uuid::Uuid,
        uuid::Uuid,
        uuid::Uuid,
    ) {
        let dir = tempfile::tempdir().unwrap();
        let url = format!("sqlite://{}/test.db", dir.path().display());
        let pool = crate::storage::open_pool(&url).await.unwrap();
        sqlx::migrate!("./migrations").run(&pool).await.unwrap();
        let acc_repo = crate::storage::sqlite::SqliteAccountRepository::new(pool.clone());
        let dev_repo = crate::storage::sqlite::SqliteDeviceRepository::new(pool.clone());
        let session_repo = SqliteSessionRepository::new(pool);
        let acc = acc_repo.upsert_by_lookup_key("k", 100).await.unwrap();
        let dev = dev_repo
            .create(acc.id, "P", "web", None, 0, "h", Uuid::new_v4())
            .await
            .unwrap();
        let target = dev_repo
            .create(acc.id, "Target", "web", None, 0, "h", Uuid::new_v4())
            .await
            .unwrap();
        let session = PlaybackSession {
            id: Uuid::new_v4(),
            device_id: dev.id,
            account_id: acc.id,
            generation: 1,
            snapshot_revision: 1,
            status: SessionStatus::Online,
            last_snapshot: Some("{}".into()),
            last_snapshot_at: Some(Utc::now()),
            offline_at: None,
            transferred_to_device: None,
            transferred_to_session: None,
            created_at: Utc::now(),
            updated_at: Utc::now(),
        };
        session_repo.upsert_snapshot(&session, "{}").await.unwrap();
        (dir, session_repo, session.id, acc.id, dev.id, target.id)
    }

    fn sample_snapshot(session_id: Uuid) -> PlaybackSnapshot {
        PlaybackSnapshot {
            session_id,
            logical_playback_session_id: session_id,
            media_kind: MediaKind::Song,
            song_id: "song-1".into(),
            progress_seconds: 10.0,
            duration_seconds: 180.0,
            is_playing: false,
            is_waiting: false,
            sampled_at: 1_700_000_000.0,
            context_queue: vec!["song-1".into()],
            context_index: Some(0),
            source_id: None,
            source_name: None,
            user_queue: vec![],
            in_user_queue: false,
            restore_previous: vec![],
            shuffle: false,
            repeat: "off".into(),
            volume: Some(0.5),
            accumulated_play_seconds: 12.0,
            history_written: false,
            now_playing_sent: true,
            scrobble_sent: false,
        }
    }

    fn register_fake_device(
        registry: &Arc<ConnectionRegistry>,
        device_id: Uuid,
        account_id: Uuid,
    ) -> mpsc::UnboundedReceiver<crate::protocol::Envelope> {
        let (tx, rx) = mpsc::unbounded_channel();
        registry.register(DeviceConnection {
            connection_id: Uuid::new_v4(),
            device_id,
            account_id,
            tx,
            last_seq: 0,
            negotiated: crate::protocol::CapabilitySet::NONE,
        });
        rx
    }

    #[tokio::test]
    async fn concurrent_handoff_conflict() {
        let (_dir, session_repo, session_id, acc_id, _source, _target) = setup_session_repo().await;
        let coord = HandoffCoordinator::new();
        let registry = Arc::new(ConnectionRegistry::new());

        // First transaction succeeds in starting.
        let txn1 = Uuid::new_v4();
        let _state1 = coord
            .start_transaction(
                &session_repo,
                &registry,
                txn1,
                Uuid::new_v4(),
                session_id,
                1,
                1,
                Uuid::new_v4(),
                15,
                acc_id,
            )
            .await
            .unwrap();

        // Second transaction for the same session conflicts.
        let txn2 = Uuid::new_v4();
        let err = coord
            .start_transaction(
                &session_repo,
                &registry,
                txn2,
                Uuid::new_v4(),
                session_id,
                1,
                1,
                Uuid::new_v4(),
                15,
                acc_id,
            )
            .await
            .unwrap_err();
        assert_eq!(err.code, ErrorCode::HandoffConflict);
    }

    #[tokio::test]
    async fn stale_epoch_rejected() {
        let (_dir, session_repo, session_id, acc_id, _source, _target) = setup_session_repo().await;
        let coord = HandoffCoordinator::new();
        let registry = Arc::new(ConnectionRegistry::new());
        let err = coord
            .start_transaction(
                &session_repo,
                &registry,
                Uuid::new_v4(),
                Uuid::new_v4(),
                session_id,
                99, // wrong generation
                1,
                Uuid::new_v4(),
                15,
                acc_id,
            )
            .await
            .unwrap_err();
        assert_eq!(err.code, ErrorCode::StaleEpoch);
    }

    #[tokio::test]
    async fn start_transaction_tolerates_snapshot_revision_update() {
        let (_dir, session_repo, session_id, acc_id, _source, _target) = setup_session_repo().await;
        let coord = HandoffCoordinator::new();
        let registry = Arc::new(ConnectionRegistry::new());
        let state = coord
            .start_transaction(
                &session_repo,
                &registry,
                Uuid::new_v4(),
                Uuid::new_v4(),
                session_id,
                1,
                0,
                Uuid::new_v4(),
                15,
                acc_id,
            )
            .await
            .unwrap();
        assert_eq!(state.source_session_id, session_id);
        assert_eq!(state.source_generation, 1);
    }

    #[tokio::test]
    async fn fail_transaction_notifies_target() {
        let (_dir, session_repo, session_id, acc_id, source_device_id, target_device_id) =
            setup_session_repo().await;
        let coord = HandoffCoordinator::new();
        let registry = Arc::new(ConnectionRegistry::new());
        let mut rx_target = register_fake_device(&registry, target_device_id, acc_id);
        let transaction_id = Uuid::new_v4();

        coord
            .start_transaction(
                &session_repo,
                &registry,
                transaction_id,
                source_device_id,
                session_id,
                1,
                1,
                target_device_id,
                15,
                acc_id,
            )
            .await
            .unwrap();

        coord.fail_transaction(&registry, transaction_id, ErrorCode::SourceChanged);

        assert!(matches!(
            rx_target.recv().await.unwrap().payload,
            Payload::HandoffRelinquishPending { .. }
        ));
        let env = rx_target.recv().await.expect("target received failure");
        assert_eq!(env.version, PROTOCOL_VERSION);
        assert_eq!(env.source_device_id, Some(source_device_id));
        assert_eq!(env.target_device_id, Some(target_device_id));
        assert_eq!(env.session_id, Some(session_id));
        match env.payload {
            Payload::HandoffFailed {
                transaction_id: got_transaction_id,
                code,
            } => {
                assert_eq!(got_transaction_id, transaction_id);
                assert_eq!(code, ErrorCode::SourceChanged);
            }
            other => panic!("expected HandoffFailed, got {:?}", other),
        }
        assert!(coord.get_state(transaction_id).is_none());
    }

    #[tokio::test]
    async fn commit_relinquish_tolerates_snapshot_revision_update() {
        let (_dir, session_repo, session_id, acc_id, source_device_id, target_device_id) =
            setup_session_repo().await;
        let coord = HandoffCoordinator::new();
        let registry = Arc::new(ConnectionRegistry::new());
        let mut rx_source = register_fake_device(&registry, source_device_id, acc_id);
        let mut rx_target = register_fake_device(&registry, target_device_id, acc_id);
        let transaction_id = Uuid::new_v4();

        coord
            .start_transaction(
                &session_repo,
                &registry,
                transaction_id,
                source_device_id,
                session_id,
                1,
                1,
                target_device_id,
                15,
                acc_id,
            )
            .await
            .unwrap();

        let mut session = session_repo
            .find_by_id(session_id)
            .await
            .unwrap()
            .expect("session exists");
        session.snapshot_revision = 2;
        session_repo.upsert_snapshot(&session, "{}").await.unwrap();

        let new_generation = coord
            .commit_relinquish(
                &session_repo,
                &registry,
                transaction_id,
                sample_snapshot(session_id),
            )
            .await
            .unwrap();
        assert_eq!(new_generation, 2);

        assert!(matches!(
            rx_source.recv().await.unwrap().payload,
            Payload::PrepareRelinquish { .. }
        ));
        assert!(matches!(
            rx_target.recv().await.unwrap().payload,
            Payload::HandoffRelinquishPending { .. }
        ));
        assert!(
            matches!(rx_source.recv().await.unwrap().payload, Payload::HandoffRelinquished { transaction_id: received, .. } if received == transaction_id)
        );
        let recovered = session_repo
            .handoff_outcome(acc_id, transaction_id)
            .await
            .unwrap()
            .unwrap();
        assert_eq!(recovered.generation, new_generation);
        assert_eq!(recovered.snapshot.session_id, session_id);
        let env = rx_target.recv().await.expect("target received commit");
        match env.payload {
            Payload::HandoffCommitted {
                transaction_id: got_transaction_id,
                new_generation: got_generation,
                ..
            } => {
                assert_eq!(got_transaction_id, transaction_id);
                assert_eq!(got_generation, new_generation);
            }
            other => panic!("expected HandoffCommitted, got {:?}", other),
        }
    }

    #[tokio::test]
    async fn commit_generation_change_can_be_reported_to_target() {
        let (_dir, session_repo, session_id, acc_id, _source, _target) = setup_session_repo().await;
        let coord = HandoffCoordinator::new();
        let registry = Arc::new(ConnectionRegistry::new());
        let source_device_id = Uuid::new_v4();
        let target_device_id = Uuid::new_v4();
        let mut rx_target = register_fake_device(&registry, target_device_id, acc_id);
        let transaction_id = Uuid::new_v4();

        coord
            .start_transaction(
                &session_repo,
                &registry,
                transaction_id,
                source_device_id,
                session_id,
                1,
                1,
                target_device_id,
                15,
                acc_id,
            )
            .await
            .unwrap();

        let bumped = session_repo.bump_generation(session_id).await.unwrap();
        assert_eq!(bumped, 2);

        let err = coord
            .commit_relinquish(
                &session_repo,
                &registry,
                transaction_id,
                sample_snapshot(Uuid::new_v4()),
            )
            .await
            .unwrap_err();
        assert_eq!(err.code, ErrorCode::SourceChanged);

        coord.fail_transaction(&registry, transaction_id, err.code);
        assert!(matches!(
            rx_target.recv().await.unwrap().payload,
            Payload::HandoffRelinquishPending { .. }
        ));
        let env = rx_target.recv().await.expect("target received failure");
        match env.payload {
            Payload::HandoffFailed {
                transaction_id: got_transaction_id,
                code,
            } => {
                assert_eq!(got_transaction_id, transaction_id);
                assert_eq!(code, ErrorCode::SourceChanged);
            }
            other => panic!("expected HandoffFailed, got {:?}", other),
        }
    }

    #[tokio::test]
    async fn offline_handoff_within_window_succeeds() {
        let dir = tempfile::tempdir().unwrap();
        let url = format!("sqlite://{}/test.db", dir.path().display());
        let pool = crate::storage::open_pool(&url).await.unwrap();
        sqlx::migrate!("./migrations").run(&pool).await.unwrap();
        let acc_repo = crate::storage::sqlite::SqliteAccountRepository::new(pool.clone());
        let dev_repo = crate::storage::sqlite::SqliteDeviceRepository::new(pool.clone());
        let session_repo = SqliteSessionRepository::new(pool);
        let acc = acc_repo.upsert_by_lookup_key("k", 100).await.unwrap();
        let dev_a = dev_repo
            .create(acc.id, "A", "web", None, 0, "h", Uuid::new_v4())
            .await
            .unwrap();
        let dev_b = dev_repo
            .create(acc.id, "B", "web", None, 0, "h2", Uuid::new_v4())
            .await
            .unwrap();
        let session = PlaybackSession {
            id: Uuid::new_v4(),
            device_id: dev_a.id,
            account_id: acc.id,
            generation: 1,
            snapshot_revision: 1,
            status: SessionStatus::Online,
            last_snapshot: Some("{}".into()),
            last_snapshot_at: Some(Utc::now()),
            offline_at: Some(Utc::now() - chrono::Duration::hours(7)), // within 8h
            transferred_to_device: None,
            transferred_to_session: None,
            created_at: Utc::now(),
            updated_at: Utc::now(),
        };
        session_repo
            .upsert_snapshot(
                &session,
                &serde_json::to_string(&sample_snapshot(session.id)).unwrap(),
            )
            .await
            .unwrap();
        session_repo
            .set_status(session.id, SessionStatus::Offline, Utc::now())
            .await
            .unwrap();

        let coord = HandoffCoordinator::new();
        let registry = Arc::new(ConnectionRegistry::new());
        let new_gen = coord
            .offline_handoff(
                &session_repo,
                &registry,
                Uuid::new_v4(),
                dev_a.id,
                session.id,
                dev_b.id,
                chrono::Duration::hours(8),
                acc.id,
            )
            .await
            .unwrap();
        assert_eq!(new_gen.generation, 2);
    }

    #[tokio::test]
    async fn offline_handoff_after_window_rejected() {
        let dir = tempfile::tempdir().unwrap();
        let url = format!("sqlite://{}/test.db", dir.path().display());
        let pool = crate::storage::open_pool(&url).await.unwrap();
        sqlx::migrate!("./migrations").run(&pool).await.unwrap();
        let acc_repo = crate::storage::sqlite::SqliteAccountRepository::new(pool.clone());
        let dev_repo = crate::storage::sqlite::SqliteDeviceRepository::new(pool.clone());
        let session_repo = SqliteSessionRepository::new(pool);
        let acc = acc_repo.upsert_by_lookup_key("k", 100).await.unwrap();
        let dev_a = dev_repo
            .create(acc.id, "A", "web", None, 0, "h", Uuid::new_v4())
            .await
            .unwrap();
        let dev_b = dev_repo
            .create(acc.id, "B", "web", None, 0, "h2", Uuid::new_v4())
            .await
            .unwrap();
        let session = PlaybackSession {
            id: Uuid::new_v4(),
            device_id: dev_a.id,
            account_id: acc.id,
            generation: 1,
            snapshot_revision: 1,
            status: SessionStatus::Offline,
            last_snapshot: Some("{}".into()),
            last_snapshot_at: Some(Utc::now()),
            offline_at: Some(Utc::now() - chrono::Duration::hours(9)), // past 8h
            transferred_to_device: None,
            transferred_to_session: None,
            created_at: Utc::now(),
            updated_at: Utc::now(),
        };
        session_repo.upsert_snapshot(&session, "{}").await.unwrap();

        let coord = HandoffCoordinator::new();
        let registry = Arc::new(ConnectionRegistry::new());
        let err = coord
            .offline_handoff(
                &session_repo,
                &registry,
                Uuid::new_v4(),
                dev_a.id,
                session.id,
                dev_b.id,
                chrono::Duration::hours(8),
                acc.id,
            )
            .await
            .unwrap_err();
        assert_eq!(err.code, ErrorCode::SnapshotExpired);
    }
}
