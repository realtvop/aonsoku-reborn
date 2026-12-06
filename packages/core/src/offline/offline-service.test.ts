import { DatabaseSync, type SQLOutputValue } from "node:sqlite";
import {
  jsonFrameSerialization,
  layerDuplexProtocol,
  type RpcFrame,
  type RpcFrameTransport,
} from "@aonsoku/core-protocol";
import {
  Deferred,
  Effect,
  Fiber,
  Layer,
  Option,
  type Scope,
  Stream,
  SubscriptionRef,
} from "effect";
import { RpcClient, RpcServer } from "effect/rpc";
import { TestClock } from "effect/testing";
import { expect, it } from "vitest";
import { validateContract } from "../../../rpc-codegen/src/index.ts";
import contract from "../contract.ts";
import {
  HostError,
  HostFileSystem,
  HostFileSystemRpcs,
  HostHttp,
  HostLifecycle,
  HostLifecycleRpcs,
  HostPhase2Rpcs,
  HostSecureStorage,
  HostSql,
  layerCoreHostBridge,
  type SqlStatement,
  type SqlValue,
} from "../host/index.ts";
import { layerPhase3Handlers } from "../library/contract.ts";
import { CoreSqlClient } from "../library/sql-client.ts";
import { SessionRpcs } from "../session/rpcs.ts";
import { SessionScope } from "../session/session-scope.ts";
import type { DownloadPriority, OfflineEnqueueRequest, OfflinePolicy, OfflineStateSnapshot } from "./models.ts";
import { MAX_CONCURRENT_DOWNLOADS, OfflineService } from "./offline-service.ts";
import { OfflineRpcs } from "./rpcs.ts";

const login = {
  primaryServerUrl: "https://music.test/subsonic",
  username: "listener",
  password: "test password",
};
const paths = {
  cacheDir: "/cache",
  downloadsDir: "/downloads",
  tempDir: "/temp",
  databaseDir: "/database",
};
const maxInt64 = "9223372036854775807";
const defaultPolicy: OfflinePolicy = {
  maxCacheBytes: maxInt64,
  allowMeteredSmartDownloads: false,
  allowMeteredExplicitDownloads: true,
};
const missing = { exists: false, isDirectory: false, sizeBytes: "0", modifiedAtMs: null };
const hostError = new HostError({ kind: "other" });

function request(songId: string, priority: DownloadPriority = "lru"): OfflineEnqueueRequest {
  return { songId, priority, format: "flac", maxBitRate: 320, mimeType: "audio/flac" };
}

function sqliteHost(db: DatabaseSync) {
  const bindings = (params: readonly SqlValue[]) =>
    params.map((cell) => {
      switch (cell._tag) {
        case "null":
          return null;
        case "int":
          return BigInt(cell.value);
        case "blobBase64":
          return Buffer.from(cell.value, "base64");
        default:
          return cell.value;
      }
    });

  function wireCell(value: SQLOutputValue): SqlValue {
    if (value === null) return { _tag: "null" };
    if (typeof value === "string") return { _tag: "text", value };
    if (typeof value === "bigint") return { _tag: "int", value: String(value) };
    if (typeof value === "number") return { _tag: "real", value };
    return { _tag: "blobBase64", value: Buffer.from(value).toString("base64") };
  }

  let failFileWrite = false;
  function execute({ sql, params }: SqlStatement) {
    if (failFileWrite && sql.startsWith("UPDATE offline_cached_songs")) {
      failFileWrite = false;
      throw hostError;
    }
    const result = db.prepare(sql).run(...bindings(params));
    return { rowsAffected: Number(result.changes), lastInsertRowId: String(result.lastInsertRowid) };
  }

  const attempt = <A>(run: () => A) => Effect.try({
    try: run,
    catch: (error) => {
      if (error !== hostError) console.error(error);
      return hostError;
    },
  });

  const sql: HostSql["Service"] = {
    execute: (statement) => attempt(() => execute(statement)),
    query: ({ sql, params }) => attempt(() => {
      const query = db.prepare(sql);
      query.setReadBigInts(true);
      const columns = query.columns().map(({ name }) => name);
      return {
        columns,
        rows: query.all(...bindings(params)).map((row) =>
          columns.map((name) => wireCell(row[name]))),
      };
    }),
    withTransaction: (statements) => attempt(() => {
      db.exec("BEGIN");
      try {
        const results = statements.map(execute);
        db.exec("COMMIT");
        return results;
      } catch (error) {
        db.exec("ROLLBACK");
        throw error;
      }
    }),
  };

  return { sql, failNextFileWrite: () => { failFileWrite = true; } };
}

