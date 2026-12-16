import { Effect, Schema } from "effect";
import { type HostFileSystem, type HostHttp, isSqlInt64 } from "../host/index.ts";
import { CoreSqlClient, statement } from "../library/sql-client.ts";
import type { AccountScope } from "../session/account.ts";
import { migrateOfflineSchema } from "./migrations.ts";
import {
  CachedSongFile,
  OfflineDownloadEntry,
  OfflineError,
  type OfflinePolicy,
} from "./models.ts";

const accountKey = "primaryServerUrl = ? AND username = ?";
const songKey = `${accountKey} AND songId = ?`;

const cacheRow = Schema.Struct({ ...CachedSongFile.fields, pinned: Schema.Int });
const policyRow = Schema.Struct({
  maxCacheBytes: Schema.String,
  allowMeteredSmartDownloads: Schema.Int,
  allowMeteredExplicitDownloads: Schema.Int,
  maxConcurrentDownloads: Schema.NullOr(Schema.Int),
  allowMeteredStreamFill: Schema.NullOr(Schema.Int),
});
const queueRow = Schema.Struct({ entryJson: Schema.String });
const stagingRow = Schema.Struct({
  path: Schema.String,
  originalPath: Schema.NullOr(Schema.String),
  needsDrain: Schema.Int,
});
export type StagedFile = typeof stagingRow.Type;
const decodeEntry = Schema.decodeUnknownSync(OfflineDownloadEntry);

export function storage<A, R>(effect: Effect.Effect<A, unknown, R>) {
  return Effect.mapError(effect, () => new OfflineError({ kind: "storage" }));
}

export function isByteCount(value: string) {
  return !value.startsWith("-") && isSqlInt64(value);
}

export function offlineStore(sql: CoreSqlClient["Service"], account: AccountScope) {
  const key = [account.primaryServerUrl, account.username] as const;

  return {
    migrate: storage(migrateOfflineSchema.pipe(Effect.provideService(CoreSqlClient, sql))),
    cachedFiles: storage(
      sql.query(
        statement(
          `SELECT songId, localPath, CAST(sizeBytes AS TEXT) AS sizeBytes, mimeType,
            CAST(lastAccessedAtMs AS TEXT) AS lastAccessedAtMs, pinned
            FROM offline_cached_songs WHERE ${accountKey}`,
          ...key,
        ),
        cacheRow,
      ).pipe(Effect.flatMap((rows) =>
        Effect.try(() => rows.map(({ pinned, ...file }) => {
          if (!isByteCount(file.sizeBytes) || !isByteCount(file.lastAccessedAtMs))
            throw new Error("Invalid offline file metadata");
          return { ...file, pinned: pinned !== 0 };
        })),
      )),
    ),
    queue: storage(
      sql.query(
        statement(`SELECT entryJson FROM offline_download_queue WHERE ${accountKey} ORDER BY rowid`, ...key),
        queueRow,
      ).pipe(Effect.flatMap((rows) =>
        Effect.try(() => rows.map(({ entryJson }) => decodeEntry(JSON.parse(entryJson)))),
      )),
    ),
    policy: storage(sql.query(
      statement(
        `SELECT CAST(maxCacheBytes AS TEXT) AS maxCacheBytes, allowMeteredSmartDownloads,
          allowMeteredExplicitDownloads, maxConcurrentDownloads, allowMeteredStreamFill
          FROM offline_policy WHERE ${accountKey}`,
        ...key,
      ),
      policyRow,
    ).pipe(Effect.flatMap(([row]) => Effect.try(() => {
      if (!row) return null;
      if (!isByteCount(row.maxCacheBytes)) throw new Error("Invalid offline quota");
      return {
        maxCacheBytes: row.maxCacheBytes,
        allowMeteredSmartDownloads: row.allowMeteredSmartDownloads !== 0,
        allowMeteredExplicitDownloads: row.allowMeteredExplicitDownloads !== 0,
        ...(row.maxConcurrentDownloads === null ? {} : { maxConcurrentDownloads: row.maxConcurrentDownloads }),
        ...(row.allowMeteredStreamFill === null ? {} : { allowMeteredStreamFill: row.allowMeteredStreamFill !== 0 }),
      };
    })))),
    saveQueue: (entry: OfflineDownloadEntry) => {
      const json = JSON.stringify(entry);
      return [
        statement(`INSERT OR IGNORE INTO offline_download_queue
          (primaryServerUrl, username, songId, entryJson) VALUES (?, ?, ?, ?)`,
          ...key, entry.songId, json),
        statement(`UPDATE offline_download_queue SET entryJson = ? WHERE ${songKey}`,
          json, ...key, entry.songId),
      ];
    },
    saveFile: (file: CachedSongFile) => {
      const values = [file.localPath, BigInt(file.sizeBytes), file.mimeType,
        BigInt(file.lastAccessedAtMs), file.pinned] as const;
      return [
        statement(`INSERT OR IGNORE INTO offline_cached_songs
          (primaryServerUrl, username, songId, localPath, sizeBytes, mimeType, lastAccessedAtMs, pinned)
          VALUES (?, ?, ?, ?, ?, ?, ?, ?)`, ...key, file.songId, ...values),
        statement(`UPDATE offline_cached_songs SET localPath = ?, sizeBytes = ?, mimeType = ?,
          lastAccessedAtMs = ?, pinned = ? WHERE ${songKey}`, ...values, ...key, file.songId),
      ];
    },
    savePolicy: (policy: OfflinePolicy) => {
      const values = [BigInt(policy.maxCacheBytes), policy.allowMeteredSmartDownloads,
        policy.allowMeteredExplicitDownloads, policy.maxConcurrentDownloads ?? null,
        policy.allowMeteredStreamFill ?? null] as const;
      return [
        statement(`INSERT OR IGNORE INTO offline_policy (primaryServerUrl, username, maxCacheBytes,
          allowMeteredSmartDownloads, allowMeteredExplicitDownloads, maxConcurrentDownloads,
          allowMeteredStreamFill) VALUES (?, ?, ?, ?, ?, ?, ?)`,
          ...key, ...values),
        statement(`UPDATE offline_policy SET maxCacheBytes = ?, allowMeteredSmartDownloads = ?,
          allowMeteredExplicitDownloads = ?, maxConcurrentDownloads = ?, allowMeteredStreamFill = ?
          WHERE ${accountKey}`, ...values, ...key),
      ];
    },
    deleteFile: (songId: string) =>
      statement(`DELETE FROM offline_cached_songs WHERE ${songKey}`, ...key, songId),
    deleteQueue: (songId: string) =>
      statement(`DELETE FROM offline_download_queue WHERE ${songKey}`, ...key, songId),
    stagedFiles: storage(sql.query(
      statement(`SELECT path, originalPath, needsDrain FROM offline_staging_files WHERE ${accountKey}`, ...key),
      stagingRow,
    )),
    trackFile: ({ path, originalPath, needsDrain }: StagedFile) =>
      statement(`INSERT OR IGNORE INTO offline_staging_files
        (primaryServerUrl, username, path, originalPath, needsDrain) VALUES (?, ?, ?, ?, ?)`,
        ...key, path, originalPath, needsDrain),
    forgetFile: (path: string) =>
      statement(`DELETE FROM offline_staging_files WHERE ${accountKey} AND path = ?`, ...key, path),
    erase: [
      statement(`DELETE FROM offline_download_queue WHERE ${accountKey}`, ...key),
      statement(`DELETE FROM offline_policy WHERE ${accountKey}`, ...key),
      statement(`DELETE FROM offline_cached_songs WHERE ${accountKey}`, ...key),
    ],
  };
}

