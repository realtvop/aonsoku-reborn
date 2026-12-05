import {
  Clock,
  Context,
  Deferred,
  Effect,
  Layer,
  Queue,
  type Scope,
  Semaphore,
  Stream,
  SubscriptionRef,
} from "effect";
import { HostFileSystem, HostHttp, HostLifecycle } from "../host/index.ts";
import { CoreSqlClient } from "../library/sql-client.ts";
import type { AccountScope } from "../session/account.ts";
import { SessionError } from "../session/models.ts";
import { SessionScope } from "../session/session-scope.ts";
import type { SubsonicService } from "../subsonic/subsonic-service.ts";
import {
  type CachedSongFile,
  downloadPrecedence,
  type DownloadPriority,
  type OfflineDownloadEntry,
  type OfflineEnqueueRequest,
  OfflineError,
  type OfflinePolicy,
  type OfflineStateSnapshot,
} from "./models.ts";
import { isByteCount, offlineStore, storage } from "./store.ts";

export const MAX_CONCURRENT_DOWNLOADS = 4;
const defaultPolicy: OfflinePolicy = {
  maxCacheBytes: "1073741824",
  allowMeteredSmartDownloads: false,
  allowMeteredExplicitDownloads: true,
};

type StopReason = "reschedule" | "cancelled";
interface Transfer {
  readonly stop: Deferred.Deferred<void>;
  readonly done: Deferred.Deferred<void>;
  stopReason?: StopReason;
}

const rank = (entry: OfflineDownloadEntry) => downloadPrecedence[entry.priority];
const isPending = ({ status }: OfflineDownloadEntry) =>
  status === "queued" || status === "downloading" || status === "pausedMetered";
const isPinned = (priority: DownloadPriority) =>
  priority === "playing" || priority === "explicit";
const cancelled = new OfflineError({ kind: "cancelled" });
const insufficientSpace = new OfflineError({ kind: "insufficientSpace" });

const audioTypes = new Map([
  ["mp3", "audio/mpeg"],
  ["flac", "audio/flac"],
  ["aac", "audio/aac"],
  ["m4a", "audio/mp4"],
  ["ogg", "audio/ogg"],
  ["opus", "audio/opus"],
  ["wav", "audio/wav"],
  ["webm", "audio/webm"],
]);

function fileExtension(mimeType: string) {
  for (const [extension, type] of audioTypes) {
    if (type === mimeType.toLowerCase()) return extension;
  }
  return "audio";
}

function validSongId(songId: string) {
  return songId.trim().length > 0 && !songId.includes("\0");
}

function validRequest(request: OfflineEnqueueRequest) {
  return (
    validSongId(request.songId) &&
    (request.format === null || /^[a-z0-9]{1,16}$/i.test(request.format)) &&
    (request.mimeType === null ||
      /^(?:audio\/[a-z0-9.+-]+|application\/(?:ogg|octet-stream))$/i.test(request.mimeType)) &&
    (request.maxBitRate === null ||
      (Number.isSafeInteger(request.maxBitRate) && request.maxBitRate >= 0))
  );
}

function joinPath(directory: string, file: string) {
  return `${directory.replace(/[/\\]+$/, "")}/${file}`;
}

function newFileName() {
  const bytes = crypto.getRandomValues(new Uint8Array(16));
  const id = Array.from(bytes, (byte) => byte.toString(16).padStart(2, "0")).join("");
  return `aonsoku-offline-${id}`;
}

