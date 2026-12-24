-- Play history synced between devices (`/v1/history`). Replaces the
-- operation log of `history_entries`, `history_operations` and
-- `history_tombstones`, which no client ever wrote; those tables are left
-- unused. A listen is one row, `song` the JSON its device sent. Every write
-- that changes an account's history takes the next
-- `accounts.history_revision`; `accounts.history_limit` is how many listens
-- it keeps, and listens up to `accounts.history_cleared_at` (ms) are gone.
CREATE TABLE play_history (
    account_id TEXT NOT NULL REFERENCES accounts(id) ON DELETE CASCADE,
    event_id TEXT NOT NULL,
    played_at INTEGER NOT NULL,
    song TEXT NOT NULL,
    revision INTEGER NOT NULL,
    PRIMARY KEY (account_id, event_id)
);

CREATE INDEX idx_play_history_played_at
    ON play_history(account_id, played_at);

-- Listens a user removed, so that a device that missed it cannot add them
-- again. Kept for the tombstone retention.
CREATE TABLE play_history_removed (
    account_id TEXT NOT NULL REFERENCES accounts(id) ON DELETE CASCADE,
    event_id TEXT NOT NULL,
    removed_at INTEGER NOT NULL,
    PRIMARY KEY (account_id, event_id)
);

ALTER TABLE accounts ADD COLUMN history_cleared_at INTEGER NOT NULL DEFAULT 0;
