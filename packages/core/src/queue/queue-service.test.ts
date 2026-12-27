import {
  layerDuplexProtocol,
  type RpcFrameTransport,
} from "@aonsoku/core-protocol";
import { Context, Effect, Layer, Queue, Stream } from "effect";
import { RpcClient, RpcGroup, RpcServer } from "effect/rpc";
import { describe, expect, it } from "vitest";
import { DesktopQueueEngine } from "../../../../electron/main/native/audio/queue-engine";
import { validateContract } from "../../../rpc-codegen/src/index.ts";
import type { QueueSong } from "./models.ts";
import { QueueEngine, upcomingEntries } from "./queue-engine.ts";
import { QueueService } from "./queue-service.ts";
import { QueueRpcHandlers, QueueRpcs } from "./rpcs.ts";
import {
  getMaxShuffleHistory,
  getMaxShuffleStartHistory,
  pickRandomStartIndex,
  pushToHistory,
  shuffleWithGapAvoidance,
} from "./shuffle-engine.ts";

function song(id: string) {
  return {
    id,
    title: `Title ${id}`,
    artist: "Artist",
    album: "Album",
    duration: 100,
    streamUrl: `https://server.example/rest/stream?id=${id}`,
  } satisfies QueueSong;
}

const ids = (songs: readonly QueueSong[]) => songs.map((item) => item.id);
const tracks = (...songIds: string[]) => songIds.map(song);

function context(...songIds: string[]): QueueEngine {
  const engine = new QueueEngine(() => 0);
  engine.setContextQueue({ songs: tracks(...songIds), currentIndex: 0 });
  return engine;
}

