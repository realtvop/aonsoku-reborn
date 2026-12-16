import { audioFileExtension, normalizeAudioMimeType } from "./media.ts";
import {
  Clock,
  Context,
  Deferred,
  Effect,
  Exit,
  Layer,
  Queue,
  Schedule,
  Scope,
  Semaphore,
  Stream,
  SubscriptionRef,
} from "effect";
import { HostDownloadRejected, type HostError, HostFileSystem, HostHttp, HostLifecycle } from "../host/index.ts";
import { CoreSqlClient, type statement } from "../library/sql-client.ts";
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
import { isByteCount, offlineStore, recoverStagedFile, type StagedFile, storage } from "./store.ts";

const DEFAULT_CONCURRENT_DOWNLOADS = 4;
const MAX_CONCURRENT_DOWNLOADS = 8;
const defaultPolicy: OfflinePolicy = {
  maxCacheBytes: "1073741824",
  allowMeteredSmartDownloads: false,
  allowMeteredExplicitDownloads: true,
};

/** Tries a song gets while the server is in trouble, before it fails. */
const MAX_ATTEMPTS = 5;
const FIRST_PAUSE_MS = 2_000;
const LONGEST_PAUSE_MS = 60_000;
const LONGEST_RETRY_AFTER_MS = 3_600_000;

type StopReason = "reschedule" | "cancelled";
interface Transfer {
  readonly stop: Deferred.Deferred<void>;
  readonly done: Deferred.Deferred<void>;
  stopReason?: StopReason;
  trouble?: ServerTrouble;
}

/** A failure every other song would meet too, not one of this song. */
interface ServerTrouble {
  readonly retryAfterMs: number;
}

function serverTrouble(error: HostError | HostDownloadRejected): ServerTrouble | undefined {
  if (error instanceof HostDownloadRejected) {
    const { status, retryAfterSeconds = 0 } = error;
    return status === 408 || status === 425 || status === 429 || status >= 500
      ? { retryAfterMs: Math.min(Math.max(retryAfterSeconds, 0) * 1_000, LONGEST_RETRY_AFTER_MS) }
      : undefined;
  }
  return error.kind === "connection" || error.kind === "timeout" || error.kind === "network"
    ? { retryAfterMs: 0 } : undefined;
}

const rank = (entry: OfflineDownloadEntry) => downloadPrecedence[entry.priority];
const isPending = ({ status }: OfflineDownloadEntry) =>
  status === "queued" || status === "downloading" || status === "pausedMetered";
const isPinned = (priority: DownloadPriority) =>
  priority === "playing" || priority === "explicit";
const cancelled = new OfflineError({ kind: "cancelled" });
const insufficientSpace = new OfflineError({ kind: "insufficientSpace" });

function validSongId(songId: string) {
  return songId.trim().length > 0 && !songId.includes("\0");
}