function makeAccountOffline(
  scope: Scope.Scope,
  owner: AccountScope,
  subsonic: SubsonicService["Service"],
  sql: CoreSqlClient["Service"],
  fs: HostFileSystem["Service"],
  http: HostHttp["Service"],
  lifecycle: HostLifecycle["Service"],
) {
  return Effect.gen(function* () {
    const paths = yield* storage(fs.storagePaths());
    const store = offlineStore(sql, owner);
    yield* store.migrate;
    const cached = new Map((yield* store.cachedFiles).map((file) => [file.songId, file]));
    const downloads = new Map((yield* store.queue).map((entry) => [entry.songId, entry]));
    let policy = (yield* store.policy) ?? defaultPolicy;
    let online = false;
    let metered = false;
    let freeDiskBytes: string | null = null;

    const transfers = new Map<string, Transfer>();
    const gate = yield* Semaphore.make(1);
    const locked = <A, E>(effect: Effect.Effect<A, E>) =>
      gate.withPermit(Effect.uninterruptible(effect));

    const totalCachedBytes = () =>
      [...cached.values()].reduce((total, file) => total + BigInt(file.sizeBytes), 0n);
    const snapshot = (): OfflineStateSnapshot => ({
      downloads: [...downloads.values()],
      cachedCount: cached.size,
      totalCachedBytes: String(totalCachedBytes()),
      freeDiskBytes,
      online,
      metered,
      policy,
    });
    const state = yield* SubscriptionRef.make(snapshot());
    const publish = Effect.sync(snapshot).pipe(
      Effect.flatMap((value) => SubscriptionRef.set(state, value)),
    );

    function freeBytes(path: string) {
      return storage(fs.freeBytes({ path })).pipe(
        Effect.filterOrFail(isByteCount, () => new OfflineError({ kind: "storage" })),
      );
    }

    const refreshFree = Effect.option(freeBytes(paths.cacheDir)).pipe(
      Effect.tap((bytes) => Effect.sync(() => {
        freeDiskBytes = bytes._tag === "Some" ? bytes.value : null;
      })),
    );

    function queueStatus(entry: OfflineDownloadEntry): "queued" | "pausedMetered" {
      const allowed = entry.priority === "playing" ||
        (entry.priority === "explicit" ? policy.allowMeteredExplicitDownloads : policy.allowMeteredSmartDownloads);
      return online && metered && !allowed ? "pausedMetered" : "queued";
    }

    function saveEntries(entries: readonly OfflineDownloadEntry[]) {
      return Effect.gen(function* () {
        if (entries.length === 0) return;
        yield* storage(sql.transaction(entries.flatMap(store.saveQueue)));
        for (const entry of entries) downloads.set(entry.songId, entry);
      });
    }

    function stopTransfer(transfer: Transfer, reason: StopReason) {
      if (transfer.stopReason === "cancelled") return Effect.void;
      transfer.stopReason = reason;
      return Effect.asVoid(Deferred.succeed(transfer.stop, undefined));
    }

    function removeCached(file: CachedSongFile, deleteDisk: boolean) {
      return Effect.gen(function* () {
        if (deleteDisk) yield* storage(fs.delete({ path: file.localPath }));
        const completed = downloads.get(file.songId)?.status === "completed";
        yield* storage(sql.transaction([
          store.deleteFile(file.songId),
          ...(completed ? [store.deleteQueue(file.songId)] : []),
        ]));
        cached.delete(file.songId);
        if (completed) downloads.delete(file.songId);
      });
    }

    function trimToQuota(maxCacheBytes: string, incoming = 0n) {
      return Effect.gen(function* () {
        let excess = totalCachedBytes() + incoming - BigInt(maxCacheBytes);
        if (excess <= 0n) return;
        const victims: CachedSongFile[] = [];
        const oldestFirst = [...cached.values()]
          .filter((file) => !file.pinned)
          .sort((left, right) => {
            const a = BigInt(left.lastAccessedAtMs);
            const b = BigInt(right.lastAccessedAtMs);
            return a < b ? -1 : a > b ? 1 : 0;
          });
        for (const file of oldestFirst) {
          victims.push(file);
          excess -= BigInt(file.sizeBytes);
          if (excess <= 0n) break;
        }
        if (excess > 0n) return yield* insufficientSpace;
        for (const file of victims) yield* removeCached(file, true);
      });
    }

    function commitFile(
      entry: OfflineDownloadEntry,
      staging: string,
      baseName: string,
      sizeBytes: string,
    ) {
      return Effect.gen(function* () {
        const directory = isPinned(entry.priority) ? paths.downloadsDir : paths.cacheDir;
        const mimeType = entry.mimeType ??
          audioTypes.get(entry.format?.toLowerCase() ?? "") ??
          "application/octet-stream";
        const localPath = joinPath(directory, `${baseName}.${fileExtension(mimeType)}`);
        // The rename uses the blocks already allocated for staging.
        yield* freeBytes(directory);
        yield* trimToQuota(policy.maxCacheBytes, BigInt(sizeBytes));
        const lastAccessedAtMs = String(yield* Clock.currentTimeMillis);
        const file = { songId: entry.songId, localPath, sizeBytes, mimeType,
          lastAccessedAtMs, pinned: isPinned(entry.priority) };
        const completed = { ...entry, status: "completed", errorKind: null } as const;
        yield* storage(fs.atomicMove({ fromPath: staging, toPath: localPath })).pipe(
          Effect.andThen(storage(sql.transaction([
            ...store.saveFile(file),
            ...store.saveQueue(completed),
          ]))),
          Effect.onError(() => removePartial(localPath)),
        );
        cached.set(entry.songId, file);
        downloads.set(entry.songId, completed);
      });
    }

    function removePartial(path: string) {
      return fs.delete({ path }).pipe(
        Effect.catch(() => Effect.logWarning("Offline file cleanup failed")),
      );
    }

    function download(entry: OfflineDownloadEntry, staging: string) {
      return Effect.gen(function* () {
        const available = yield* freeBytes(paths.tempDir);
        if (available === "0") return yield* insufficientSpace;
        const url = yield* subsonic.buildStreamUrl(entry.songId, entry).pipe(
          Effect.mapError(() => new OfflineError({ kind: "invalidInput" })),
        );
        const completed = yield* http.downloadToFile({
          request: { method: "GET", url, headers: {}, body: null,
            timeoutMs: 300_000, idempotent: true },
          destPath: staging,
        }).pipe(
          Stream.runFold(() => false, (received, event) =>
            received || (event._tag === "completed" && event.path === staging)),
          Effect.mapError(({ kind }) =>
            kind === "cancelled" ? cancelled : new OfflineError({ kind: "network" })),
        );
        if (!completed) return yield* new OfflineError({ kind: "network" });
        const { exists, isDirectory, sizeBytes } = yield* storage(fs.stat({ path: staging }));
        if (!exists || isDirectory || !isByteCount(sizeBytes) || sizeBytes === "0")
          return yield* new OfflineError({ kind: "storage" });
        return sizeBytes;
      });
    }

    function runTransfer(entry: OfflineDownloadEntry, work: Transfer): Effect.Effect<void> {
      const { songId } = entry;
      return Effect.gen(function* () {
        const result = yield* Effect.result(Effect.gen(function* () {
          const baseName = yield* storage(Effect.try(newFileName));
          const staging = joinPath(paths.tempDir, `${baseName}.partial`);
          yield* Effect.gen(function* () {
            const sizeBytes = yield* Effect.raceFirst(
              download(entry, staging),
              Effect.andThen(Deferred.await(work.stop), Effect.fail(cancelled)),
            );
            yield* locked(Effect.gen(function* () {
              const current = downloads.get(songId);
              if (work.stopReason || scope.state._tag === "Closed" || !current)
                return yield* cancelled;
              yield* commitFile(current, staging, baseName, sizeBytes);
            }));
          }).pipe(Effect.onError(() => removePartial(staging)));
        }).pipe(
          Effect.catchDefect(() => Effect.fail(new OfflineError({ kind: "storage" }))),
        ));

        yield* locked(Effect.gen(function* () {
          transfers.delete(songId);
          const current = downloads.get(songId);
          if (scope.state._tag === "Closed") return;
          if (current && result._tag === "Failure") {
            const status = work.stopReason === "cancelled" ? "cancelled"
              : work.stopReason ? queueStatus(current) : "failed";
            const updated = { ...current, status,
              errorKind: work.stopReason ? null : result.failure.kind } as const;
            yield* saveEntries([updated]).pipe(Effect.catch(() =>
              Effect.sync(() => downloads.set(songId, { ...updated, status: "failed", errorKind: "storage" })),
            ));
          }
          yield* refreshFree;
          yield* reconcile();
        }));
      }).pipe(
        Effect.catch(() => publish),
        Effect.ensuring(Deferred.succeed(work.done, undefined)),
      );
    }

    function reconcile(): Effect.Effect<void, OfflineError> {
      return Effect.gen(function* () {
        if (scope.state._tag === "Closed") return;
        const waiting: OfflineDownloadEntry[] = [];
        for (const entry of downloads.values()) {
          if (!isPending(entry)) continue;
          const status = queueStatus(entry);
          const running = transfers.get(entry.songId);
          if (running) {
            if (!online || status === "pausedMetered")
              yield* stopTransfer(running, "reschedule");
          } else if (entry.status !== status) {
            waiting.push({ ...entry, status, errorKind: null });
          }
        }
        yield* saveEntries(waiting);

        if (online) {
          const queued = [...downloads.values()]
            .filter((entry) => entry.status === "queued" && !transfers.has(entry.songId))
            .sort((left, right) => rank(left) - rank(right));
          while (transfers.size < MAX_CONCURRENT_DOWNLOADS && queued.length > 0) {
            const entry = queued.shift();
            if (!entry) break;
            const running = { ...entry, status: "downloading" } as const;
            yield* saveEntries([running]);
            const work = { stop: yield* Deferred.make<void>(), done: yield* Deferred.make<void>() };
            transfers.set(entry.songId, work);
            yield* Effect.forkIn(runTransfer(running, work), scope);
          }

          const running = [...transfers.entries()]
            .flatMap(([songId, work]) => {
              const entry = downloads.get(songId);
              return entry && !work.stopReason ? [{ entry, work }] : [];
            })
            .sort((left, right) => rank(right.entry) - rank(left.entry));
          // An already stopping transfer will supply a slot when its cleanup ends.
          const stopping = transfers.size - running.length;
          for (const [index, candidate] of queued.slice(stopping).entries()) {
            const victim = running[index];
            if (!victim || rank(candidate) >= rank(victim.entry)) break;
            yield* stopTransfer(victim.work, "reschedule");
          }
        }
        yield* publish;
      });
    }

    function updateNetwork(nextOnline: boolean, nextMetered: boolean) {
      return locked(Effect.gen(function* () {
        online = nextOnline;
        metered = nextMetered;
        yield* reconcile();
      }).pipe(Effect.catch(() => publish)));
    }

    function cancelMatching(songId?: string) {
      return Effect.gen(function* () {
        const done: Deferred.Deferred<void>[] = [];
        const entries: OfflineDownloadEntry[] = [];
        for (const entry of downloads.values()) {
          if ((songId !== undefined && songId !== entry.songId) || !isPending(entry)) continue;
          const work = transfers.get(entry.songId);
          if (work) {
            yield* stopTransfer(work, "cancelled");
            done.push(work.done);
          } else {
            entries.push({ ...entry, status: "cancelled", errorKind: null });
          }
        }
        yield* saveEntries(entries);
        return done;
      });
    }

    const awaitCleanup = (done: readonly Deferred.Deferred<void>[]) =>
      Effect.forEach(done, (completion) => Deferred.await(completion), { discard: true });

    function lookup(songId: string, pin = false) {
      return Effect.gen(function* () {
        if (!validSongId(songId)) return yield* new OfflineError({ kind: "invalidInput" });
        const file = cached.get(songId);
        if (!file) return null;
        if (!(yield* storage(fs.exists({ path: file.localPath })))) {
          yield* removeCached(file, false);
          return null;
        }
        const updated = { ...file, pinned: file.pinned || pin,
          lastAccessedAtMs: String(yield* Clock.currentTimeMillis) };
        yield* storage(sql.transaction(store.saveFile(updated)));
        cached.set(songId, updated);
        return updated;
      });
    }

    function clear(songId?: string) {
      return locked(Effect.gen(function* () {
        if (songId !== undefined && !validSongId(songId))
          return yield* new OfflineError({ kind: "invalidInput" });
        const done = yield* cancelMatching(songId);
        for (const file of cached.values()) {
          if (songId === undefined || file.songId === songId)
            yield* removeCached(file, true);
        }
        yield* refreshFree;
        return done;
      }).pipe(Effect.ensuring(publish))).pipe(Effect.flatMap(awaitCleanup));
    }

    // Restore owed work and wait for the host's first network observation.
    yield* refreshFree;
    yield* reconcile();
    const start = Effect.forkIn(
      Effect.suspend(() => lifecycle.events().pipe(
        Stream.runForEach((event) => event._tag === "networkChanged"
          ? updateNetwork(event.online, event.metered) : Effect.void),
      )).pipe(
        Effect.ignore,
        Effect.andThen(Effect.suspend(() => updateNetwork(false, metered))),
        Effect.andThen(Effect.sleep("1 second")),
        Effect.forever,
      ),
      scope,
    );

    return {
      start,
      enqueue: (request: OfflineEnqueueRequest) => locked(Effect.gen(function* () {
        if (!validRequest(request)) return yield* new OfflineError({ kind: "invalidInput" });
        const previous = downloads.get(request.songId);
        const file = yield* lookup(request.songId, isPinned(request.priority));
        if (file) {
          const priority = previous && rank(previous) < downloadPrecedence[request.priority]
            ? previous.priority : request.priority;
          yield* saveEntries([{ ...request, priority, status: "completed", errorKind: null }]);
        } else if (!previous || !isPending(previous)) {
          yield* saveEntries([{ ...request, status: "queued", errorKind: null }]);
        } else if (downloadPrecedence[request.priority] < rank(previous)) {
          yield* saveEntries([{ ...previous, priority: request.priority }]);
        }
        yield* reconcile();
        const entry = downloads.get(request.songId);
        if (!entry) return yield* new OfflineError({ kind: "notFound" });
        return entry;
      })),
      cancel: (songId?: string) =>
        locked(Effect.gen(function* () {
          if (songId !== undefined && !validSongId(songId))
            return yield* new OfflineError({ kind: "invalidInput" });
          const done = yield* cancelMatching(songId);
          yield* publish;
          return done;
        })).pipe(Effect.flatMap(awaitCleanup)),
      getState: locked(Effect.gen(function* () {
        yield* refreshFree;
        yield* publish;
        return SubscriptionRef.getUnsafe(state);
      })),
      watchState: SubscriptionRef.changes(state),
      getCachedSong: (songId: string) => locked(lookup(songId).pipe(Effect.ensuring(publish))),
      clear,
      setPolicy: (next: OfflinePolicy) => locked(Effect.gen(function* () {
        if (!isByteCount(next.maxCacheBytes)) return yield* new OfflineError({ kind: "invalidInput" });
        yield* trimToQuota(next.maxCacheBytes);
        yield* storage(sql.transaction(store.savePolicy(next)));
        policy = next;
        yield* refreshFree;
        yield* reconcile();
      }).pipe(Effect.onError(() => publish))),
    };
  });
}