function makeHost(db: DatabaseSync) {
  return Effect.gen(function* () {
    const { sql, failNextFileWrite } = sqliteHost(db);
    const files = new Map<string, string>();
    const moves: { fromPath: string; toPath: string }[] = [];
    const secrets = new Map<string, string>();
    const started = yield* SubscriptionRef.make<readonly string[]>([]);
    const network = yield* SubscriptionRef.make({
      _tag: "networkChanged" as const,
      online: false,
      metered: false,
    });
    const active = new Map<string, { staging: string; finish: Deferred.Deferred<{ size: string; mimeType: string | null }> }>();
    const cancelledPaths: string[] = [];
    let failPublication = false;
    let drain: Deferred.Deferred<void> | undefined;
    let failCleanup = false;
    let peak = 0;
    let activeSubscriptions = 0;
    let free = maxInt64;
    const requests: URL[] = [];

    const fs: HostFileSystem["Service"] = {
      storagePaths: () => Effect.succeed(paths),
      stat: ({ path }) => Effect.sync(() => {
        const sizeBytes = files.get(path);
        return sizeBytes === undefined ? missing : { ...missing, exists: true, sizeBytes };
      }),
      exists: ({ path }) => Effect.sync(() => files.has(path)),
      delete: ({ path }) => Effect.gen(function* () {
        if (failCleanup && path.endsWith(".partial")) return yield* hostError;
        files.delete(path);
      }),
      atomicMove: (move) => Effect.gen(function* () {
        const size = files.get(move.fromPath);
        if (failPublication && move.fromPath.endsWith(".partial")) {
          failPublication = false;
          return yield* hostError;
        }
        if (size === undefined || files.has(move.toPath)) return yield* hostError;
        files.delete(move.fromPath);
        files.set(move.toPath, size);
        moves.push(move);
      }),
      freeBytes: () => Effect.sync(() => free),
      copyFile: () => Effect.fail(hostError),
    };
    const http: HostHttp["Service"] = {
      httpRequest: ({ url }) => Effect.succeed({
        status: 200,
        headers: {},
        body: JSON.stringify({ "subsonic-response": {
          status: "ok", version: "1.16.1", type: "navidrome",
          ...(url.includes("/search3.view?") && {
            searchResult3: { song: new URL(url).searchParams.get("songOffset") === "0"
              ? [{ id: "old-account", title: "Library track" }] : [] },
          }),
        } }),
      }),
      downloadToFile: ({ request, destPath }) => Stream.unwrap(Effect.gen(function* () {
        const url = new URL(request.url);
        const id = url.searchParams.get("id") ?? "";
        const finish = yield* Deferred.make<{ size: string; mimeType: string | null }>();
        requests.push(url);
        active.set(id, { staging: destPath, finish });
        files.set(destPath, "1");
        peak = Math.max(peak, active.size);
        yield* SubscriptionRef.update(started, (ids) => [...ids, id]);
        return Stream.fromEffect(Deferred.await(finish).pipe(
          Effect.map(({ size, mimeType }) => {
            files.set(destPath, size);
            return { _tag: "completed" as const, path: destPath, mimeType };
          }),
        )).pipe(Stream.ensuring(Effect.sync(() => { active.delete(id); })));
      })),
      cancelDownload: (path) => Effect.gen(function* () {
        cancelledPaths.push(path);
        if (drain) {
          yield* Deferred.await(drain);
          // A native callback may still publish after its stream was interrupted.
          files.set(path, "5");
        }
      }),
    };
    const lifecycle: HostLifecycle["Service"] = {
      events: () => Stream.unwrap(Effect.sync(() => {
        activeSubscriptions += 1;
        return SubscriptionRef.changes(network).pipe(Stream.ensuring(Effect.sync(() => {
          activeSubscriptions -= 1;
        })));
      })),
    };
    const secure: HostSecureStorage["Service"] = {
      get: (key) => Effect.sync(() => secrets.get(key) ?? null),
      set: (key, value) => Effect.sync(() => { secrets.set(key, value); }),
      delete: (key) => Effect.sync(() => { secrets.delete(key); }),
    };

    return {
      db, files, active, moves, requests, sql, fs, http, lifecycle, secure, failNextFileWrite,
      cancelledPaths,
      failNextPublication: () => { failPublication = true; },
      failCleanup: (fail: boolean) => { failCleanup = fail; },
      holdDrain: (value: Deferred.Deferred<void>) => { drain = value; },
      setFree: (bytes: string) => { free = bytes; },
      peak: () => peak,
      activeSubscriptions: () => activeSubscriptions,
      setNetwork: (online: boolean, metered = false) =>
        SubscriptionRef.set(network, { _tag: "networkChanged" as const, online, metered }),
      starts: (count: number) => waitFor(SubscriptionRef.changes(started), (ids) => ids.length >= count),
      complete: (id: string, size = "5", mimeType: string | null = "audio/flac") => Effect.suspend(() => {
        const task = active.get(id);
        if (!task) throw new Error(`Missing active download for ${id}`);
        return Deferred.succeed(task.finish, { size, mimeType });
      }),
      layer: Layer.mergeAll(
        Layer.succeed(HostFileSystem, fs),
        Layer.succeed(HostHttp, http),
        Layer.succeed(HostLifecycle, lifecycle),
        Layer.succeed(HostSecureStorage, secure),
        Layer.succeed(HostSql, sql),
      ),
    };
  });
}

