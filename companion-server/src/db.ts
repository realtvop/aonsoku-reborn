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
  // Navidrome's songs as `LibraryIndex` keeps them, and the library song an
  // import became.
  `
  CREATE TABLE library_songs (
    id TEXT PRIMARY KEY,
    song_key TEXT,
    album_key TEXT NOT NULL,
    duration REAL,
    size INTEGER,
    suffix TEXT,
    updated_at INTEGER NOT NULL
  );
  CREATE INDEX library_songs_key ON library_songs(song_key);
  CREATE INDEX library_songs_size ON library_songs(size);

  CREATE TABLE library_isrcs (
    isrc TEXT NOT NULL,
    song_id TEXT NOT NULL REFERENCES library_songs(id) ON DELETE CASCADE,
    PRIMARY KEY (isrc, song_id)
  );
  CREATE INDEX library_isrcs_song ON library_isrcs(song_id);

  CREATE TABLE library_index_state (
    key TEXT PRIMARY KEY,
    value TEXT NOT NULL
  );

  ALTER TABLE imports ADD COLUMN library_song_id TEXT;
  `,
  // Items the API listed (`ItemStore`) and "Add to library" requests.
  `
  CREATE TABLE discovery_items (
    provider TEXT NOT NULL,
    external_id TEXT NOT NULL,
    type TEXT NOT NULL,
    item TEXT NOT NULL,
    seen_at INTEGER NOT NULL,
    PRIMARY KEY (provider, external_id, type)
  );
  CREATE INDEX discovery_items_seen ON discovery_items(seen_at);

  CREATE TABLE acquisitions (
    id TEXT PRIMARY KEY,
    provider TEXT NOT NULL,
    external_id TEXT NOT NULL,
    type TEXT NOT NULL,
    item TEXT NOT NULL,
    state TEXT NOT NULL,
    run_id TEXT,
    files TEXT NOT NULL DEFAULT '[]',
    error TEXT,
    resumed INTEGER NOT NULL DEFAULT 0,
    indexing_since INTEGER,
    created_at TEXT NOT NULL,
    updated_at TEXT NOT NULL,
    UNIQUE (provider, external_id, type)
  );
  CREATE INDEX acquisitions_state ON acquisitions(state);
  `,
  // The songs of an album or playlist whose page was opened, and when that
  // list last changed.
  `
  ALTER TABLE discovery_items ADD COLUMN tracks TEXT;
  ALTER TABLE discovery_items ADD COLUMN tracks_at INTEGER;
  CREATE INDEX library_songs_album ON library_songs(album_key);
  `,
  // When an item was last played, as the clients' histories show it later.
  "ALTER TABLE discovery_items ADD COLUMN played_at INTEGER;",
  // A lookup of the library in the sources that was taken back before a
  // release: added for the databases that have it, then removed.
  `
  ALTER TABLE library_songs ADD COLUMN album_id TEXT;
  ALTER TABLE library_songs ADD COLUMN artists TEXT NOT NULL DEFAULT '[]';
  ALTER TABLE library_songs ADD COLUMN track INTEGER;
  ALTER TABLE library_songs ADD COLUMN disc INTEGER;
  CREATE TABLE source_recordings (provider TEXT, isrc TEXT);
  `,
  `
  DROP TABLE source_recordings;
  ALTER TABLE library_songs DROP COLUMN album_id;
  ALTER TABLE library_songs DROP COLUMN artists;
  ALTER TABLE library_songs DROP COLUMN track;
  ALTER TABLE library_songs DROP COLUMN disc;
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