describe("QueueEngine", () => {
  it("starts at the clamped selection, rotating it for repeat all, and keeps the source", () => {
    const engine = new QueueEngine();
    const sourceId = { _tag: "album", id: "album-1" } as const;
    const songs = [
      song("1"),
      { ...song("2"), cachedFileUri: "file:///tmp/track.mp3" },
    ];
    const result = engine.setContextQueue({
      songs,
      currentIndex: 99,
      sourceId,
      sourceName: "First album",
      autoplay: false,
      startTime: 12,
      repeatMode: "all",
    });

    expect(result.state.contextQueue).toEqual({
      songs: [songs[1], songs[0]],
      currentIndex: 0,
      sourceId,
      sourceName: "First album",
    });
    expect(result.state.originalContextSongs).toEqual(songs);
    expect(result.state.loopState).toBe("all");
    expect(result.action).toEqual({
      _tag: "loadSong",
      song: songs[1],
      autoplay: false,
      startTime: 12,
    });
    expect(result.events).toEqual([]);
  });

  it("starts an empty queue paused in the user tier and inserts Next behind its head", () => {
    const engine = new QueueEngine();
    engine.setLoopState("all");
    expect(engine.addToUserQueue([], "next").action).toBeNull();

    const added = engine.addToUserQueue(tracks("A", "B"), "last");
    expect(added.action).toEqual({
      _tag: "loadSong",
      song: song("A"),
      autoplay: false,
    });
    expect(added.state).toMatchObject({
      contextQueue: { songs: [], sourceId: null },
      loopState: "all",
      isInUserQueue: true,
      currentSongId: "A",
      isRestored: false,
    });
    expect(added.events).toEqual([
      { _tag: "queueContentsChanged", reason: "queue-edit" },
    ]);

    engine.addToUserQueue(tracks("C", "D"), "next");
    engine.addToUserQueue(tracks("E"), "last");
    expect(ids(engine.state.userQueue)).toEqual(["A", "C", "D", "B", "E"]);
    expect(ids(added.state.userQueue)).toEqual(["A", "B"]);
  });

  it("selects context and user occurrences and preserves playback intent", () => {
    const engine = context("1", "2", "3");
    engine.addToUserQueue(tracks("A", "B"), "last");
    engine.addToUserQueue(tracks("C"), "next");
    expect(ids(engine.state.userQueue)).toEqual(["C", "A", "B"]);

    const selected = engine.playAtIndex({
      tier: "user",
      index: 1,
      startTime: 9,
    });
    expect(selected.action).toEqual({
      _tag: "loadSong",
      song: song("A"),
      startTime: 9,
    });
    expect(selected.events).toEqual([
      {
        _tag: "queueStateChanged",
        currentIndex: 0,
        songId: "A",
        reason: "skip",
        isInUserQueue: true,
      },
      { _tag: "queueContentsChanged", reason: "queue-edit" },
    ]);
    expect(ids(engine.state.userQueue)).toEqual(["A", "B"]);
    expect(ids(engine.state.playedUserQueueHistory)).toEqual(["C"]);
    expect(engine.playAtIndex({ tier: "user", index: 0 }).action).toBeNull();

    const switched = engine.playAtIndex({ tier: "context", index: 2 });
    expect(switched.action).toEqual({ _tag: "loadSong", song: song("3") });
    expect(switched.state.isInUserQueue).toBe(false);
    expect(ids(switched.state.userQueue)).toEqual(["A", "B"]);
    expect(engine.playAtIndex({ index: 99 }).state).toBe(switched.state);
  });

  it("edits both tiers while protecting the current occurrence during reorder", () => {
    const engine = context("1", "2", "1");
    engine.playAtIndex({ index: 2 });
    engine.reorderContextQueue(2, 1);
    engine.reorderContextQueue(0, 2);
    expect(engine.state.contextQueue.currentIndex).toBe(0);
    expect(ids(engine.state.contextQueue.songs)).toEqual(["1", "2", "1"]);

    const updated = engine.updateContextQueue(tracks("1", "3"), 0);
    expect(updated.action).toBeNull();
    expect(updated.events).toEqual([
      { _tag: "queueContentsChanged", reason: "queue-edit" },
    ]);
    expect(engine.updateContextQueue(tracks("1", "3"), 1).action).toEqual({
      _tag: "loadSong",
      song: song("3"),
    });

    engine.addToUserQueue(tracks("A", "B", "C"), "last");
    engine.next();
    expect(engine.reorderUserQueue(1, 0).events).toEqual([]);
    engine.reorderUserQueue(2, 1);
    expect(ids(engine.state.userQueue)).toEqual(["A", "C", "B"]);
    engine.removeFromUserQueue([1, 1, 99]);
    expect(ids(engine.state.userQueue)).toEqual(["A", "B"]);
  });

  it("consumes user songs and walks back through history at the three-second boundary", () => {
    const engine = context("1", "2");
    engine.addToUserQueue(tracks("A", "B"), "last");
    expect(engine.next().state.currentSongId).toBe("A");
    const consumed = engine.next();
    expect(consumed.state.currentSongId).toBe("B");
    expect(consumed.events).toContainEqual({
      _tag: "queueContentsChanged",
      reason: "user-queue-consumed",
    });
    expect(engine.next().state.currentSongId).toBe("2");
    expect(ids(engine.state.playedUserQueueHistory)).toEqual(["A", "B"]);

    expect(engine.previous(3.01).action).toEqual({
      _tag: "seekToStart",
      song: song("2"),
    });
    expect(engine.previous(3).state.currentSongId).toBe("B");
    expect(engine.state.contextQueue.currentIndex).toBe(0);
    expect(engine.previous(2).state.currentSongId).toBe("A");
    expect(engine.previous(0).state.currentSongId).toBe("1");
    expect(engine.previous(0).action).toEqual({
      _tag: "seekToStart",
      song: song("1"),
    });
  });

  it("advances or exhausts with loop off and wraps with loop all", () => {
    const engine = context("1", "2");
    expect(engine.onTrackEnded().state.currentSongId).toBe("2");
    expect(engine.onTrackEnded().action).toEqual({ _tag: "exhausted" });
    engine.setLoopState("all");
    expect(engine.onTrackEnded().state.currentSongId).toBe("1");

    const userOnly = new QueueEngine();
    userOnly.setLoopState("all");
    userOnly.addToUserQueue(tracks("A"), "next");
    const exhausted = userOnly.onTrackEnded();
    expect(exhausted.action).toEqual({ _tag: "exhausted" });
    expect(exhausted.state.currentSongId).toBeNull();
  });

  it("starts at the selection, appends the played order for repeat all and rebuilds on repeat changes", () => {
    const engine = new QueueEngine(() => 0);
    engine.setContextQueue({ songs: tracks("1", "2", "3"), currentIndex: 1 });
    expect(ids(engine.state.contextQueue.songs)).toEqual(["2", "3"]);
    expect(engine.previous().action).toEqual({
      _tag: "seekToStart",
      song: song("2"),
    });

    engine.setLoopState("all");
    expect(ids(engine.state.contextQueue.songs)).toEqual(["2", "3", "1"]);
    engine.next();
    engine.next();
    expect(ids(engine.state.contextQueue.songs)).toEqual([
      "2",
      "3",
      "1",
      "2",
      "3",
      "1",
    ]);
    expect(engine.peekNextDeterministic()?.id).toBe("2");
    engine.next();
    expect(engine.previous().state.currentSongId).toBe("1");

    engine.setLoopState("off");
    expect(ids(engine.state.contextQueue.songs)).toEqual(["1", "2", "3"]);
    expect(ids(engine.state.originalContextSongs)).toEqual(["1", "2", "3"]);
  });

  it("keeps the playing song when unshuffling inside a repeat-all copy", () => {
    const engine = new QueueEngine(() => 0);
    engine.setContextQueue({
      songs: tracks("1", "2", "3"),
      currentIndex: 0,
      repeatMode: "all",
    });
    engine.setShuffle(true);
    for (let ended = 0; ended < 4; ended++) engine.onTrackEnded();
    const playing = engine.state.currentSongId;
    expect(engine.state.contextQueue.currentIndex).toBeGreaterThanOrEqual(3);

    const result = engine.setShuffle(false);
    expect(result.action).toBeNull();
    expect(result.state.currentSongId).toBe(playing);
  });

  it("repeats the context song after draining the user tier in loop one", () => {
    const engine = context("1", "2", "3");
    engine.playAtIndex({ index: 1 });
    engine.setLoopState("one");
    expect(engine.onTrackEnded().action).toEqual({
      _tag: "seekToStart",
      song: song("2"),
    });

    engine.addToUserQueue(tracks("A", "B"), "last");
    expect(engine.onTrackEnded().state.currentSongId).toBe("A");
    expect(engine.onTrackEnded().state.currentSongId).toBe("B");
    expect(engine.onTrackEnded().state.currentSongId).toBe("2");
    expect(engine.state.isInUserQueue).toBe(false);
    expect(ids(engine.state.playedUserQueueHistory)).toEqual(["A", "B"]);
    expect(engine.next().state.currentSongId).toBe("3");
  });

  it("shuffles the tail once and restores context and surviving pending user order", () => {
    const engine = context("1", "2", "3", "4");
    engine.addToUserQueue(tracks("A", "B", "C", "D"), "last");
    engine.next();

    const shuffled = engine.setShuffle(true);
    expect(ids(shuffled.state.contextQueue.songs)).toEqual([
      "1",
      "3",
      "4",
      "2",
    ]);
    expect(ids(shuffled.state.originalContextSongs)).toEqual([
      "1",
      "2",
      "3",
      "4",
    ]);
    expect(ids(shuffled.state.userQueue)).toEqual(["A", "C", "D", "B"]);
    expect(shuffled.state.shuffleStartHistory).toEqual(["A"]);
    expect(engine.setShuffle(true).state).toBe(shuffled.state);

    engine.next();
    engine.removeFromUserQueue([1]);
    engine.addToUserQueue(tracks("E"), "next");
    engine.addToUserQueue(tracks("F"), "last");

    const unshuffled = engine.setShuffle(false);
    expect(unshuffled.state.currentSongId).toBe("C");
    expect(ids(unshuffled.state.contextQueue.songs)).toEqual([
      "1",
      "2",
      "3",
      "4",
    ]);
    expect(ids(unshuffled.state.userQueue)).toEqual(["C", "E", "B", "F"]);
    expect(ids(unshuffled.state.originalContextSongs)).toEqual([
      "1",
      "2",
      "3",
      "4",
    ]);
    expect(unshuffled.state.shuffleHistory).toEqual([]);
    expect(unshuffled.events).toEqual([
      { _tag: "queueContentsChanged", reason: "unshuffle" },
    ]);
  });

  it("marks pre-shuffled context and continues from the same song in source order on unshuffle", () => {
    const engine = context("3", "1", "2");
    engine.markAsShuffled(tracks("1", "2", "3"));
    expect(ids(engine.state.contextQueue.songs)).toEqual(["3", "1", "2"]);
    expect(ids(engine.state.originalContextSongs)).toEqual(["1", "2", "3"]);
    expect(engine.state.shuffleStartHistory).toEqual(["3"]);
    engine.setShuffle(false);
    expect(ids(engine.state.contextQueue.songs)).toEqual(["3"]);
    expect(engine.state.contextQueue.currentIndex).toBe(0);
    expect(engine.state.currentSongId).toBe("3");
  });

  it("keeps added context songs and the active duplicate occurrence when unshuffling", () => {
    const engine = new QueueEngine(() => 0);
    const [head, first, removed, addition] = tracks("A", "B", "B", "C");
    const second = { ...first, title: "Second occurrence" };
    engine.setContextQueue({
      songs: [head, first, second, removed],
      currentIndex: 0,
    });
    engine.setShuffle(true);
    expect(engine.state.contextQueue.songs).toEqual([
      head,
      second,
      removed,
      first,
    ]);

    engine.updateContextQueue([second, addition, first, head], 0);
    const refreshed = { ...second, title: "Updated second occurrence" };
    engine.updateContextQueue([refreshed, addition, first, head], 0);
    expect(engine.state.originalContextSongs).toEqual([
      head,
      first,
      refreshed,
      addition,
    ]);

    const result = engine.setShuffle(false);
    expect(result.state.contextQueue.songs).toEqual([refreshed, addition]);
    expect(result.state.contextQueue.currentIndex).toBe(0);
    expect(engine.currentSong).toBe(refreshed);
    expect(result.action).toBeNull();
  });

  it("exhausts after the last manual song ends at the final context song", () => {
    const engine = context("1", "2");
    engine.playAtIndex({ index: 1 });
    engine.addToUserQueue(tracks("A", "B"), "last");
    expect(engine.onTrackEnded().state.currentSongId).toBe("A");
    expect(engine.onTrackEnded().state.currentSongId).toBe("B");
    expect(engine.peekNextDeterministic()).toBeNull();

    const result = engine.onTrackEnded();
    expect(result.action).toEqual({ _tag: "exhausted" });
    expect(result.events).toEqual([
      { _tag: "queueContentsChanged", reason: "user-queue-consumed" },
    ]);
    expect(result.state).toMatchObject({
      contextQueue: { currentIndex: 1 },
      isInUserQueue: false,
      userQueue: [],
      playedUserQueueHistory: tracks("A", "B"),
    });
  });

  it("peeks without changing state for repeat-one, user songs and context wraps", () => {
    const engine = context("1", "2");
    const initial = engine.state;
    expect(engine.peekNextDeterministic()?.id).toBe("2");
    expect(engine.state).toBe(initial);

    engine.setLoopState("one");
    expect(engine.peekNextDeterministic()).toBeNull();
    engine.addToUserQueue(tracks("A", "B"), "last");
    expect(engine.peekNextDeterministic()?.id).toBe("A");
    engine.onTrackEnded();
    expect(engine.peekNextDeterministic()?.id).toBe("B");
    engine.onTrackEnded();
    expect(engine.peekNextDeterministic()?.id).toBe("1");
    engine.onTrackEnded();

    engine.playAtIndex({ index: 1 });
    engine.setLoopState("all");
    expect(engine.peekNextDeterministic()?.id).toBe("1");
    engine.setShuffle(true);
    expect(engine.peekNextDeterministic()?.id).toBe("1");
    expect(engine.state.currentSongId).toBe("2");
  });

  it("lists upcoming entries in playing order, addressable by playAtIndex", () => {
    const engine = context("1", "2", "3");
    const upcoming = () =>
      upcomingEntries(engine.state).map(
        ({ song, index, tier }) => `${tier}:${index}:${song.id}`,
      );
    engine.addToUserQueue(tracks("A", "B"), "last");
    expect(upcoming()).toEqual([
      "user:0:A",
      "user:1:B",
      "context:1:2",
      "context:2:3",
    ]);

    engine.next();
    expect(upcoming()).toEqual(["user:1:B", "context:1:2", "context:2:3"]);

    // A context song passes over the waiting user songs without losing them.
    engine.playAtIndex({ index: 1 });
    expect(engine.state.currentSongId).toBe("2");
    expect(upcoming()).toEqual(["user:0:A", "user:1:B", "context:2:3"]);

    engine.clear();
    engine.setContextQueue({ songs: tracks("1", "2", "3"), currentIndex: 1 });
    expect(upcoming()).toEqual(["context:1:3"]);
    engine.setLoopState("all");
    expect(upcoming()).toEqual(["context:1:3", "context:2:1", "context:0:2"]);
  });

  it("asks for replacement confirmation only when a manual occurrence remains pending", () => {
    const engine = context("1");
    expect(engine.needsReplacementConfirmation()).toBe(false);
    engine.addToUserQueue(tracks("A"), "last");
    expect(engine.needsReplacementConfirmation()).toBe(true);
    engine.next();
    expect(engine.needsReplacementConfirmation()).toBe(false);
    engine.addToUserQueue(tracks("A"), "next");
    expect(engine.needsReplacementConfirmation()).toBe(true);
    engine.removeFromUserQueue([1]);
    expect(engine.needsReplacementConfirmation()).toBe(false);
  });

  it("round-trips handoff data and clears restored state", () => {
    const source = new QueueEngine(() => 0);
    source.setContextQueue({
      songs: tracks("1", "2", "3"),
      currentIndex: 0,
      sourceId: { _tag: "artist", id: "artist-1" },
      sourceName: "Artist",
      repeatMode: "one",
    });
    source.addToUserQueue(tracks("A", "B", "C", "D"), "next");
    source.setShuffle(true);
    source.next();
    source.next();

    const handoff = source.exportHandoffState();
    const target = new QueueEngine();
    const restored = target.restoreState(handoff);
    expect(restored.action).toBeNull();
    expect(restored.state).toEqual({ ...source.state, isRestored: true });
    expect(target.exportHandoffState()).toEqual(handoff);
    expect(target.needsReplacementConfirmation()).toBe(true);
    expect(target.peekNextDeterministic()).toEqual(
      source.peekNextDeterministic(),
    );

    expect(target.clear().state).toEqual(new QueueEngine().state);
    expect(source.exportHandoffState()).toEqual(handoff);
  });
});

