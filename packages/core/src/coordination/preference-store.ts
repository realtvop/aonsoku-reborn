// Account preference documents (preferences.ts) and the play history
// (history.ts) in the core database. Each namespace, and the history, keeps
// one `kv_snapshots` row per account, erased with the account's data and
// moved with it when the account keeps its data.
import { Effect, Schema } from "effect";
import { type CoreSqlClient, statement } from "../library/sql-client.ts";
import type { AccountScope } from "../session/account.ts";
import {
  type HistoryDocument,
  type PreferenceDocument,
  parseHistoryDocument,
  parsePreferenceDocument,
} from "./shared.ts";

const PREFERENCE_KEY_PREFIX = "coordination.preferences.";
const PREFERENCE_KEY_PATTERN = `${PREFERENCE_KEY_PREFIX}%`;

/** The "Always use track covers" albums (`ALBUM_TRACK_COVERS_NAMESPACE`). */
export const ALBUM_TRACK_COVERS_KEY = `${PREFERENCE_KEY_PREFIX}albumTrackCovers.v1`;

/** Songs and albums left out of shuffles (`SHUFFLE_EXCLUSIONS_NAMESPACE`). */
export const SHUFFLE_EXCLUSIONS_KEY = `${PREFERENCE_KEY_PREFIX}shuffleExclusions.v1`;

/** The play history; under the prefix, so it is erased and moved alike. */
const HISTORY_KEY = `${PREFERENCE_KEY_PREFIX}playHistory.v1`;

const Row = Schema.Struct({ value: Schema.String });

type Sql = CoreSqlClient["Service"];

function parseJson(text: string): unknown {
  try {
    return JSON.parse(text);
  } catch {
    return null;
  }
}

function readDocument(sql: Sql, account: AccountScope, key: string) {
  return sql
    .query(
      statement(
        "SELECT value FROM kv_snapshots WHERE key = ? AND primaryServerUrl = ? AND username = ?",
        key,
        account.primaryServerUrl,
        account.username,
      ),
      Row,
    )
    .pipe(Effect.map(([row]) => (row ? parseJson(row.value) : null)));
}

export function readPreferenceDocument(
  sql: Sql,
  account: AccountScope,
  key: string,
) {
  return Effect.map(readDocument(sql, account, key), parsePreferenceDocument);
}

/** The song of a listen: any JSON object with an ID. */
export type StoredSong = { readonly id: string };

export function storedSong(raw: unknown): StoredSong | null {
  return typeof raw === "object" &&
    raw !== null &&
    "id" in raw &&
    typeof raw.id === "string" &&
    raw.id
    ? (raw as StoredSong)
    : null;
}

/** Null for an account that has no history yet. */
export function readHistoryDocument(sql: Sql, account: AccountScope) {
  return Effect.map(readDocument(sql, account, HISTORY_KEY), (raw) =>
    raw === null ? null : parseHistoryDocument(raw, storedSong),
  );
}

export function writeHistoryDocument(
  sql: Sql,
  account: AccountScope,
  document: HistoryDocument<StoredSong>,
  now: number,
) {
  return writeDocument(sql, account, HISTORY_KEY, document, now);
}

export function writePreferenceDocument(
  sql: Sql,
  account: AccountScope,
  key: string,
  document: PreferenceDocument,
  now: number,
) {
  return writeDocument(sql, account, key, document, now);
}

function writeDocument(
  sql: Sql,
  account: AccountScope,
  key: string,
  document: object,
  now: number,
) {
  return sql.execute(
    statement(
      "INSERT OR REPLACE INTO kv_snapshots (key, primaryServerUrl, username, value, updatedAt) VALUES (?, ?, ?, ?, ?)",
      key,
      account.primaryServerUrl,
      account.username,
      JSON.stringify(document),
      now,
    ),
  );
}

/** Deletes every document of the account. */
export function erasePreferenceDocuments(account: AccountScope) {
  return statement(
    "DELETE FROM kv_snapshots WHERE key LIKE ? AND primaryServerUrl = ? AND username = ?",
    PREFERENCE_KEY_PATTERN,
    account.primaryServerUrl,
    account.username,
  );
}

/** Moves the documents to the account that keeps `from`'s data. */
export function transferPreferenceDocuments(
  sql: Sql,
  from: AccountScope,
  to: AccountScope,
) {
  return sql.transaction([
    erasePreferenceDocuments(to),
    statement(
      "UPDATE kv_snapshots SET primaryServerUrl = ?, username = ? WHERE key LIKE ? AND primaryServerUrl = ? AND username = ?",
      to.primaryServerUrl,
      to.username,
      PREFERENCE_KEY_PATTERN,
      from.primaryServerUrl,
      from.username,
    ),
  ]);
}
