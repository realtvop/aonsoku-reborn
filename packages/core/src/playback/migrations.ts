import { Effect } from "effect";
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
});