it("avoids recent tracks in recency order and bounds both shuffle histories", () => {
  const random = () => 0;
  const songs = tracks("A", "B", "C", "D", "E");
  expect(ids(shuffleWithGapAvoidance(songs, ["D", "A", "D"], random))).toEqual([
    "C",
    "E",
    "B",
    "A",
    "D",
  ]);
  expect(ids(songs)).toEqual(["A", "B", "C", "D", "E"]);
  expect(
    pickRandomStartIndex(
      songs.length,
      ["A", "B"],
      (index) => songs[index].id,
      random,
    ),
  ).toBe(2);
  expect(
    pickRandomStartIndex(
      songs.length,
      ids(songs),
      (index) => songs[index].id,
      random,
    ),
  ).toBe(0);

  const history = Array.from({ length: 240 }, (_, index) => String(index));
  expect(pushToHistory(history, "238", getMaxShuffleHistory(2))).toHaveLength(
    20,
  );
  expect(pushToHistory(history, "238", getMaxShuffleHistory(101))).toHaveLength(
    50,
  );
  const maxHistory = pushToHistory(history, "238", getMaxShuffleHistory(1_000));
  expect(maxHistory).toHaveLength(200);
  expect(maxHistory.at(-1)).toBe("238");
  expect(maxHistory.filter((id) => id === "238")).toHaveLength(1);
  expect(
    pushToHistory(history, "238", getMaxShuffleStartHistory(2)),
  ).toHaveLength(10);
  expect(
    pushToHistory(history, "238", getMaxShuffleStartHistory(101)),
  ).toHaveLength(25);
  expect(
    pushToHistory(history, "238", getMaxShuffleStartHistory(1_000)),
  ).toHaveLength(50);
});