type MockHost = Effect.Success<ReturnType<typeof makeHost>>;

function waitFor<A, E, R>(stream: Stream.Stream<A, E, R>, condition: (value: A) => boolean) {
  return Stream.runHead(Stream.filter(stream, condition)).pipe(Effect.map(Option.getOrThrow));
}

function status(state: OfflineStateSnapshot, songId: string) {
  return state.downloads.find((entry) => entry.songId === songId)?.status;
}

function run<A, E>(
  use: (host: MockHost) => Effect.Effect<A, E, OfflineService | SessionScope | Scope.Scope>,
) {
  return runDb((host) =>
    Effect.gen(function* () {
      const session = yield* SessionScope;
      yield* session.signIn(login);
      return yield* use(host);
    }).pipe(Effect.provide(
      OfflineService.layer.pipe(
        Layer.provideMerge(SessionScope.layer({ eraseAccountData: () => Effect.void })),
        Layer.provide(CoreSqlClient.layer),
        Layer.provide(host.layer),
      ),
    )),
  );
}

async function runDb<A, E>(use: (host: MockHost) => Effect.Effect<A, E, Scope.Scope>) {
  const db = new DatabaseSync(":memory:");
  try {
    return await Effect.runPromise(Effect.scoped(
      Effect.flatMap(makeHost(db), use).pipe(Effect.provide(TestClock.layer())),
    ));
  } finally {
    db.close();
  }
}

it("selects playing, explicit, smart, then LRU and preempts lower priority work within four slots", () =>
  run((host) => Effect.gen(function* () {
    const offline = yield* OfflineService;
    for (const entry of [
      request("old", "lru"), request("rule", "smart"), request("saved", "explicit"),
      request("current", "playing"), request("second-old", "lru"),
    ]) yield* offline.enqueue(entry);
    yield* host.setNetwork(true);
    expect(yield* host.starts(4)).toEqual(["current", "saved", "rule", "old"]);
    const oldStaging = host.active.get("old")?.staging;
    expect(oldStaging).toBeDefined();

    yield* offline.enqueue(request("next", "playing"));
    expect(yield* host.starts(5)).toEqual(["current", "saved", "rule", "old", "next"]);
    expect(host.active.has("old")).toBe(false);
    expect(host.files.has(oldStaging ?? "")).toBe(false);
    expect(status(yield* offline.getState, "old")).toBe("queued");
    expect(host.peak()).toBe(MAX_CONCURRENT_DOWNLOADS);

    yield* offline.cancel("current");
    expect((yield* host.starts(6)).at(-1)).toBe("old");
    yield* offline.cancelAll();
    expect(host.active.size).toBe(0);
    expect(host.files.size).toBe(0);
    expect((yield* offline.getState).downloads.every((entry) => entry.status === "cancelled")).toBe(true);
  })),
);

