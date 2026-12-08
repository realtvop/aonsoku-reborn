-- Account preferences synced between devices (`/v1/preferences`): one
-- last-writer-wins JSON value per (account, namespace, key), ordered by
-- (updated_at, operation_id). A NULL value is a tombstone. Rows are removed
-- only with the account, so MAX(revision) per account is its monotonic
-- revision counter, shared by every namespace.
CREATE TABLE account_preferences (
    account_id TEXT NOT NULL REFERENCES accounts(id) ON DELETE CASCADE,
    namespace TEXT NOT NULL,
    key TEXT NOT NULL,
    value TEXT,
    updated_at INTEGER NOT NULL,
    operation_id TEXT NOT NULL,
    revision INTEGER NOT NULL,
    PRIMARY KEY (account_id, namespace, key)
);

CREATE UNIQUE INDEX idx_account_preferences_revision
    ON account_preferences(account_id, revision);
