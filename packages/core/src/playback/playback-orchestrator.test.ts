import { DatabaseSync, type SQLOutputValue } from "node:sqlite";
import {
  jsonFrameSerialization, layerDuplexProtocol, type RpcFrame, type RpcFrameTransport,
} from "@aonsoku/core-protocol";
import {
  Deferred, Effect, Fiber, Layer, PubSub, type Scope, Stream, SubscriptionRef,
} from "effect";
import { RpcClient, RpcServer } from "effect/rpc";
import { TestClock } from "effect/testing";
import { expect, it } from "vitest";
import { validateContract } from "../../../rpc-codegen/src/index.ts";
import contract from "../contract.ts";
import {
  HostAudioPlayer, type HostAudioLoadRequest, type HostAudioPlayerEvent, type HostAudioSource,
  HostCoreRpcs, HostError, HostFileSystem, HostHttp, HostLifecycle, type HostLifecycleEvent,
  type HostNowPlayingInfo, HostSecureStorage, HostSql, HostSystemMedia, type HostSystemMediaCommand,
  layerCoreHostBridge, type SqlStatement, type SqlValue,
} from "../host/index.ts";
import { layerPhase3PlaybackHandlers } from "../library/contract.ts";
import { CoreSqlClient } from "../library/sql-client.ts";
import { OfflineService } from "../offline/index.ts";
import type { QueueSong } from "../queue/models.ts";
import { QueueService } from "../queue/queue-service.ts";
import { QueueRpcs } from "../queue/rpcs.ts";
import { SessionError } from "../session/models.ts";
import { SessionRpcs } from "../session/rpcs.ts";
import { SessionScope } from "../session/session-scope.ts";
import { erasePlaybackAccount } from "./persistence.ts";
import { PlaybackOrchestrator } from "./playback-orchestrator.ts";
import { calculateReplayGain } from "./replay-gain.ts";
import { PlaybackRpcs } from "./rpcs.ts";

const login = {
  primaryServerUrl: "https://music.test/subsonic",
  fallbackUrl: "https://fallback.test/subsonic",
  username: "listener",
  password: "private-password",
};
const missing = { exists: false, isDirectory: false, sizeBytes: "0", modifiedAtMs: null };
const unimplemented = new HostError({ kind: "other" });
const anchor = {
  baseTimeSec: 20,
  anchorMonotonicMs: "9223372036854775807",
  rate: 1,
  outputLatencyMs: 42,
  isPlaying: true,
};

function song(id: string, duration = 100): QueueSong {
  return {
    id, title: id, artist: "Artist", album: "Album", duration,
    streamUrl: `https://ignored.test/${id}?p=private-password`,
    cachedFileUri: "/wrong-account/cache",
    extraJson: '{"token":"private-metadata"}',
  };
}

