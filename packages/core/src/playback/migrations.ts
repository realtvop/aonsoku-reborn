import { Effect, Schema } from "effect";
import { CoreSqlClient, statement } from "../library/sql-client.ts";

export const migratePlaybackSchema = Effect.gen(function* () {
  const sql = yield* CoreSqlClient;
  yield* sql.transaction([
    statement(`CREATE TABLE IF NOT EXISTS playback_persisted_state (
      primaryServerUrl TEXT NOT NULL, username TEXT NOT NULL, recordJson TEXT NOT NULL,
      PRIMARY KEY (primaryServerUrl, username)
    )`),
    statement(`CREATE TABLE IF NOT EXISTS playback_scrobble_queue (
      primaryServerUrl TEXT NOT NULL, username TEXT NOT NULL, episodeId TEXT NOT NULL,
      songId TEXT NOT NULL, startedAtMs INTEGER NOT NULL,
      PRIMARY KEY (primaryServerUrl, username, episodeId)
    )`),
  ]);
  const columns = yield* sql.query(
    statement("PRAGMA table_info(playback_scrobble_queue)"),
    Schema.Struct({ name: Schema.String }),
  );
  const existing = new Set(columns.map(({ name }) => name));
  const missing = [
    ["outcome", "TEXT NOT NULL DEFAULT 'pending'"],
    ["attempts", "INTEGER NOT NULL DEFAULT 0"],
    ["retryAtMs", "INTEGER NOT NULL DEFAULT 0"],
  ].filter(([name]) => !existing.has(name));
  if (missing.length) {
    yield* sql.transaction(missing.map(([name, definition]) =>
      statement(`ALTER TABLE playback_scrobble_queue ADD COLUMN ${name} ${definition}`)));
  }
});
