import type { DeviceDto, HistorySong, PlaybackSnapshot } from "./protocol";

export interface Device extends DeviceDto {
  refreshHash: string;
  refreshUsedAt: number;
}
export interface Meta {
  accountId: string;
  historyLimit: number;
  historyGeneration: number;
  historyRevision: number;
  /** Listens up to this time (ms) were cleared; absent until the first clear. */
  historyClearedAt?: number;
  /** Account preference revision; absent until the first preference write. */
  preferenceRevision?: number;
}
export interface Session {
  id: string;
  deviceId: string;
  generation: number;
  snapshotRevision: number;
  snapshot: PlaybackSnapshot;
  confirmedAt: number;
  offlineAt: number | null;
  transferredTo: string | null;
}
export interface Handoff {
  id: string;
  source: string;
  target: string;
  sessionId: string;
  generation: number;
  snapshotRevision: number;
  deadline: number;
  phase: "candidate" | "relinquish";
}
export interface Timed {
  expires: number;
}
/** One listen of the play history. */
export interface Listen {
  eventId: string;
  playedAt: number;
  song: HistorySong;
  revision: number;
}

// Per-record SQLite rows avoid rewriting an account's entire history for a snapshot.
// All compound transitions run in transactionSync; no network awaits inside a transaction.
export class Store {
  constructor(readonly storage: DurableObjectStorage) {
    storage.sql.exec(
      "CREATE TABLE IF NOT EXISTS records (key TEXT PRIMARY KEY, value TEXT NOT NULL)",
    );
  }
  get<T>(key: string): T | undefined {
    const row = this.storage.sql
      .exec<{ value: string }>("SELECT value FROM records WHERE key = ?", key)
      .toArray()[0];
    return row ? (JSON.parse(row.value) as T) : undefined;
  }
  set(key: string, value: unknown) {
    this.storage.sql.exec(
      "INSERT INTO records (key, value) VALUES (?, ?) ON CONFLICT(key) DO UPDATE SET value = excluded.value",
      key,
      JSON.stringify(value),
    );
  }
  delete(key: string) {
    this.storage.sql.exec("DELETE FROM records WHERE key = ?", key);
  }
  list<T>(prefix: string): T[] {
    return this.storage.sql
      .exec<{ value: string }>(
        "SELECT value FROM records WHERE key >= ? AND key < ?",
        prefix,
        `${prefix}\uffff`,
      )
      .toArray()
      .map((row) => JSON.parse(row.value) as T);
  }
  entries<T>(prefix: string): { key: string; value: T }[] {
    return this.storage.sql
      .exec<{ key: string; value: string }>(
        "SELECT key, value FROM records WHERE key >= ? AND key < ?",
        prefix,
        `${prefix}\uffff`,
      )
      .toArray()
      .map((row) => ({ key: row.key, value: JSON.parse(row.value) as T }));
  }
  count(prefix: string): number {
    return (
      this.storage.sql
        .exec<{ count: number }>(
          "SELECT COUNT(*) AS count FROM records WHERE key >= ? AND key < ?",
          prefix,
          `${prefix}\uffff`,
        )
        .toArray()[0]?.count ?? 0
    );
  }
  // Records under `prefix` whose JSON `revision` exceeds `after`, oldest
  // first. Filtering in SQLite avoids parsing a whole prefix per page.
  afterRevision<T>(prefix: string, after: number, limit: number): T[] {
    return this.storage.sql
      .exec<{ value: string }>(
        "SELECT value FROM records WHERE key >= ? AND key < ? AND json_extract(value, '$.revision') > ? ORDER BY json_extract(value, '$.revision') LIMIT ?",
        prefix,
        `${prefix}\uffff`,
        after,
        limit,
      )
      .toArray()
      .map((row) => JSON.parse(row.value) as T);
  }
  transaction<T>(callback: () => T): T {
    return this.storage.transactionSync(callback);
  }
  clear() {
    this.storage.sql.exec("DELETE FROM records");
  }
}