it("publishes only verified atomic moves and reconciles missing files and write failures", () =>
  run((host) => Effect.gen(function* () {
    const offline = yield* OfflineService;
    const id = "../../雪&from=url";
    yield* offline.setPolicy(defaultPolicy);
    yield* offline.enqueue(request(id, "explicit"));
    yield* host.setNetwork(true);
    yield* host.starts(1);
    const staging = host.active.get(id)?.staging;
    expect(staging).toMatch(/^\/temp\/aonsoku-offline-[0-9a-f]{32}\.partial$/);
    expect(host.requests[0].pathname).toBe("/subsonic/rest/stream.view");
    expect(Object.fromEntries(host.requests[0].searchParams)).toMatchObject({
      id, estimateContentLength: "true", format: "flac", maxBitRate: "320",
    });
    yield* host.complete(id, "9007199254740993");
    yield* waitFor(offline.watchState, (state) => status(state, id) === "completed");
    yield* TestClock.adjust(321);
    const file = yield* offline.getCachedSong(id);
    expect(file).toEqual({
      songId: id, localPath: expect.stringMatching(/^\/downloads\/aonsoku-offline-[0-9a-f]{32}\.flac$/),
      sizeBytes: "9007199254740993", mimeType: "audio/flac", lastAccessedAtMs: "321", pinned: true,
    });
    expect(host.moves).toEqual([{ fromPath: staging, toPath: file?.localPath }]);
    expect(host.files.has(staging ?? "")).toBe(false);
    host.files.delete(file?.localPath ?? "");
    expect(yield* offline.getCachedSong(id)).toBeNull();
    expect(yield* offline.getState).toMatchObject({ cachedCount: 0, totalCachedBytes: "0" });

    yield* offline.enqueue(request("empty"));
    yield* host.starts(2);
    yield* host.complete("empty", "0");
    const empty = yield* waitFor(offline.watchState, (state) => status(state, "empty") === "failed");
    expect(empty.downloads).toContainEqual(expect.objectContaining({ songId: "empty", errorKind: "storage" }));
    expect(host.moves).toHaveLength(1);

    host.failNextFileWrite();
    yield* offline.enqueue(request("write-failure"));
    yield* host.starts(3);
    yield* host.complete("write-failure");
    yield* waitFor(offline.watchState, (state) => status(state, "write-failure") === "failed");
    expect(host.files.size).toBe(0);
    expect(yield* offline.getCachedSong("write-failure")).toBeNull();
  })),
);

it("uses exact byte counts for LRU eviction and protects explicit and playing files", () =>
  run((host) => Effect.gen(function* () {
    const offline = yield* OfflineService;
    yield* host.setNetwork(true);
    yield* offline.setPolicy({ ...defaultPolicy, maxCacheBytes: "20" });
    let count = 0;
    function add(songId: string, priority: DownloadPriority, size = "5") {
      return Effect.gen(function* () {
        yield* TestClock.adjust(1);
        yield* offline.enqueue(request(songId, priority));
        yield* host.starts(++count);
        yield* host.complete(songId, size);
        return yield* waitFor(offline.watchState, (state) =>
          status(state, songId) === "completed" || status(state, songId) === "failed");
      });
    }

    yield* add("protected", "explicit", "6");
    yield* add("playing", "playing");
    yield* add("touch", "lru");
    yield* add("old", "smart");
    yield* TestClock.adjust(1);
    expect(yield* offline.getCachedSong("touch")).not.toBeNull();
    expect(yield* add("new", "lru")).toMatchObject({ cachedCount: 5, totalCachedBytes: "26" });
    yield* offline.setPolicy({ ...defaultPolicy, maxCacheBytes: "10" });
    expect(yield* offline.getCachedSong("old")).toBeNull();
    expect(yield* offline.getCachedSong("touch")).not.toBeNull();
    expect(yield* offline.getCachedSong("protected")).toMatchObject({ pinned: true });
    expect(yield* offline.getCachedSong("playing")).toMatchObject({ pinned: true });

    const failed = yield* add("oversized", "lru", "9007199254740993");
    expect(failed.downloads).toContainEqual(expect.objectContaining({
      songId: "oversized", status: "failed", errorKind: "insufficientSpace",
    }));
    expect(failed.totalCachedBytes).toBe("21");
    expect(yield* add("another-explicit", "explicit", "15"))
      .toMatchObject({ cachedCount: 5, totalCachedBytes: "36" });
    expect(yield* offline.getCachedSong("another-explicit")).toMatchObject({ pinned: true });

    yield* offline.evict("playing");
    yield* offline.setPolicy({ ...defaultPolicy, maxCacheBytes: "5" });
    expect(yield* offline.getState).toMatchObject({ cachedCount: 3, totalCachedBytes: "26" });
    yield* offline.clearCache();
    expect(host.files.size).toBe(0);
    host.setFree("0");
    yield* offline.enqueue(request("no-space", "explicit"));
    const noSpace = yield* waitFor(offline.watchState, (state) => status(state, "no-space") === "failed");
    expect(noSpace.downloads).toContainEqual(expect.objectContaining({ songId: "no-space", errorKind: "insufficientSpace" }));
    expect(noSpace.freeDiskBytes).toBe("0");
    expect(host.requests).toHaveLength(count);
  })),
);

