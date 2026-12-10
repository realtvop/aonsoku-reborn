import { Database } from "bun:sqlite";
import path from "node:path";

const MIGRATIONS: string[] = [
  `
  CREATE TABLE runs (
    id TEXT PRIMARY KEY,
    workflow_id TEXT NOT NULL,
    workflow_name TEXT NOT NULL,
    status TEXT NOT NULL,
    inputs TEXT NOT NULL,
    created_at TEXT NOT NULL,
    started_at TEXT,
    finished_at TEXT,
    expires_at TEXT,
    updated_at TEXT NOT NULL,
    error TEXT
  );
  CREATE INDEX runs_created ON runs(created_at DESC);
  CREATE INDEX runs_status ON runs(status);

  CREATE TABLE steps (
    run_id TEXT NOT NULL REFERENCES runs(id) ON DELETE CASCADE,
    position INTEGER NOT NULL,
    id TEXT NOT NULL,
    name TEXT NOT NULL,
    status TEXT NOT NULL,
    started_at TEXT,
    finished_at TEXT,
    progress INTEGER,
    outputs TEXT NOT NULL DEFAULT '{}',
    error TEXT,
    PRIMARY KEY (run_id, id)
  );

  CREATE TABLE artifacts (
    id TEXT PRIMARY KEY,
    run_id TEXT NOT NULL REFERENCES runs(id) ON DELETE CASCADE,
    filename TEXT NOT NULL,
    file_path TEXT NOT NULL,
    mime_type TEXT NOT NULL,
    size_bytes INTEGER NOT NULL,
    duration_sec REAL,
    codec TEXT,
    bitrate_kbps INTEGER,
    sample_rate_hz INTEGER,
    metadata TEXT NOT NULL,
    artwork_path TEXT,
    source TEXT NOT NULL DEFAULT '{}',
    committed_path TEXT,
    created_at TEXT NOT NULL
  );
  CREATE INDEX artifacts_run ON artifacts(run_id);

  CREATE TABLE run_logs (
    seq INTEGER PRIMARY KEY AUTOINCREMENT,
    run_id TEXT NOT NULL REFERENCES runs(id) ON DELETE CASCADE,
    step_id TEXT NOT NULL,
    stream TEXT NOT NULL,
    line TEXT NOT NULL,
    ts TEXT NOT NULL
  );
  CREATE INDEX run_logs_run ON run_logs(run_id, seq);

  CREATE TABLE imports (
    provider TEXT NOT NULL,
    external_id TEXT NOT NULL,
    relative_path TEXT NOT NULL,
    imported_at TEXT NOT NULL,
    PRIMARY KEY (provider, external_id)
  );
  `,
  // The naming template a run's navidrome-import step chose (null: global).
  `
  ALTER TABLE runs ADD COLUMN naming_template TEXT;
  `,
];

/** Opens `companion.db` (WAL) and applies pending migrations. */
export function openDatabase(dataDir: string): Database {
  const db = new Database(path.join(dataDir, "companion.db"), {
    create: true,
    strict: true,
  });
  db.exec("PRAGMA journal_mode = WAL;");
  db.exec("PRAGMA foreign_keys = ON;");
  db.exec("PRAGMA busy_timeout = 5000;");
  const row = db.query("PRAGMA user_version").get() as {
    user_version: number;
  };
  for (let version = row.user_version; version < MIGRATIONS.length; version++) {
    db.transaction(() => {
      db.exec(MIGRATIONS[version]);
      db.exec(`PRAGMA user_version = ${version + 1}`);
    })();
  }
  return db;
}