it("accepts every Queue RPC schema in the code generator whitelist", () => {
  const contract = validateContract(
    { core: QueueRpcs, host: RpcGroup.make() },
    "Queue",
  );
  expect(contract.core.groups[0].rpcs).toHaveLength(QueueRpcs.requests.size);
  expect(
    contract.core.groups[0].rpcs.find(({ tag }) => tag === "Queue.watchState")
      ?.stream,
  ).toBe(true);
});

it("preserves distinct Electron snapshots through state restore and queue transitions", async () => {
  const first = { timestamp: new Date(0), field: undefined, value: 10n };
  const second = { timestamp: new Date(1), field: undefined, value: 20n };
  const engine = new DesktopQueueEngine();
  await engine.setContextQueue({
    songs: [
      { ...song("1"), song: first },
      { ...song("1"), song: second },
    ],
    currentIndex: 0,
  });
  engine.addToUserQueue([{ ...song("1"), song: second }], "last");

  const restored = new DesktopQueueEngine();
  restored.restoreState(
    engine.getFullState({
      currentTime: 0,
      duration: 100,
      isPlaying: false,
    }),
  );
  expect(restored.contextSongs.map((entry) => entry.song)).toEqual([
    first,
    second,
  ]);
  expect(restored.currentSong?.song).toBe(first);
  await restored.skipToNext();
  expect(restored.currentSong?.song).toBe(second);
  expect(restored.currentSong?.song).toHaveProperty("field", undefined);
  await restored.skipToNext();
  expect(restored.playedUserQueueHistory[0].song).toBe(second);
});