it("retains evicted files and their queue metadata when either replacement step fails", () =>
  run((host) => Effect.gen(function* () {
    const offline = yield* OfflineService;
    yield* offline.setPolicy({ ...defaultPolicy, maxCacheBytes: "5" });
    yield* host.setNetwork(true);
    yield* offline.enqueue(request("victim", "lru"));
    yield* host.starts(1);
    yield* host.complete("victim");
    yield* waitFor(offline.watchState, (state) => status(state, "victim") === "completed");
    const file = yield* offline.getCachedSong("victim");
    if (!file) throw new Error("Missing victim");
    const attempts = [host.failNextPublication, host.failNextFileWrite];
    for (const [index, fail] of attempts.entries()) {
      const id = `replacement-${index}`;
      fail();
      yield* offline.enqueue(request(id, "lru"));
      yield* host.starts(index + 2);
      yield* host.complete(id);
      const state = yield* waitFor(offline.watchState, (state) => status(state, id) === "failed");
      expect(status(state, "victim")).toBe("completed");
      expect(yield* offline.getCachedSong("victim")).toMatchObject({ localPath: file.localPath });
      expect([...host.files.keys()]).toEqual([file.localPath]);
      expect(host.db.prepare("SELECT path FROM offline_staging_files").all()).toEqual([]);
    }
  })),
);

it("rejects error documents and caches only normalized host-verified audio MIME types", () =>
  run((host) => Effect.gen(function* () {
    const offline = yield* OfflineService;
    yield* host.setNetwork(true);
    const invalid = [null, "text/xml", "application/xml", "text/html", "application/json", "text/plain",
      "application/octet-stream"];
    for (const [index, mimeType] of invalid.entries()) {
      const id = `bad-mime-${index}`;
      yield* offline.enqueue(request(id));
      yield* host.starts(index + 1);
      yield* host.complete(id, "10", mimeType);
      yield* waitFor(offline.watchState, (state) => status(state, id) === "failed");
      expect(yield* offline.getCachedSong(id)).toBeNull();
      expect(host.files.size).toBe(0);
    }
    yield* offline.enqueue(request("actual-mime"));
    yield* host.starts(invalid.length + 1);
    yield* host.complete("actual-mime", "5", "Audio/MPEG; charset=binary");
    yield* waitFor(offline.watchState, (state) => status(state, "actual-mime") === "completed");
    expect(yield* offline.getCachedSong("actual-mime")).toMatchObject({
      mimeType: "audio/mpeg", localPath: expect.stringMatching(/\.mp3$/),
    });
  })),
);