function sqliteHost(db: DatabaseSync): HostSql["Service"] {
  const bindings = (params: readonly SqlValue[]) => params.map((item) => {
    switch (item._tag) {
      case "null": return null;
      case "int": return BigInt(item.value);
      case "blobBase64": return Buffer.from(item.value, "base64");
      default: return item.value;
    }
  });
  function cell(value: SQLOutputValue): SqlValue {
    if (value === null) return { _tag: "null" };
    if (typeof value === "bigint") return { _tag: "int", value: String(value) };
    if (typeof value === "number") return { _tag: "real", value };
    if (typeof value === "string") return { _tag: "text", value };
    return { _tag: "blobBase64", value: Buffer.from(value).toString("base64") };
  }
  function execute({ sql, params }: SqlStatement) {
    expect(sql).not.toMatch(/ON CONFLICT/i);
    const result = db.prepare(sql).run(...bindings(params));
    return { rowsAffected: Number(result.changes), lastInsertRowId: String(result.lastInsertRowid) };
  }
  const attempt = <A>(run: () => A) => Effect.try({
    try: run,
    catch: (error) => { throw error; },
  });
  return {
    execute: (request) => attempt(() => execute(request)),
    query: ({ sql, params }) => attempt(() => {
      const query = db.prepare(sql);
      query.setReadBigInts(true);
      const columns = query.columns().map(({ name }) => name);
      return { columns, rows: query.all(...bindings(params)).map((row) =>
        columns.map((column) => cell(row[column])),
      ) };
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
}

const makeHost = (db: DatabaseSync) => Effect.gen(function* () {
  const audio = yield* PubSub.unbounded<HostAudioPlayerEvent>();
  const commands = yield* PubSub.unbounded<HostSystemMediaCommand>();
  const system = yield* PubSub.unbounded<HostLifecycleEvent>();
  const network = yield* SubscriptionRef.make<HostLifecycleEvent>({
    _tag: "networkChanged", online: false, metered: false,
  });
  const files = new Set<string>();
  const loads: HostAudioLoadRequest[] = [];
  const preloads: HostAudioSource[] = [];
  const gains: number[] = [];
  const seeks: number[] = [];
  const media: HostNowPlayingInfo[] = [];
  const actions: string[] = [];
  const requests: { url: URL; idempotent?: boolean }[] = [];
  const secrets = new Map<string, string>();
  let failScrobbles = false;
  let activeSubscriptions = 0;
  let blockSubmission: Deferred.Deferred<void> | undefined;
  const withSubscription = <A>(stream: Stream.Stream<A>) => Stream.suspend(() => {
    activeSubscriptions++;
    return stream.pipe(Stream.ensuring(Effect.sync(() => { activeSubscriptions--; })));
  });
  const status = (status: "playing" | "paused") => PubSub.publish(audio, {
    _tag: "stateChanged", status, durationSec: null,
  }).pipe(Effect.asVoid);
  const player: HostAudioPlayer["Service"] = {
    load: (request) => Effect.sync(() => { loads.push(request); }).pipe(
      Effect.andThen(status(request.autoplay ? "playing" : "paused")),
    ),
    preloadNext: (source) => Effect.sync(() => { preloads.push(source); }),
    play: () => Effect.sync(() => { actions.push("play"); }).pipe(Effect.andThen(status("playing"))),
    pause: () => Effect.sync(() => { actions.push("pause"); }).pipe(Effect.andThen(status("paused"))),
    stop: () => Effect.sync(() => { actions.push("stop"); }),
    setGain: ({ linearGain }) => Effect.sync(() => { gains.push(linearGain); }),
    seek: ({ positionSec }) => Effect.sync(() => { seeks.push(positionSec); }),
    events: () => withSubscription(Stream.fromPubSub(audio)),
  };
  const systemMedia: HostSystemMedia["Service"] = {
    publishNowPlaying: (info) => Effect.sync(() => { media.push(info); }),
    clear: () => Effect.sync(() => { actions.push("clear"); }),
    commands: () => withSubscription(Stream.fromPubSub(commands)),
  };
  const lifecycle: HostLifecycle["Service"] = {
    events: () => withSubscription(Stream.merge(SubscriptionRef.changes(network), Stream.fromPubSub(system))),
  };
  const fs: HostFileSystem["Service"] = {
    storagePaths: () => Effect.succeed({
      cacheDir: "/cache", downloadsDir: "/downloads", tempDir: "/temp", databaseDir: "/db",
    }),
    stat: ({ path }) => Effect.succeed(files.has(path) ? { ...missing, exists: true, sizeBytes: "32" } : missing),
    exists: ({ path }) => Effect.sync(() => files.has(path)),
    delete: ({ path }) => Effect.sync(() => { files.delete(path); }),
    atomicMove: () => Effect.fail(unimplemented),
    copyFile: () => Effect.fail(unimplemented),
    freeBytes: () => Effect.succeed("4000000000"),
  };
  const http: HostHttp["Service"] = {
    httpRequest: ({ url: rawUrl, idempotent }) => Effect.gen(function* () {
      const url = new URL(rawUrl);
      requests.push({ url, idempotent });
      if (url.searchParams.get("submission") === "true") {
        if (blockSubmission) yield* Deferred.await(blockSubmission);
        if (failScrobbles) return yield* new HostError({ kind: "timeout" });
      }
      return { status: 200, headers: {}, body: '{"subsonic-response":{"status":"ok","version":"1.16.1","type":"navidrome"}}' };
    }),
    downloadToFile: () => Stream.fail(unimplemented),
  };
  const secure: HostSecureStorage["Service"] = {
    get: (key) => Effect.sync(() => secrets.get(key) ?? null),
    set: (key, value) => Effect.sync(() => { secrets.set(key, value); }),
    delete: (key) => Effect.sync(() => { secrets.delete(key); }),
  };
  const sql = sqliteHost(db);

  return {
    db, player, systemMedia, lifecycle, fs, http, secure, sql,
    loads, preloads, gains, seeks, media, actions,
    subscriptions: () => activeSubscriptions,
    audio: (event: HostAudioPlayerEvent) => PubSub.publish(audio, event),
    command: (command: HostSystemMediaCommand) => PubSub.publish(commands, command),
    lifecycleEvent: (event: HostLifecycleEvent) => PubSub.publish(system, event),
    network: (online: boolean) => SubscriptionRef.set(network, { _tag: "networkChanged", online, metered: false }),
    failScrobbles: (fail: boolean) => { failScrobbles = fail; },
    blockSubmission: (block: Deferred.Deferred<void>) => { blockSubmission = block; },
    scrobbles: (submission: boolean) => requests.filter(({ url }) =>
      url.searchParams.get("submission") === String(submission),
    ),
    cache: (id: string, exists = true) => {
      const path = `/cache/${id}.flac`;
      if (exists) files.add(path);
      db.exec(`CREATE TABLE IF NOT EXISTS offline_cached_songs (
        primaryServerUrl TEXT NOT NULL, username TEXT NOT NULL, songId TEXT NOT NULL,
        localPath TEXT NOT NULL, sizeBytes INTEGER NOT NULL, mimeType TEXT NOT NULL,
        lastAccessedAtMs INTEGER NOT NULL, pinned INTEGER NOT NULL,
        PRIMARY KEY (primaryServerUrl, username, songId)
      )`);
      db.prepare("INSERT INTO offline_cached_songs VALUES (?, ?, ?, ?, ?, ?, ?, ?)")
        .run(login.primaryServerUrl, login.username, id, path, 32, "audio/flac", 0, 0);
    },
    layer: Layer.mergeAll(
      Layer.succeed(HostAudioPlayer, player),
      Layer.succeed(HostSystemMedia, systemMedia),
      Layer.succeed(HostFileSystem, fs),
      Layer.succeed(HostHttp, http),
      Layer.succeed(HostLifecycle, lifecycle),
      Layer.succeed(HostSecureStorage, secure),
      Layer.succeed(HostSql, sql),
    ),
  };
});

type MockHost = Effect.Success<ReturnType<typeof makeHost>>;

async function runDb<A, E>(test: (host: MockHost) => Effect.Effect<A, E, Scope.Scope>) {
  const db = new DatabaseSync(":memory:");
  try {
    return await Effect.runPromise(Effect.scoped(
      Effect.flatMap(makeHost(db), test).pipe(Effect.provide(TestClock.layer())),
    ));
  } finally {
    db.close();
  }
}

function run<A, E>(test: (host: MockHost) => Effect.Effect<A, E, Scope.Scope | QueueService | PlaybackOrchestrator | SessionScope>) {
  return runDb((host) => {
    const session = SessionScope.layer({
      eraseAccountData: (owner) => erasePlaybackAccount(owner).pipe(
        Effect.provide(CoreSqlClient.layer),
        Effect.provideService(HostSql, host.sql),
        Effect.mapError(() => new SessionError({ kind: "accountDataEraseFailed" })),
      ),
    });
    return Effect.gen(function* () {
      yield* (yield* SessionScope).signIn(login);
      return yield* test(host);
    }).pipe(Effect.provide(
      PlaybackOrchestrator.layer.pipe(
        Layer.provide(OfflineService.layer),
        Layer.provideMerge(QueueService.layer()),
        Layer.provideMerge(session),
        Layer.provide(CoreSqlClient.layer),
        Layer.provide(host.layer),
      ),
    ));
  });
}

function until(check: () => boolean) {
  return Effect.gen(function* () {
    for (let attempt = 0; attempt < 100 && !check(); attempt++) yield* Effect.yieldNow;
    expect(check()).toBe(true);
  });
}

it("calculates ReplayGain by mode, applies the peak cap and handles non-finite tags", () => {
  const settings = { mode: "track", preAmpDb: 2, defaultGainDb: -6 } as const;
  const tags = { trackGain: -8, albumGain: 2, trackPeak: 0, albumPeak: 2 };
  expect(calculateReplayGain({ ...settings, mode: "off" }, tags)).toBe(1);
  expect(calculateReplayGain(settings, tags)).toBeCloseTo(10 ** (-6 / 20));
  expect(calculateReplayGain({ ...settings, mode: "album" }, tags)).toBe(0.5);
  expect(calculateReplayGain(settings, { trackGain: Number.NaN, trackPeak: Infinity }))
    .toBeCloseTo(10 ** (-4 / 20));
  expect(calculateReplayGain({ ...settings, preAmpDb: Infinity, defaultGainDb: -Infinity }, null))
    .toBeCloseTo(10 ** (-6 / 20));
});

it("resolves cached files first, refreshes the preload on queue edits and applies gain", () => run((host) =>
  Effect.gen(function* () {
    const queue = yield* QueueService;
    const playback = yield* PlaybackOrchestrator;
    host.cache("first");
    host.cache("second", false);
    host.cache("manual");
    const first = { ...song("first"), replayGain: { trackGain: 3, trackPeak: 2 } };
    yield* queue.setContextQueue({ songs: [first, song("second")], currentIndex: 0 });
    yield* playback.setVolume(0.8);
    yield* playback.setReplayGainConfig({ mode: "track", preAmpDb: 0, defaultGainDb: -6 });
    yield* playback.play();
    yield* until(() => host.preloads.length === 1);
    expect(host.loads[0].source).toMatchObject({ urlOrPath: "/cache/first.flac", mimeType: "audio/flac" });
    expect(host.preloads[0].urlOrPath).toMatch(/^https:\/\/music\.test\/subsonic\/rest\/stream\.view/);
    expect(new URL(host.preloads[0].urlOrPath).searchParams.get("id")).toBe("second");
    expect(host.gains.at(-1)).toBeCloseTo(0.4);
    expect(yield* playback.getState).toMatchObject({ sourceMode: "localFile", effectiveGain: 0.4 });

    yield* queue.addToUserQueue([song("manual")], "next");
    yield* until(() => host.preloads.at(-1)?.songId === "manual");
    expect(host.preloads.at(-1)?.urlOrPath).toBe("/cache/manual.flac");
    yield* host.audio({ _tag: "ended" });
    yield* until(() => host.loads.at(-1)?.source.songId === "manual");
    yield* until(() => host.media.at(-1)?.isPlaying === true);
    yield* host.audio({ _tag: "ended" });
    yield* until(() => host.loads.at(-1)?.source.songId === "second");
    expect(yield* playback.getState).toMatchObject({ sourceMode: "remoteStream" });
  }),
));

it("counts playing time only, flushes 50 percent and four-minute scrobbles, and retries online", () => run((host) =>
  Effect.gen(function* () {
    const queue = yield* QueueService;
    const playback = yield* PlaybackOrchestrator;
    yield* TestClock.setTime(1_800_000_000_000);
    yield* playback.getState;
    yield* host.network(true);
    host.failScrobbles(true);
    yield* queue.setContextQueue({
      songs: [song("short", 100), song("long", 800), song("under", 100)], currentIndex: 0,
    });
    yield* playback.play();
    yield* until(() => host.scrobbles(false).length === 1);
    yield* TestClock.adjust(25_000);
    yield* playback.pause;
    yield* TestClock.adjust(90_000);
    yield* playback.play();
    yield* until(() => host.media.at(-1)?.isPlaying === true);
    yield* TestClock.adjust(25_000);
    yield* playback.next;
    yield* until(() => host.scrobbles(true).length === 1 && host.scrobbles(false).length === 2);
    expect(host.scrobbles(true)[0]).toMatchObject({ idempotent: false });
    expect(host.scrobbles(true)[0].url.hostname).toBe("music.test");
    expect(host.scrobbles(true)[0].url.searchParams.get("time")).toBe("1800000000000");
    expect(host.db.prepare("SELECT songId FROM playback_scrobble_queue").all()).toEqual([{ songId: "short" }]);

    yield* host.network(false);
    yield* host.audio({ _tag: "buffering", isBuffering: true, bufferedSec: 0 });
    yield* until(() => host.media.at(-1)?.isPlaying === false);
    yield* TestClock.adjust(240_000);
    yield* host.audio({ _tag: "stateChanged", status: "playing", durationSec: 800 });
    yield* until(() => host.media.at(-1)?.isPlaying === true);
    yield* TestClock.adjust(240_000);
    yield* playback.next;
    yield* until(() => host.scrobbles(false).length === 3);
    expect(host.db.prepare("SELECT songId FROM playback_scrobble_queue ORDER BY rowid").all())
      .toEqual([{ songId: "short" }, { songId: "long" }]);

    yield* TestClock.adjust(49_999);
    yield* playback.stop;
    host.failScrobbles(false);
    yield* host.network(true);
    yield* until(() => host.scrobbles(true).length === 3);
    expect(host.scrobbles(true).map(({ url }) => url.searchParams.get("id"))).toEqual(["short", "short", "long"]);
    expect(host.db.prepare("SELECT songId FROM playback_scrobble_queue").all()).toEqual([]);
  }),
));

it("advances repeat-one and repeat-all and honors end-of-track and duration sleep timers", () => run((host) =>
  Effect.gen(function* () {
    const queue = yield* QueueService;
    const playback = yield* PlaybackOrchestrator;
    yield* queue.setContextQueue({ songs: [song("a"), song("b")], currentIndex: 0, repeatMode: "one" });
    yield* playback.play();
    yield* until(() => host.media.at(-1)?.isPlaying === true);
    yield* host.audio({ _tag: "ended" });
    yield* until(() => host.seeks.includes(0) && host.media.at(-1)?.isPlaying === true);
    expect(host.loads).toHaveLength(1);

    yield* playback.setSleepTimer({ _tag: "endOfTrack" });
    yield* host.audio({ _tag: "ended" });
    yield* until(() => host.actions.includes("pause"));
    expect(yield* playback.getState).toMatchObject({ status: "ended", sleepTimer: { _tag: "inactive" } });
    expect(host.loads).toHaveLength(1);

    yield* queue.setLoopState("all");
    yield* playback.playAtIndex({ index: 1, startTime: 5 });
    expect(host.loads.at(-1)).toMatchObject({ startTimeSec: 5, source: { songId: "b" }, autoplay: true });
    yield* host.audio({ _tag: "ended" });
    yield* until(() => host.loads.length === 3);
    expect(host.loads.at(-1)?.source.songId).toBe("a");

    yield* playback.setSleepTimer({ _tag: "duration", durationMs: 5_000 });
    expect(yield* playback.getState).toMatchObject({ sleepTimer: { _tag: "duration", endsAtMs: "5000" } });
    yield* TestClock.adjust(4_999);
    expect(yield* playback.getState).toMatchObject({ status: "playing" });
    yield* TestClock.adjust(1);
    expect(yield* playback.getState).toMatchObject({ status: "paused", sleepTimer: { _tag: "inactive" } });
    yield* playback.play();
    yield* playback.setSleepTimer({ _tag: "duration", durationMs: 50 });
    yield* playback.clearSleepTimer;
    yield* TestClock.adjust(50);
    expect(yield* playback.getState).toMatchObject({ status: "playing", sleepTimer: { _tag: "inactive" } });
  }),
));

it("handles media commands, interruptions, network stalls, power transitions and clock anchors", () => run((host) =>
  Effect.gen(function* () {
    const queue = yield* QueueService;
    const playback = yield* PlaybackOrchestrator;
    yield* queue.setContextQueue({ songs: [song("a"), song("b")], currentIndex: 0 });
    yield* playback.play();
    yield* host.command({ _tag: "togglePlayPause" });
    yield* until(() => host.actions.includes("pause"));
    yield* host.command({ _tag: "togglePlayPause" });
    yield* until(() => host.actions.includes("play"));
    yield* host.command({ _tag: "next" });
    yield* until(() => host.loads.at(-1)?.source.songId === "b");
    yield* host.command({ _tag: "seek", positionSec: 12 });
    yield* until(() => host.seeks.includes(12));
    yield* host.audio({ _tag: "clockAnchor", anchor });
    yield* until(() => host.media.at(-1)?.positionSec === 20);
    expect(yield* playback.getState).toMatchObject({ clockAnchor: anchor });
    yield* host.audio({ _tag: "clockAnchor", anchor: { ...anchor, anchorMonotonicMs: "01", baseTimeSec: 0 } });

    yield* host.lifecycleEvent({ _tag: "audioInterruption", phase: "began", shouldResume: false });
    yield* until(() => host.media.at(-1)?.isPlaying === false);
    expect(yield* playback.getState).toMatchObject({ status: "paused", positionSec: 20, clockAnchor: null });
    yield* host.lifecycleEvent({ _tag: "audioInterruption", phase: "ended", shouldResume: true });
    yield* until(() => host.media.at(-1)?.isPlaying === true);
    yield* host.lifecycleEvent({ _tag: "audioRouteChanged", outputUnavailable: true });
    yield* until(() => host.media.at(-1)?.isPlaying === false);
    yield* host.network(true);
    expect(host.loads).toHaveLength(2);

    yield* playback.play();
    yield* host.audio({ _tag: "buffering", isBuffering: true, bufferedSec: 24 });
    yield* until(() => host.media.at(-1)?.isPlaying === false);
    yield* host.network(false);
    yield* host.network(true);
    yield* until(() => host.loads.length === 3);
    expect(host.loads.at(-1)?.startTimeSec).toBe(20);

    yield* host.lifecycleEvent({ _tag: "power", event: "sleep" });
    yield* until(() => host.media.at(-1)?.isPlaying === false);
    yield* host.lifecycleEvent({ _tag: "power", event: "wake" });
    yield* until(() => host.loads.length === 4);
    expect(host.loads.at(-1)).toMatchObject({ startTimeSec: 20, autoplay: true });
  }),
));

it("exports and applies handoff state and restores a credential-free debounced record after sign-out", () => run((host) =>
  Effect.gen(function* () {
    const queue = yield* QueueService;
    const playback = yield* PlaybackOrchestrator;
    const session = yield* SessionScope;
    const a = song("a");
    const b = song("b");
    yield* queue.setContextQueue({
      songs: [a, b], currentIndex: 0, sourceId: { _tag: "album", id: "source:1" }, sourceName: "Source",
    });
    yield* queue.addToUserQueue([song("manual")], "next");
    yield* playback.play();
    yield* until(() => host.scrobbles(false).length === 1);
    yield* host.audio({ _tag: "clockAnchor", anchor });
    yield* until(() => host.media.at(-1)?.positionSec === 20);
    yield* TestClock.adjust(10_000);
    const snapshot = yield* playback.exportHandoffSnapshot;
    expect(snapshot).toMatchObject({
      songId: "a", contextQueue: ["a", "b"], sourceId: "album:source:1",
      userQueue: ["manual"], progressSeconds: 30, accumulatedPlaySeconds: 10,
      nowPlayingSent: true, scrobbleSent: false,
    });
    if (!snapshot) throw new Error("Missing handoff snapshot");
    yield* playback.applyHandoffSnapshot({
      ...snapshot, songId: "manual", userQueue: ["manual"], inUserQueue: true,
      progressSeconds: 40, isPlaying: false, volume: 0.6, historyWritten: true,
      scrobbleSent: true, logicalPlaybackSessionId: "remote-episode",
    }, [a, b, song("manual")]);
    expect(yield* playback.exportHandoffSnapshot).toMatchObject({
      logicalPlaybackSessionId: "remote-episode", scrobbleSent: true, historyWritten: true,
    });
    expect(yield* Effect.result(playback.applyHandoffSnapshot(snapshot, [a])))
      .toMatchObject({ _tag: "Failure", failure: { kind: "invalidInput" } });

    yield* playback.seek(41);
    yield* TestClock.adjust(250);
    yield* playback.seek(42);
    yield* TestClock.adjust(499);
    const stored = () => (host.db.prepare("SELECT recordJson FROM playback_persisted_state").get()?.recordJson as string);
    expect(JSON.parse(stored()).positionSec).not.toBe(42);
    yield* TestClock.adjust(1);
    expect(JSON.parse(stored()).positionSec).toBe(42);
    expect(stored()).not.toMatch(/private-|wrong-account|ignored.test/);
    expect(JSON.parse(stored()).savedAtMs).toMatch(/^\d+$/);

    const watched = yield* Deferred.make<void>();
    const watcher = yield* Effect.forkScoped(Stream.runForEach(playback.watchState, () =>
      Effect.asVoid(Deferred.succeed(watched, undefined))));
    yield* Deferred.await(watched);
    yield* playback.play();
    yield* until(() => host.media.at(-1)?.isPlaying === true);
    yield* playback.setSleepTimer({ _tag: "duration", durationMs: 5000 });
    yield* session.signOut();
    yield* Fiber.await(watcher);
    expect(host.subscriptions()).toBe(0);
    expect(host.actions.slice(-2)).toEqual(["stop", "clear"]);
    expect(yield* queue.getState).toMatchObject({ currentSongId: null });
    expect(yield* playback.getState).toMatchObject({ status: "idle" });
    const pauses = host.actions.filter((action) => action === "pause").length;
    yield* TestClock.adjust(6000);
    expect(host.actions.filter((action) => action === "pause")).toHaveLength(pauses);

    yield* session.signIn(login);
    expect(yield* playback.restorePersistedState).toMatchObject({ status: "paused", positionSec: 42, volume: 0.6 });
    expect(host.loads.at(-1)).toMatchObject({ autoplay: false, startTimeSec: 42, source: { songId: "manual" } });
    expect(yield* queue.getState).toMatchObject({
      isInUserQueue: true, contextQueue: { sourceId: { _tag: "album", id: "source:1" } },
    });
    expect(host.scrobbles(false)).toHaveLength(1);
  }),
));

it("keeps owed submissions across teardown and erases both playback tables before admitting another account", () => run((host) =>
  Effect.gen(function* () {
    const queue = yield* QueueService;
    const playback = yield* PlaybackOrchestrator;
    const session = yield* SessionScope;
    yield* playback.getState;
    yield* host.network(true);
    host.blockSubmission(yield* Deferred.make<void>());
    yield* queue.setContextQueue({ songs: [song("owned", 2)], currentIndex: 0 });
    yield* playback.play();
    yield* until(() => host.media.at(-1)?.isPlaying === true);
    yield* TestClock.adjust(1000);
    yield* playback.stop;
    yield* until(() => host.scrobbles(true).length === 1);
    expect(host.db.prepare("SELECT username FROM playback_scrobble_queue").all()).toEqual([{ username: "listener" }]);

    const switched = yield* session.signIn({ ...login, username: "other" });
    expect(switched).toMatchObject({ _tag: "pendingSwitch" });
    expect(host.subscriptions()).toBe(0);
    yield* session.resolveAccountSwitch("erase");
    expect(host.db.prepare("SELECT username FROM playback_scrobble_queue").all()).toEqual([]);
    expect(host.db.prepare("SELECT username FROM playback_persisted_state").all()).toEqual([]);
    expect(yield* playback.restorePersistedState).toMatchObject({ status: "idle", currentSong: null });
  }),
));

it("validates the combined contract and round-trips Playback RPCs and native events over duplex frames", () => {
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
    const frontend = SessionRpcs.merge(QueueRpcs, PlaybackRpcs);
    yield* Effect.forkScoped(RpcServer.make(HostCoreRpcs).pipe(
      Effect.provide(HostCoreRpcs.toLayer({
        "Host.httpRequest": mock.http.httpRequest,
        "Host.downloadToFile": mock.http.downloadToFile,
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
        "HostAudioPlayer.load": mock.player.load,
        "HostAudioPlayer.preloadNext": mock.player.preloadNext,
        "HostAudioPlayer.play": mock.player.play,
        "HostAudioPlayer.pause": mock.player.pause,
        "HostAudioPlayer.seek": mock.player.seek,
        "HostAudioPlayer.stop": mock.player.stop,
        "HostAudioPlayer.setGain": mock.player.setGain,
        "HostAudioPlayer.events": mock.player.events,
        "HostSystemMedia.publishNowPlaying": mock.systemMedia.publishNowPlaying,
        "HostSystemMedia.clear": mock.systemMedia.clear,
        "HostSystemMedia.commands": mock.systemMedia.commands,
        "HostLifecycle.events": mock.lifecycle.events,
      })),
      Effect.provide(host),
    ));
    yield* Effect.forkScoped(RpcServer.make(frontend).pipe(
      Effect.provide(layerPhase3PlaybackHandlers({ eraseAccountData: () => Effect.void })),
      Effect.provide(layerCoreHostBridge),
      Effect.provide(core),
    ));

    const client = yield* RpcClient.make(frontend).pipe(Effect.provide(host));
    yield* client["Session.signIn"](login);
    yield* client["Queue.setContextQueue"]({ songs: [song("duplex")], currentIndex: 0 });
    yield* client["Playback.play"]({});
    yield* until(() => mock.media.at(-1)?.isPlaying === true);
    yield* mock.audio({ _tag: "clockAnchor", anchor });
    const result = yield* Stream.runHead(client["Playback.watchState"]().pipe(
      Stream.filter((state) => state.clockAnchor?.anchorMonotonicMs === anchor.anchorMonotonicMs),
    ));
    expect(result).toMatchObject({ _tag: "Some", value: {
      currentSong: { id: "duplex" }, status: "playing", clockAnchor: anchor,
    } });
    expect(yield* Effect.result(client["Playback.setSleepTimer"]({ timer: {
      _tag: "duration", durationMs: 0,
    } }))).toMatchObject({ _tag: "Failure", failure: { _tag: "PlaybackError", kind: "invalidInput" } });
    expect(frames.map((frame) => frame.c)).toEqual(expect.arrayContaining([0, 1]));

    yield* TestClock.adjust(500);
    expect(mock.db.prepare("SELECT username FROM playback_persisted_state").all())
      .toEqual([{ username: "listener" }]);
    expect(yield* client["Session.signIn"]({ ...login, username: "other" }))
      .toMatchObject({ _tag: "pendingSwitch" });
    yield* client["Session.resolveAccountSwitch"]({ decision: "erase" });
    expect(mock.db.prepare("SELECT username FROM playback_persisted_state").all()).toEqual([]);
  }));
});
