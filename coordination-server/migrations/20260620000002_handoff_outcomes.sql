CREATE TABLE handoff_outcomes (
    account_id TEXT NOT NULL REFERENCES accounts(id) ON DELETE CASCADE,
    transaction_id TEXT NOT NULL,
    outcome TEXT NOT NULL,
    committed_at TEXT NOT NULL,
    PRIMARY KEY (account_id, transaction_id)
);

CREATE INDEX idx_handoff_outcomes_committed_at ON handoff_outcomes(committed_at);