it("holds a preempted slot until the host drains and removes a late staging write", () =>
  run((host) => Effect.gen(function* () {
    const offline = yield* OfflineService;
    yield* host.setNetwork(true);
    for (let i = 0; i < 4; i++) yield* offline.enqueue(request(`background-${i}`, "lru"));
    yield* host.starts(4);
    const drain = yield* Deferred.make<void>();
    host.holdDrain(drain);
    yield* offline.enqueue(request("urgent", "playing"));
    for (let i = 0; i < 100 && host.cancelledPaths.length === 0; i++) yield* Effect.yieldNow;
    expect(host.cancelledPaths).toHaveLength(1);
    expect(host.requests).toHaveLength(4);
    expect(host.db.prepare("SELECT path FROM offline_staging_files").all()).toHaveLength(4);
    yield* Deferred.succeed(drain, undefined);
    yield* host.starts(5);
    expect(host.active.has("urgent")).toBe(true);
    expect(host.files.has(host.cancelledPaths[0])).toBe(false);
  })),
);

it("recovers interrupted staging and rolls back an abandoned quarantine on account startup", () =>
  run((host) => Effect.gen(function* () {
    const offline = yield* OfflineService;
    const session = yield* SessionScope;
    yield* host.setNetwork(true);
    yield* offline.enqueue(request("cached", "lru"));
    yield* host.starts(1);
    yield* host.complete("cached");
    yield* waitFor(offline.watchState, (state) => status(state, "cached") === "completed");
    const file = yield* offline.getCachedSong("cached");
    if (!file) throw new Error("Missing cached file");
    yield* offline.enqueue(request("broken"));
    yield* host.starts(2);
    const staging = host.active.get("broken")?.staging;
    if (!staging) throw new Error("Missing active stage");
    host.failCleanup(true);
    yield* session.shutdown;
    expect(host.files.has(staging)).toBe(true);
    expect(host.db.prepare("SELECT path FROM offline_staging_files").all()).toEqual([{ path: staging }]);
    host.failCleanup(false);
    const quarantine = `${file.localPath}.interrupted.evict`;
    yield* host.fs.atomicMove({ fromPath: file.localPath, toPath: quarantine });
    host.db.prepare("INSERT INTO offline_staging_files VALUES (?, ?, ?, ?, 0)")
      .run(login.primaryServerUrl, login.username, quarantine, file.localPath);
    yield* host.setNetwork(false);
    yield* Effect.gen(function* () {
      const restored = yield* OfflineService;
      expect(yield* restored.getCachedSong("cached")).toMatchObject({ localPath: file.localPath });
      expect(host.files.has(staging)).toBe(false);
      expect(host.files.has(quarantine)).toBe(false);
      expect(host.db.prepare("SELECT path FROM offline_staging_files").all()).toEqual([]);
    }).pipe(Effect.provide(
      Layer.fresh(OfflineService.layer).pipe(
        Layer.provide(SessionScope.layer({ eraseAccountData: () => Effect.void })),
        Layer.provide(CoreSqlClient.layer),
        Layer.provide(host.layer),
      ),
    ));
  })),
);

it("suspends metered and offline work, honors explicit policy, and resumes from lifecycle updates", () =>
  run((host) => Effect.gen(function* () {
    const offline = yield* OfflineService;
    yield* offline.setPolicy({ ...defaultPolicy, allowMeteredExplicitDownloads: false });
    yield* offline.enqueue(request("rule", "smart"));
    yield* offline.enqueue(request("background", "lru"));
    yield* offline.enqueue(request("user", "explicit"));
    yield* offline.enqueue(request("listener", "playing"));
    yield* host.setNetwork(true);
    yield* host.starts(4);
    yield* host.setNetwork(true, true);
    yield* waitFor(offline.watchState, (state) =>
      state.metered && ["rule", "background", "user"].every((id) => status(state, id) === "pausedMetered"));
    expect([...host.active.keys()]).toEqual(["listener"]);
    expect(host.files.size).toBe(1);

    yield* offline.setPolicy(defaultPolicy);
    expect((yield* host.starts(5)).at(-1)).toBe("user");
    yield* host.setNetwork(false);
    yield* waitFor(offline.watchState, (state) =>
      !state.online && state.downloads.every((entry) => entry.status === "queued"));
    expect(host.files.size).toBe(0);

    yield* host.setNetwork(true);
    expect((yield* host.starts(9)).slice(-4)).toEqual(["listener", "user", "rule", "background"]);
    expect(host.active.size).toBe(4);
  })),
);