export function recoverStagedFile(
  sql: CoreSqlClient["Service"],
  store: ReturnType<typeof offlineStore>,
  fs: HostFileSystem["Service"],
  http: HostHttp["Service"],
  file: StagedFile,
  committedPaths: ReadonlySet<string>,
) {
  return Effect.gen(function* () {
    if (file.needsDrain && http.cancelDownload) {
      yield* storage(Effect.interruptible(http.cancelDownload(file.path)).pipe(Effect.timeout("5 seconds")));
    }
    if (file.originalPath && committedPaths.has(file.originalPath)) {
      if (yield* storage(fs.exists({ path: file.path }))) {
        yield* storage(fs.atomicMove({ fromPath: file.path, toPath: file.originalPath }));
      }
    } else if (!committedPaths.has(file.path)) {
      yield* storage(fs.delete({ path: file.path }));
    }
    yield* storage(sql.execute(store.forgetFile(file.path)));
  });
}

export function eraseOfflineAccount(
  owner: AccountScope, fs: HostFileSystem["Service"], http: HostHttp["Service"],
) {
  return Effect.gen(function* () {
    const sql = yield* CoreSqlClient;
    const store = offlineStore(sql, owner);
    yield* store.migrate;
    const files = yield* store.cachedFiles;
    for (const staging of yield* store.stagedFiles) {
      yield* recoverStagedFile(sql, store, fs, http, staging, new Set());
    }
    for (const { localPath } of files) {
      yield* storage(fs.delete({ path: localPath }));
    }
    yield* storage(sql.transaction(store.erase));
  });
}

export function transferOfflineAccount(
  sql: CoreSqlClient["Service"], owner: AccountScope, next: AccountScope,
) {
  return Effect.gen(function* () {
    const store = offlineStore(sql, owner);
    yield* store.migrate;
    const from = [owner.primaryServerUrl, owner.username] as const;
    const to = [next.primaryServerUrl, next.username] as const;
    const tables = [
      ["offline_cached_songs", "songId"],
      ["offline_download_queue", "songId"],
      ["offline_policy", "1"],
      ["offline_staging_files", "path"],
    ] as const;
    yield* storage(sql.transaction([
      // The kept library wins duplicates. Journal displaced files so they can
      // still be cleaned up after a restart, without touching either owner's
      // files before the database transaction commits.
      statement(`INSERT OR IGNORE INTO offline_staging_files
        (primaryServerUrl, username, path, originalPath, needsDrain)
        SELECT target.primaryServerUrl, target.username, target.localPath, NULL, 0
        FROM offline_cached_songs AS target JOIN offline_cached_songs AS source USING (songId)
        WHERE target.primaryServerUrl = ? AND target.username = ?
          AND source.primaryServerUrl = ? AND source.username = ?
          AND target.localPath <> source.localPath`, ...to, ...from),
      ...tables.flatMap(([table, key]) => [
        statement(`DELETE FROM ${table} WHERE ${accountKey}
          AND ${key} IN (SELECT ${key} FROM ${table} WHERE ${accountKey})`, ...to, ...from),
        statement(`UPDATE ${table} SET primaryServerUrl = ?, username = ? WHERE ${accountKey}`, ...to, ...from),
      ]),
    ]));
  });
}