type AccountOffline = Effect.Success<ReturnType<typeof makeAccountOffline>>;

const makeOffline = Effect.gen(function* () {
  const session = yield* SessionScope;
  const sql = yield* CoreSqlClient;
  const fs = yield* HostFileSystem;
  const http = yield* HostHttp;
  const lifecycle = yield* HostLifecycle;
  const initialize = yield* Semaphore.make(1);
  const accounts = new WeakMap<Scope.Scope, AccountOffline>();

  function withAccount<A>(use: (account: AccountOffline) => Effect.Effect<A, OfflineError>) {
    return session.withAccount((credentials, scope, subsonic) =>
      initialize.withPermit(Effect.gen(function* () {
        const current = accounts.get(scope);
        if (current) return current;
        const account = yield* makeAccountOffline(scope, credentials.account, subsonic, sql, fs, http, lifecycle);
        yield* Effect.uninterruptible(Effect.gen(function* () {
          accounts.set(scope, account);
          yield* account.start;
        }));
        return account;
      })).pipe(Effect.flatMap(use)),
    ).pipe(Effect.mapError((error) => error instanceof SessionError
      ? new OfflineError({ kind: error.kind === "notSignedIn" ? "notSignedIn" : "storage" }) : error));
  }

  return {
    enqueue: (request: OfflineEnqueueRequest) => withAccount((account) => account.enqueue(request)),
    cancel: (songId: string) => withAccount((account) => account.cancel(songId)),
    cancelAll: () => withAccount((account) => account.cancel()),
    getState: withAccount((account) => account.getState),
    watchState: Stream.callback<OfflineStateSnapshot, OfflineError>((queue) =>
      withAccount((account) => account.watchState.pipe(
        Stream.runForEach((value) => Effect.asVoid(Queue.offer(queue, value))),
      )),
      { bufferSize: 1, strategy: "sliding" },
    ),
    getCachedSong: (songId: string) => withAccount((account) => account.getCachedSong(songId)),
    evict: (songId: string) => withAccount((account) => account.clear(songId)),
    clearCache: () => withAccount((account) => account.clear()),
    setPolicy: (policy: OfflinePolicy) => withAccount((account) => account.setPolicy(policy)),
  };
});

export class OfflineService extends Context.Service<
  OfflineService,
  Effect.Success<typeof makeOffline>
>()("@aonsoku/core/OfflineService") {
  static readonly layer = Layer.effect(OfflineService, makeOffline);
}