it("cancels downloads and watchers at sign-out and restores owed work on the same account", () =>
  run((host) => Effect.gen(function* () {
    const offline = yield* OfflineService;
    const session = yield* SessionScope;
    yield* host.setNetwork(true);
    yield* offline.enqueue(request("cancel-me", "playing"));
    yield* offline.enqueue(request("resume-me", "explicit"));
    yield* host.starts(2);
    yield* offline.cancel("cancel-me");
    expect(status(yield* offline.getState, "cancel-me")).toBe("cancelled");
    expect(host.files.size).toBe(1);

    const watched = yield* Deferred.make<void>();
    const watcher = yield* Effect.forkScoped(offline.watchState.pipe(
      Stream.runForEach(() => Effect.asVoid(Deferred.succeed(watched, undefined))),
    ));
    yield* Deferred.await(watched);
    yield* session.signOut();
    yield* Fiber.await(watcher);
    expect(host.active.size).toBe(0);
    expect(host.files.size).toBe(0);
    expect(host.activeSubscriptions()).toBe(0);
    expect(yield* Effect.result(offline.getState)).toMatchObject({
      _tag: "Failure", failure: { kind: "notSignedIn" },
    });

    yield* session.signIn(login);
    yield* offline.getState;
    expect((yield* host.starts(3)).at(-1)).toBe("resume-me");
    yield* host.complete("resume-me");
    yield* waitFor(offline.watchState, (state) => status(state, "resume-me") === "completed");
    expect(yield* offline.getCachedSong("cancel-me")).toBeNull();
  })),
);