it("keeps the latest snapshot for a stalled watcher and replays it to new watchers", async () => {
  await Effect.runPromise(
    Effect.scoped(
      Effect.gen(function* () {
        const queue = yield* QueueService;
        const pull = yield* Stream.toPull(queue.watchState);
        expect(yield* pull).toEqual([yield* queue.getState]);

        yield* queue.setLoopState("all");
        yield* queue.setLoopState("one");
        const latest = yield* queue.setContextQueue({
          songs: tracks("1", "2"),
          currentIndex: 1,
        });

        expect(yield* pull).toEqual([latest.state]);
        const replay = yield* Stream.toPull(queue.watchState);
        expect(yield* replay).toEqual([latest.state]);
      }),
    ).pipe(Effect.provide(QueueService.layer())),
  );
});

it("serves queue actions, typed errors and replayed state over the duplex RPC transport", async () => {
  const receivers = new Map<string, (frame: string) => void>();
  function transport(side: string, peer: string): RpcFrameTransport {
    return {
      sendFrame: (frame) => receivers.get(peer)?.(frame),
      onFrame(handler) {
        receivers.set(side, handler);
        return () => {
          receivers.delete(side);
        };
      },
    };
  }

  await Effect.runPromise(
    Effect.scoped(
      Effect.gen(function* () {
        const core = yield* Layer.build(
          layerDuplexProtocol(transport("core", "host"), "core"),
        );
        const host = yield* Layer.build(
          layerDuplexProtocol(transport("host", "core"), "host"),
        );
        const handlers = QueueRpcHandlers.pipe(
          Layer.provide(
            QueueService.layer(() => {
              throw new Error("RNG unavailable");
            }),
          ),
        );
        yield* RpcServer.make(QueueRpcs).pipe(
          Effect.provideService(
            RpcServer.Protocol,
            Context.get(core, RpcServer.Protocol),
          ),
          Effect.provide(handlers),
          Effect.forkScoped,
        );
        const rpc = yield* RpcClient.make(QueueRpcs).pipe(
          Effect.provideService(
            RpcClient.Protocol,
            Context.get(host, RpcClient.Protocol),
          ),
        );

        const updates = yield* rpc["Queue.watchState"](undefined, {
          asQueue: true,
        });
        expect((yield* Queue.take(updates)).currentSongId).toBeNull();

        const songs = tracks("1", "2", "3");
        const started = yield* rpc["Queue.setContextQueue"]({
          songs,
          currentIndex: 0,
          sourceId: { _tag: "playlist", id: "playlist-1" },
          autoplay: false,
        });
        expect(started.action).toEqual({
          _tag: "loadSong",
          song: songs[0],
          autoplay: false,
        });
        expect(yield* Queue.take(updates)).toEqual(started.state);

        const failed = yield* rpc["Queue.setShuffle"]({ active: true }).pipe(
          Effect.flip,
        );
        expect(failed).toMatchObject({
          _tag: "QueueError",
          message: "RNG unavailable",
        });
        expect(yield* rpc["Queue.getState"]()).toEqual(started.state);

        const queued = yield* rpc["Queue.addToUserQueue"]({
          songs: [{ ...song("A"), coverArtId: null, extraJson: '{"track":1}' }],
          position: "next",
        });
        expect(yield* Queue.take(updates)).toEqual(queued.state);
        expect(yield* rpc["Queue.needsReplacementConfirmation"]()).toBe(true);
        expect(yield* rpc["Queue.peekNextDeterministic"]()).toEqual(
          queued.state.userQueue[0],
        );

        const advanced = yield* rpc["Queue.next"]({});
        expect(advanced.action).toEqual({
          _tag: "loadSong",
          song: queued.state.userQueue[0],
        });
        expect(yield* Queue.take(updates)).toEqual(advanced.state);

        const protectedHead = yield* rpc["Queue.removeFromUserQueue"]({
          indices: [0],
        });
        expect(protectedHead).toEqual({
          state: advanced.state,
          action: null,
          events: [],
        });
        yield* rpc["Queue.addToUserQueue"]({
          songs: tracks("B"),
          position: "last",
        });
        const removed = yield* rpc["Queue.removeFromUserQueue"]({
          indices: [0, 1],
        });
        expect(removed.state).toEqual(advanced.state);
        expect(removed.events).toEqual([
          { _tag: "queueContentsChanged", reason: "queue-edit" },
        ]);

        const replayed = yield* rpc["Queue.watchState"]().pipe(
          Stream.take(1),
          Stream.runCollect,
        );
        expect(replayed).toEqual([advanced.state]);
        const snapshot = yield* rpc["Queue.exportHandoffState"]();
        yield* rpc["Queue.clear"]();
        const restored = yield* rpc["Queue.restoreState"]({ state: snapshot });
        expect(restored.state).toEqual({ ...advanced.state, isRestored: true });
      }),
    ),
  );
  expect(receivers.size).toBe(0);
});