function validRequest(request: OfflineEnqueueRequest) {
  return (
    validSongId(request.songId) &&
    (request.format === null || /^[a-z0-9]{1,16}$/i.test(request.format)) &&
    (request.mimeType === null ||
      /^(?:audio\/[a-z0-9.+-]+|application\/(?:ogg|octet-stream|mp4)|video\/mp4)$/i.test(request.mimeType)) &&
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
    const committedPaths = () => new Set([...cached.values()].map((file) => file.localPath));
    const recover = (file: StagedFile, paths: ReadonlySet<string>) =>
      recoverStagedFile(sql, store, fs, http, file, paths);
    for (const file of yield* store.stagedFiles) {
      yield* recover(file, committedPaths());
    }
    const downloads = new Map((yield* store.queue).map((entry) => [entry.songId, entry]));
    let policy = (yield* store.policy) ?? defaultPolicy;
    let online = false;
    let metered = false;
    let freeDiskBytes: string | null = null;

    const transfers = new Map<string, Transfer>();
    const leases = new Map<string, number>();
    const progress = new Map<string, number>();
    const attempts = new Map<string, number>();
    // Failed rounds since the server last answered. Until it does again, one
    // transfer at a time probes it.
    let failedRounds = 0;
    // While set, nothing starts.
    let pause: { readonly until: number; readonly byServer: boolean } | null = null;
    const gate = yield* Semaphore.make(1);
    const locked = <A, E>(effect: Effect.Effect<A, E>) =>
      gate.withPermit(Effect.uninterruptible(effect));

    const totalCachedBytes = () =>
      [...cached.values()].reduce((total, file) => total + BigInt(file.sizeBytes), 0n);
    const snapshot = (): OfflineStateSnapshot => ({
      downloads: [...downloads.values()],
      cachedCount: cached.size,
      cachedSongs: [...cached.values()].map(({ songId, sizeBytes, lastAccessedAtMs, pinned }) => ({
        songId, sizeBytes, lastAccessedAtMs,
        priority: downloads.get(songId)?.priority ?? (pinned ? "explicit" : "lru"),
      })),
      progress: Object.fromEntries(progress),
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
        (entry.priority === "lru" && policy.allowMeteredStreamFill === true) ||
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

    function forgetCached(file: CachedSongFile) {
      cached.delete(file.songId);
      if (downloads.get(file.songId)?.status === "completed") downloads.delete(file.songId);
    }

    function deleteCachedStatements(file: CachedSongFile) {
      return [
        store.deleteFile(file.songId),
        ...(downloads.get(file.songId)?.status === "completed" ? [store.deleteQueue(file.songId)] : []),
      ];
    }

    function quotaVictims(maxCacheBytes: string, incoming = 0n) {
      const evictable = [...cached.values()].filter((file) => !file.pinned);
      let excess = evictable.reduce((total, file) => total + BigInt(file.sizeBytes), incoming)
        - BigInt(maxCacheBytes);
      if (excess <= 0n) return Effect.succeed([]);
      const victims: CachedSongFile[] = [];
      const oldestFirst = evictable
        .filter((file) => !leases.has(file.localPath))
        .sort((left, right) => {
          const a = BigInt(left.lastAccessedAtMs);
          const b = BigInt(right.lastAccessedAtMs);
          return a < b ? -1 : a > b ? 1 : 0;
        });
      for (const file of oldestFirst) {
        victims.push(file);
        excess -= BigInt(file.sizeBytes);
        if (excess <= 0n) return Effect.succeed(victims);
      }
      return Effect.fail(insufficientSpace);
    }

    const logCleanupFailure = () => Effect.logWarning("Offline file cleanup failed");
    const cleanup = (file: StagedFile, paths: ReadonlySet<string>) =>
      recover(file, paths).pipe(Effect.catch(logCleanupFailure));

    function commitFiles(
      victims: readonly CachedSongFile[],
      statements: readonly ReturnType<typeof statement>[],
      incoming?: { staging: string; path: string },
    ) {
      return Effect.gen(function* () {
        const quarantined = victims.map(({ localPath }) => ({
          originalPath: localPath,
          path: `${localPath}.${newFileName()}.evict`,
          needsDrain: 0,
        }));
        const journal = incoming
          ? [...quarantined, { path: incoming.path, originalPath: null, needsDrain: 0 }]
          : quarantined;
        if (journal.length) yield* storage(sql.transaction(journal.map(store.trackFile)));
        const result = yield* Effect.result(Effect.gen(function* () {
          for (const { originalPath, path } of quarantined) {
            if (yield* storage(fs.exists({ path: originalPath }))) {
              yield* storage(fs.atomicMove({ fromPath: originalPath, toPath: path }));
            }
          }
          if (incoming) {
            yield* storage(fs.atomicMove({ fromPath: incoming.staging, toPath: incoming.path }));
          }
          yield* storage(sql.transaction([...victims.flatMap(deleteCachedStatements), ...statements]));
        }));

        if (result._tag === "Failure") {
          // Inspect the committed rows before recovery in case the host lost the SQL reply.
          const files = yield* store.cachedFiles;
          const paths = new Set(files.map((file) => file.localPath));
          for (const file of journal) yield* cleanup(file, paths);
          for (const file of victims) {
            if (!paths.has(file.localPath)) forgetCached(file);
          }
          if (incoming && paths.has(incoming.path)) {
            for (const file of files) cached.set(file.songId, file);
            for (const entry of yield* store.queue) downloads.set(entry.songId, entry);
            return;
          }
          return yield* result.failure;
        }

        for (const file of victims) forgetCached(file);
        const paths = committedPaths();
        if (incoming) paths.add(incoming.path);
        for (const file of journal) yield* cleanup(file, paths);
      });
    }

    function removeCached(file: CachedSongFile, deleteDisk: boolean) {
      return deleteDisk ? commitFiles([file], []) : Effect.gen(function* () {
        yield* storage(sql.transaction(deleteCachedStatements(file)));
        forgetCached(file);
      });
    }

    function commitFile(
      entry: OfflineDownloadEntry,
      staging: string,
      baseName: string,
      sizeBytes: string,
      mimeType: string,
    ) {
      return Effect.gen(function* () {
        const pinned = isPinned(entry.priority);
        const directory = pinned ? paths.downloadsDir : paths.cacheDir;
        const localPath = joinPath(directory, `${baseName}.${audioFileExtension(mimeType)}`);
        const victims = pinned ? [] : yield* quotaVictims(policy.maxCacheBytes, BigInt(sizeBytes));
        const lastAccessedAtMs = String(yield* Clock.currentTimeMillis);
        const file = { songId: entry.songId, localPath, sizeBytes, mimeType,
          lastAccessedAtMs, pinned };
        const completed = { ...entry, status: "completed", errorKind: null } as const;
        yield* commitFiles(victims, [
          ...store.saveFile(file),
          ...store.saveQueue(completed),
        ], { staging, path: localPath });
        cached.set(entry.songId, file);
        downloads.set(entry.songId, completed);
      });
    }

    function download(entry: OfflineDownloadEntry, staging: string, work: Transfer) {
      return Effect.gen(function* () {
        const available = yield* freeBytes(paths.tempDir);
        if (available === "0") return yield* insufficientSpace;
        if (isPinned(entry.priority) && (yield* freeBytes(paths.downloadsDir)) === "0")
          return yield* insufficientSpace;
        const url = yield* subsonic.buildStreamUrl(entry.songId, entry).pipe(
          Effect.mapError(() => new OfflineError({ kind: "invalidInput" })),
        );
        const reportedMime = yield* http.downloadToFile({
          request: { method: "GET", url, headers: {}, body: null,
            timeoutMs: 300_000, idempotent: true },
          destPath: staging,
        }).pipe(
          Stream.tap((event) => {
            if (event._tag !== "progress" || event.totalBytes == null || event.totalBytes <= 0) return Effect.void;
            const fraction = Math.floor(Math.min(1, event.bytesReceived / event.totalBytes) * 100) / 100;
            return locked(Effect.suspend(() => {
              if (transfers.get(entry.songId)?.stopReason || progress.get(entry.songId) === fraction) return Effect.void;
              progress.set(entry.songId, fraction);
              return publish;
            }));
          }),
          Stream.runFold((): string | null => null, (mime, event) =>
            event._tag === "completed" && event.path === staging ? event.mimeType : mime),
          Effect.mapError((error) => {
            work.trouble = serverTrouble(error);
            return error._tag === "HostError" && error.kind === "cancelled"
              ? cancelled : new OfflineError({ kind: "network" });
          }),
        );
        const mimeType = normalizeAudioMimeType(reportedMime);
        if (!mimeType)
          return yield* new OfflineError({ kind: "network" });
        const { exists, isDirectory, sizeBytes } = yield* storage(fs.stat({ path: staging }));
        if (!exists || isDirectory || !isByteCount(sizeBytes) || sizeBytes === "0")
          return yield* new OfflineError({ kind: "storage" });
        return { sizeBytes, mimeType };
      });
    }

    /** Holds the whole queue back, longer each round the server keeps failing. */
    function pauseQueue({ retryAfterMs }: ServerTrouble) {
      return Effect.gen(function* () {
        // Transfers that ran together fail together: that is one round.
        if (!pause) failedRounds += 1;
        const delay = Math.max(
          retryAfterMs,
          Math.min(FIRST_PAUSE_MS * 2 ** (failedRounds - 1), LONGEST_PAUSE_MS),
        );
        const until = (yield* Clock.currentTimeMillis) + delay;
        if (pause && pause.until >= until) return;
        const current = { until, byServer: retryAfterMs > 0 };
        pause = current;
        yield* Effect.forkIn(Effect.sleep(delay).pipe(
          Effect.andThen(locked(Effect.suspend(() => {
            if (pause !== current) return Effect.void;
            pause = null;
            return reconcile();
          }))),
          Effect.catch(() => publish),
        ), scope);
      });
    }

    function runTransfer(entry: OfflineDownloadEntry, work: Transfer): Effect.Effect<void> {
      const { songId } = entry;
      return Effect.gen(function* () {
        const result = yield* Effect.result(Effect.gen(function* () {
          const baseName = yield* storage(Effect.try(newFileName));
          const staging = joinPath(paths.tempDir, `${baseName}.partial`);
          const tracked = { path: staging, originalPath: null, needsDrain: 1 };
          let completed = false;
          const drain = Effect.suspend(() => completed || !http.cancelDownload ? Effect.void
            : storage(Effect.interruptible(http.cancelDownload(staging)).pipe(Effect.timeout("5 seconds"))));
          const removeStaging = cleanup({ ...tracked, needsDrain: 0 }, new Set());
          yield* Effect.uninterruptibleMask((restore) => Effect.gen(function* () {
            yield* storage(sql.execute(store.trackFile(tracked)));
            return yield* restore(Effect.gen(function* () {
              const { sizeBytes, mimeType } = yield* Effect.raceFirst(
                download(entry, staging, work),
                Effect.andThen(Deferred.await(work.stop), Effect.fail(cancelled)),
              );
              completed = true;
              yield* locked(Effect.gen(function* () {
                const current = downloads.get(songId);
                if (work.stopReason || scope.state._tag === "Closed" || !current)
                  return yield* cancelled;
                yield* commitFile(current, staging, baseName, sizeBytes, mimeType);
              }));
            }).pipe(
              Effect.onExit((exit) => Exit.hasInterrupts(exit) ? Effect.void
                : restore(drain.pipe(Effect.retry({ schedule: Schedule.spaced("1 second") }))).pipe(
                    Effect.andThen(removeStaging),
                  )),
              Effect.onInterrupt(() => drain.pipe(
                Effect.andThen(removeStaging),
                Effect.catch(logCleanupFailure),
              )),
            ));
          }));
        }).pipe(
          Effect.catchDefect(() => Effect.fail(new OfflineError({ kind: "storage" }))),
        ));

        yield* locked(Effect.gen(function* () {
          transfers.delete(songId);
          progress.delete(songId);
          const current = downloads.get(songId);
          if (scope.state._tag === "Closed") return;
          const trouble = work.stopReason ? undefined : work.trouble;
          if (trouble) yield* pauseQueue(trouble);
          else if (!work.stopReason) failedRounds = 0;
          const tries = (attempts.get(songId) ?? 0) + (trouble ? 1 : 0);
          const retry = trouble !== undefined && tries < MAX_ATTEMPTS;
          if (retry) attempts.set(songId, tries);
          else if (work.stopReason !== "reschedule") attempts.delete(songId);
          if (current && current.status !== "completed" && result._tag === "Failure") {
            const requeue = retry || work.stopReason === "reschedule";
            const status = work.stopReason === "cancelled" ? "cancelled"
              : requeue ? queueStatus(current) : "failed";
            const updated = { ...current, status,
              errorKind: requeue || work.stopReason ? null : result.failure.kind } as const;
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

        if (online && !pause) {
          const limit = failedRounds > 0 ? 1
            : policy.maxConcurrentDownloads ?? DEFAULT_CONCURRENT_DOWNLOADS;
          const queued = [...downloads.values()]
            .filter((entry) => entry.status === "queued" && !transfers.has(entry.songId))
            // A song that failed waits behind the others, so it cannot hold them up.
            .sort((left, right) => rank(left) - rank(right) ||
              (attempts.get(left.songId) ?? 0) - (attempts.get(right.songId) ?? 0));
          while (transfers.size < limit && queued.length > 0) {
            const entry = queued.shift();
            if (!entry) break;
            const running = { ...entry, status: "downloading" } as const;
            yield* saveEntries([running]);
            const work = { stop: yield* Deferred.make<void>(), done: yield* Deferred.make<void>() };
            transfers.set(entry.songId, work);
            yield* Effect.forkIn(runTransfer(running, work), scope);
          }

          // After the limit was lowered, a stopped transfer frees no slot.
          const running = transfers.size > limit ? [] : [...transfers.entries()]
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
        // A new connection may reach the server, unless it named a time.
        if (nextOnline && !online) {
          failedRounds = 0;
          if (!pause?.byServer) pause = null;
        }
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
            attempts.delete(entry.songId);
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

    function enqueue(request: OfflineEnqueueRequest) {
      return Effect.gen(function* () {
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
      });
    }

    return {
      start,
      enqueue: (request: OfflineEnqueueRequest) => locked(enqueue(request)),
      fillStreamCache: (songId: string) => locked(Effect.gen(function* () {
        const previous = downloads.get(songId);
        if (policy.maxCacheBytes === "0" || (previous && rank(previous) < downloadPrecedence.lru)) return;
        yield* enqueue({ songId, priority: "lru", mimeType: null, format: null, maxBitRate: null });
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
      acquireCacheLease: (songId: string) => locked(Effect.gen(function* () {
        const file = yield* lookup(songId);
        if (!file) return null;
        const { localPath } = file;
        leases.set(localPath, (leases.get(localPath) ?? 0) + 1);
        let released = false;
        const release = locked(Effect.sync(() => {
          if (released) return;
          released = true;
          const count = leases.get(localPath) ?? 0;
          if (count <= 1) leases.delete(localPath);
          else leases.set(localPath, count - 1);
        }));
        const invalidate = locked(Effect.gen(function* () {
          const current = cached.get(songId);
          if (current?.localPath === localPath) yield* removeCached(current, true);
        }).pipe(Effect.ensuring(publish)));
        return { file, release, invalidate };
      }).pipe(Effect.ensuring(publish))),
      clear,
      setPolicy: (next: OfflinePolicy) => locked(Effect.gen(function* () {
        const limit = next.maxConcurrentDownloads ?? DEFAULT_CONCURRENT_DOWNLOADS;
        if (!isByteCount(next.maxCacheBytes) || !Number.isInteger(limit) ||
          limit < 1 || limit > MAX_CONCURRENT_DOWNLOADS)
          return yield* new OfflineError({ kind: "invalidInput" });
        const victims = yield* quotaVictims(next.maxCacheBytes);
        yield* commitFiles(victims, store.savePolicy(next));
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

  function forAccount(scope: Scope.Scope, owner: AccountScope, subsonic: SubsonicService["Service"]) {
    return initialize.withPermit(Effect.gen(function* () {
      const current = accounts.get(scope);
      if (current) return current;
      const offlineScope = yield* Scope.fork(scope, "parallel");
      const account = yield* makeAccountOffline(offlineScope, owner, subsonic, sql, fs, http, lifecycle).pipe(
        Effect.onExit((exit) => Exit.isFailure(exit) ? Scope.close(offlineScope, exit) : Effect.void),
      );
      yield* Effect.uninterruptible(Effect.gen(function* () {
        accounts.set(scope, account);
        yield* account.start;
      }));
      return account;
    }));
  }

  function withAccount<A>(use: (account: AccountOffline) => Effect.Effect<A, OfflineError>) {
    return session.withAccount((credentials, scope, subsonic) =>
      forAccount(scope, credentials.account, subsonic).pipe(Effect.flatMap(use)),
    ).pipe(Effect.mapError((error) => error instanceof SessionError
      ? new OfflineError({ kind: error.kind === "notSignedIn" ? "notSignedIn" : "storage" }) : error));
  }

  return {
    forAccount,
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
    acquireCacheLease: (songId: string) => withAccount((account) => account.acquireCacheLease(songId)),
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