it("validates the production contract and serves Offline RPCs over both duplex channels", () => {
  expect(() => validateContract(contract, undefined, true)).not.toThrow();
  const receivers = new Map<string, (frame: string) => void>();
  const frames: RpcFrame[] = [];
  const transport = (side: "core" | "host", peer: "core" | "host"): RpcFrameTransport => ({
    sendFrame(frame) {
      frames.push(jsonFrameSerialization.decode(frame));
      receivers.get(peer)?.(frame);
    },
    onFrame(receive) {
      receivers.set(side, receive);
      return () => { receivers.delete(side); };
    },
  });

  return runDb((mock) => Effect.gen(function* () {
    const core = yield* Layer.build(layerDuplexProtocol(transport("core", "host"), "core"));
    const host = yield* Layer.build(layerDuplexProtocol(transport("host", "core"), "host"));
    const backend = HostPhase2Rpcs.merge(HostFileSystemRpcs, HostLifecycleRpcs);
    const frontend = SessionRpcs.merge(OfflineRpcs);
    yield* Effect.forkScoped(RpcServer.make(backend).pipe(
      Effect.provide(backend.toLayer({
        "Host.httpRequest": mock.http.httpRequest,
        "Host.downloadToFile": mock.http.downloadToFile,
        "Host.cancelDownload": ({ destPath }) => mock.http.cancelDownload?.(destPath) ?? Effect.void,
        "Host.wsConnect": () => Stream.empty,
        "Host.wsSend": () => Effect.void,
        "Host.wsClose": () => Effect.void,
        "Host.secureGet": ({ key }) => mock.secure.get(key),
        "Host.secureSet": ({ key, value }) => mock.secure.set(key, value),
        "Host.secureDelete": ({ key }) => mock.secure.delete(key),
        "Host.sqlExecute": mock.sql.execute,
        "Host.sqlQuery": mock.sql.query,
        "Host.sqlTransaction": ({ statements }) => mock.sql.withTransaction(statements),
        "HostFileSystem.storagePaths": mock.fs.storagePaths,
        "HostFileSystem.stat": mock.fs.stat,
        "HostFileSystem.exists": mock.fs.exists,
        "HostFileSystem.delete": mock.fs.delete,
        "HostFileSystem.atomicMove": mock.fs.atomicMove,
        "HostFileSystem.freeBytes": mock.fs.freeBytes,
        "HostFileSystem.copyFile": mock.fs.copyFile,
        "HostLifecycle.events": mock.lifecycle.events,
      })),
      Effect.provide(host),
    ));
    yield* Effect.forkScoped(RpcServer.make(frontend).pipe(
      Effect.provide(layerPhase3Handlers({ eraseAccountData: () => Effect.void })),
      Effect.provide(layerCoreHostBridge),
      Effect.provide(core),
    ));

    const client = yield* RpcClient.make(frontend).pipe(Effect.provide(host));
    yield* client["Session.signIn"](login);
    yield* client["Offline.setPolicy"](defaultPolicy);
    expect(yield* Effect.result(client["Offline.setPolicy"]({ ...defaultPolicy, maxCacheBytes: "01" })))
      .toMatchObject({ _tag: "Failure", failure: { _tag: "OfflineError", kind: "invalidInput" } });
    expect(yield* client["Offline.enqueue"](request("duplex", "explicit"))).toMatchObject({ status: "queued" });
    yield* mock.setNetwork(true);
    yield* mock.starts(1);
    yield* mock.complete("duplex", "9007199254740993");
    yield* waitFor(client["Offline.watchState"](), (state) => status(state, "duplex") === "completed");
    expect(yield* client["Offline.getCachedSong"]({ songId: "duplex" })).toMatchObject({
      sizeBytes: "9007199254740993", localPath: expect.stringMatching(/^\/downloads\//),
    });
    expect(yield* client["Offline.getState"]()).toMatchObject({ cachedCount: 1, totalCachedBytes: "9007199254740993" });

    yield* client["Offline.enqueue"](request("interrupted"));
    yield* mock.starts(2);
    yield* client["Offline.cancel"]({ songId: "interrupted" });
    yield* client["Offline.cancelAll"]();
    expect(yield* client["Offline.getCachedSong"]({ songId: "interrupted" })).toBeNull();
    yield* client["Offline.evict"]({ songId: "duplex" });
    yield* client["Offline.enqueue"](request("old-account"));
    yield* mock.starts(3);
    yield* mock.complete("old-account");
    yield* waitFor(client["Offline.watchState"](), (state) => status(state, "old-account") === "completed");

    const abandoned = "/temp/abandoned.partial";
    mock.files.set(abandoned, "6");
    mock.db.prepare("INSERT INTO offline_staging_files VALUES (?, ?, ?, NULL, 1)")
      .run(login.primaryServerUrl, login.username, abandoned);
    yield* mock.setNetwork(false);
    yield* client["Offline.enqueue"](request("held", "explicit"));
    const moved = { ...login, primaryServerUrl: "https://moved.test" };
    expect(yield* client["Session.signIn"](moved)).toMatchObject({ _tag: "pendingSwitch" });
    yield* client["Session.resolveAccountSwitch"]({ decision: "keep" });
    for (const table of ["offline_cached_songs", "offline_download_queue", "offline_policy", "offline_staging_files"]) {
      expect(mock.db.prepare(`SELECT DISTINCT primaryServerUrl FROM ${table}`).all())
        .toEqual([{ primaryServerUrl: moved.primaryServerUrl }]);
    }
    expect(yield* client["Offline.getCachedSong"]({ songId: "old-account" })).not.toBeNull();
    const kept = yield* client["Offline.getState"]();
    expect(status(kept, "held")).toBe("queued");
    expect(kept.policy).toEqual(defaultPolicy);
    expect(mock.files.has(abandoned)).toBe(false);
    expect(yield* client["Session.signIn"]({ ...login, username: "second" }))
      .toMatchObject({ _tag: "pendingSwitch" });
    yield* client["Session.resolveAccountSwitch"]({ decision: "erase" });
    expect(yield* client["Offline.getCachedSong"]({ songId: "old-account" })).toBeNull();
    expect(yield* client["Offline.getState"]()).toMatchObject({ downloads: [], cachedCount: 0 });
    yield* client["Offline.clearCache"]();
    expect(mock.files.size).toBe(0);
    expect(mock.cancelledPaths).toContain(abandoned);
    expect(mock.db.prepare("SELECT path FROM offline_staging_files").all()).toEqual([]);
    expect(frames.some(({ c, m }) => c === 0 && m._tag === "Request" && m.tag === "Offline.enqueue"))
      .toBe(true);
    expect(frames.some(({ c, m }) => c === 1 && m._tag === "Request" && m.tag === "Host.downloadToFile"))
      .toBe(true);
    const frontendReplies = JSON.stringify(
      frames.filter(({ c, m }) => c === 0 && m._tag !== "Request"),
    );
    expect(frontendReplies).not.toContain("40n50kuPl4y3r");
    expect(frontendReplies).not.toContain(login.password);
  }));
});
