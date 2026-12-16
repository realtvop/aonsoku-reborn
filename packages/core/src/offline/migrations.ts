import { Effect, Schema } from "effect";
import { CoreSqlClient, statement } from "../library/sql-client.ts";

export const migrateOfflineSchema = Effect.gen(function* () {
  const sql = yield* CoreSqlClient;
  yield* sql.transaction([
    statement(`CREATE TABLE IF NOT EXISTS offline_cached_songs (
      primaryServerUrl TEXT NOT NULL, username TEXT NOT NULL, songId TEXT NOT NULL,
      localPath TEXT NOT NULL, sizeBytes INTEGER NOT NULL, mimeType TEXT NOT NULL,
      lastAccessedAtMs INTEGER NOT NULL, pinned INTEGER NOT NULL,
      PRIMARY KEY (primaryServerUrl, username, songId)
    )`),
    statement(`CREATE TABLE IF NOT EXISTS offline_download_queue (
      primaryServerUrl TEXT NOT NULL, username TEXT NOT NULL, songId TEXT NOT NULL,
      entryJson TEXT NOT NULL, PRIMARY KEY (primaryServerUrl, username, songId)
    )`),
    statement(`CREATE TABLE IF NOT EXISTS offline_policy (
      primaryServerUrl TEXT NOT NULL, username TEXT NOT NULL,
      maxCacheBytes INTEGER NOT NULL, allowMeteredSmartDownloads INTEGER NOT NULL,
      allowMeteredExplicitDownloads INTEGER NOT NULL,
      PRIMARY KEY (primaryServerUrl, username)
    )`),
    statement(`CREATE TABLE IF NOT EXISTS offline_staging_files (
      primaryServerUrl TEXT NOT NULL, username TEXT NOT NULL, path TEXT NOT NULL,
      originalPath TEXT, needsDrain INTEGER NOT NULL,
      PRIMARY KEY (primaryServerUrl, username, path)
    )`),
  ]);
  const columns = yield* sql.query(
    statement("PRAGMA table_info(offline_policy)"),
    Schema.Struct({ name: Schema.String }),
  );
  if (!columns.some(({ name }) => name === "maxConcurrentDownloads")) {
    yield* sql.execute(statement("ALTER TABLE offline_policy ADD COLUMN maxConcurrentDownloads INTEGER"));
  }
  if (!columns.some(({ name }) => name === "allowMeteredStreamFill")) {
    yield* sql.execute(statement("ALTER TABLE offline_policy ADD COLUMN allowMeteredStreamFill INTEGER"));
  }
});
