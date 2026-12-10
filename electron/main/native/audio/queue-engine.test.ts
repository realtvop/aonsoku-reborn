import type { NativeQueueSong } from "@aonsoku/audio-contract";
import { beforeEach, describe, expect, it, vi } from "vitest";
import {
  DesktopQueueEngine,
  type DesktopQueueEngineDelegate,
} from "./queue-engine";

describe("DesktopQueueEngine", () => {
  let engine: DesktopQueueEngine;
  let delegate: DesktopQueueEngineDelegate;

  beforeEach(() => {
    engine = new DesktopQueueEngine({ random: () => 0 });
    delegate = {
      queueEngineLoadSong: vi.fn(),
      queueEngineDidAdvanceTo: vi.fn(),
      queueEngineDidChangeContents: vi.fn(),
      queueEngineDidExhaustQueue: vi.fn(),
      queueEngineSeekToStart: vi.fn(),
    };
    engine.delegate = delegate;
  });

  it("sets a context queue and exports NativeFullState", async () => {
    const songs = [song("1"), song("2")];

    await engine.setContextQueue({
      songs,
      currentIndex: 99,
      autoplay: false,
      startTime: 12,
      sourceId: { type: "album", id: "album-1" },
      sourceName: "Album One",
      repeatMode: "all",
    });

    expect(engine.currentIndex).toBe(1);
    expect(engine.currentSong?.id).toBe("2");
    expect(delegate.queueEngineLoadSong).toHaveBeenCalledWith(
      engine,
      expect.objectContaining({ id: "2" }),
      false,
      12,
    );
    expect(engine.getFullState(fullStateOptions())).toEqual({
      contextQueue: {
        songs,
        currentIndex: 1,
        sourceId: { type: "album", id: "album-1" },
        sourceName: "Album One",
      },
      userQueue: [],
      originalContextSongs: [],
      originalUserSongs: [],
      shuffleHistory: [],
      shuffleStartHistory: [],
      playedUserQueueHistory: [],
      isInUserQueue: false,
      isShuffleActive: false,
      loopState: "all",
      isPlaying: true,
      currentTime: 5,
      duration: 100,
      currentSongId: "2",
      isRestored: false,
    });
  });

  it("restores an exported queue as a cold-start native state", async () => {
    await engine.setContextQueue({
      songs: [song("1"), song("2")],
      currentIndex: 1,
      repeatMode: "all",
    });
    engine.addToUserQueue([song("A")], "last");
    engine.restoreState(engine.getFullState(fullStateOptions()));

    expect(engine.currentSong?.id).toBe("2");
    expect(engine.userQueue.map((item) => item.id)).toEqual(["A"]);
    expect(engine.isRestored).toBe(true);
    expect(engine.getFullState(fullStateOptions()).loopState).toBe("all");
  });

  it("forwards queued songs with cachedFileUri to the load delegate unchanged", async () => {
    const cached = { ...song("1"), cachedFileUri: "file:///tmp/cached.mp3" };

    await engine.setContextQueue({
      songs: [cached, song("2")],
      currentIndex: 0,
      autoplay: true,
    });

    expect(delegate.queueEngineLoadSong).toHaveBeenCalledWith(
      engine,
      expect.objectContaining({
        id: "1",
        cachedFileUri: "file:///tmp/cached.mp3",
        streamUrl: "https://server/rest/stream?id=1",
      }),
      true,
      undefined,
    );
  });

  it("round-trips distinct renderer snapshots for duplicate song IDs", async () => {
    const first = { ...song("1"), song: { id: "1", custom: ["first"] } };
    const second = { ...song("1"), song: { id: "1", custom: ["second"] } };
    await engine.setContextQueue({ songs: [first, second], currentIndex: 0 });
    engine.addToUserQueue([second], "last");

    const restored = new DesktopQueueEngine();
    restored.delegate = delegate;
    restored.restoreState(engine.getFullState(fullStateOptions()));
    expect(restored.contextSongs).toEqual([first, second]);
    expect(restored.userQueue).toEqual([second]);

    await restored.skipToNext();
    expect(delegate.queueEngineLoadSong).toHaveBeenLastCalledWith(
      restored,
      second,
      undefined,
      undefined,
    );
    await restored.skipToNext();
    expect(restored.playedUserQueueHistory).toEqual([second]);
  });

  it("queues manual songs without loading until advance, and drains silently", async () => {
    engine.addToUserQueue([song("A")], "last");
    expect(engine.currentSong).toBeNull();
    expect(engine.isInUserQueue).toBe(false);
    expect(delegate.queueEngineLoadSong).not.toHaveBeenCalled();

    await engine.skipToNext();
    expect(engine.currentSong?.id).toBe("A");
    await engine.skipToNext();
    expect(engine.currentSong).toBeNull();
    expect(delegate.queueEngineDidChangeContents).toHaveBeenCalledTimes(1);
    expect(delegate.queueEngineDidExhaustQueue).not.toHaveBeenCalled();
  });

  it("updates context queue contents or advances when the current song changes", async () => {
    await engine.setContextQueue({
      songs: [song("1"), song("2")],
      currentIndex: 0,
    });
    vi.mocked(delegate.queueEngineLoadSong).mockClear();

    await engine.updateContextQueue([song("1"), song("2"), song("3")], 0);

    expect(delegate.queueEngineDidChangeContents).toHaveBeenCalledWith(
      engine,
      "queue-edit",
    );
    expect(delegate.queueEngineLoadSong).not.toHaveBeenCalled();

    await engine.updateContextQueue([song("1"), song("3")], 1);

    expect(delegate.queueEngineLoadSong).toHaveBeenCalledWith(
      engine,
      expect.objectContaining({ id: "3" }),
    );
    expect(delegate.queueEngineDidAdvanceTo).toHaveBeenCalledWith(
      engine,
      1,
      "3",
      "skip",
    );
  });

  it("plays inserted user queue songs before resuming context queue", async () => {
    await engine.setContextQueue({
      songs: [song("1"), song("2")],
      currentIndex: 0,
    });
    engine.addToUserQueue([song("A"), song("B")], "next");

    await engine.skipToNext();
    expect(engine.isInUserQueue).toBe(true);
    expect(engine.currentSong?.id).toBe("A");
    expect(engine.userQueue.map((item) => item.id)).toEqual(["A", "B"]);

    await engine.skipToNext();
    expect(engine.isInUserQueue).toBe(true);
    expect(engine.currentSong?.id).toBe("B");
    expect(engine.userQueue.map((item) => item.id)).toEqual(["B"]);
    expect(engine.playedUserQueueHistory.map((item) => item.id)).toEqual(["A"]);

    await engine.skipToNext();
    expect(engine.isInUserQueue).toBe(false);
    expect(engine.currentSong?.id).toBe("2");
    expect(engine.userQueue).toEqual([]);
    expect(engine.playedUserQueueHistory.map((item) => item.id)).toEqual([
      "A",
      "B",
    ]);
  });

  it("walks backward through played user queue history", async () => {
    await engine.setContextQueue({
      songs: [song("1"), song("2")],
      currentIndex: 0,
    });
    engine.addToUserQueue([song("A")], "last");
    await engine.skipToNext();
    await engine.skipToNext();

    expect(engine.currentSong?.id).toBe("2");

    await engine.skipToPrevious(0);

    expect(engine.isInUserQueue).toBe(true);
    expect(engine.currentIndex).toBe(0);
    expect(engine.currentSong?.id).toBe("A");
    expect(engine.userQueue.map((item) => item.id)).toEqual(["A"]);
    expect(delegate.queueEngineDidAdvanceTo).toHaveBeenLastCalledWith(
      engine,
      0,
      "A",
      "previous",
    );
  });

  it("seeks to start on previous when playback is past the threshold", async () => {
    await engine.setContextQueue({
      songs: [song("1"), song("2")],
      currentIndex: 1,
    });

    await engine.skipToPrevious(4);

    expect(engine.currentIndex).toBe(1);
    expect(delegate.queueEngineSeekToStart).toHaveBeenCalledWith(
      engine,
      expect.objectContaining({ id: "2" }),
    );
  });

  it("resumes the same context song after playing the user queue in repeat one", async () => {
    await engine.setContextQueue({
      songs: [song("1"), song("2"), song("3")],
      currentIndex: 1,
    });
    engine.setLoopState("one");

    await engine.handleEnded();

    expect(delegate.queueEngineSeekToStart).toHaveBeenCalledWith(
      engine,
      expect.objectContaining({ id: "2" }),
    );

    engine.addToUserQueue([song("A"), song("B")], "last");
    await engine.handleEnded();

    expect(engine.isInUserQueue).toBe(true);
    expect(engine.currentSong?.id).toBe("A");
    await engine.handleEnded();
    expect(engine.currentSong?.id).toBe("B");
    await engine.handleEnded();

    expect(engine.currentSong?.id).toBe("2");
    expect(engine.currentIndex).toBe(1);
    expect(engine.isInUserQueue).toBe(false);
    expect(engine.userQueue).toEqual([]);
    expect(engine.playedUserQueueHistory.map((item) => item.id)).toEqual([
      "A",
      "B",
    ]);
    expect(delegate.queueEngineDidAdvanceTo).toHaveBeenLastCalledWith(
      engine,
      1,
      "2",
      "ended",
    );
  });

  it("appends the played order with repeat all and exhausts without it", async () => {
    await engine.setContextQueue({
      songs: [song("1"), song("2")],
      currentIndex: 1,
    });
    engine.setLoopState("all");
    await engine.handleEnded();

    expect(engine.contextSongs.map(({ id }) => id)).toEqual([
      "1",
      "2",
      "1",
      "2",
    ]);
    expect(engine.currentIndex).toBe(2);
    expect(engine.currentSong?.id).toBe("1");

    engine.setLoopState("off");
    engine.currentIndex = engine.contextSongs.length - 1;
    await engine.handleEnded();

    expect(delegate.queueEngineDidExhaustQueue).toHaveBeenCalledWith(engine);
  });

  it("keeps the playing song when unshuffling inside a repeat-all copy", async () => {
    const source = ["a", "b", "c", "d", "e"].map(song);
    await engine.setContextQueue({
      songs: ["c", "e", "a", "d", "b"].map(song),
      currentIndex: 0,
      repeatMode: "all",
    });
    engine.markAsShuffled(source);
    for (let ended = 0; ended < 7; ended++) await engine.handleEnded();
    expect(engine.currentIndex).toBe(7);
    expect(engine.currentSong?.id).toBe("a");

    engine.setShuffleActive(false);
    expect(engine.contextSongs.map(({ id }) => id)).toEqual([
      "a",
      "b",
      "c",
      "d",
      "e",
    ]);
    expect(engine.currentSong?.id).toBe("a");

    vi.mocked(delegate.queueEngineLoadSong).mockClear();
    await engine.updateContextQueue(source, 0);
    expect(delegate.queueEngineLoadSong).not.toHaveBeenCalled();
  });

  it("reorders and clears queue contents", async () => {
    await engine.setContextQueue({
      songs: [song("1"), song("2"), song("3")],
      currentIndex: 0,
    });

    engine.reorderContextQueue(0, 2);
    expect(engine.contextSongs.map((item) => item.id)).toEqual(["2", "3", "1"]);
    expect(engine.currentIndex).toBe(0);

    engine.addToUserQueue([song("A"), song("B")], "last");
    engine.removeFromUserQueue([0, 99]);
    expect(engine.userQueue.map((item) => item.id)).toEqual(["B"]);

    engine.clearUserQueue();
    expect(engine.userQueue).toEqual([]);
    expect(engine.playedUserQueueHistory).toEqual([]);
  });

  it("shuffles upcoming context songs and restores original order", async () => {
    const songs = [song("1"), song("2"), song("3"), song("4")];
    await engine.setContextQueue({
      songs,
      currentIndex: 1,
    });
    engine.addToUserQueue([song("A"), song("B")], "last");

    engine.setShuffleActive(true);

    expect(engine.isShuffleActive).toBe(true);
    expect(engine.originalContextSongs.map((item) => item.id)).toEqual([
      "1",
      "2",
      "3",
      "4",
    ]);
    expect(engine.contextSongs.slice(0, 2).map((item) => item.id)).toEqual([
      "1",
      "2",
    ]);
    expect(
      engine.contextSongs
        .slice(2)
        .map((item) => item.id)
        .sort(),
    ).toEqual(["3", "4"]);
    expect(engine.shuffleStartHistory).toEqual(["2"]);
    expect(delegate.queueEngineDidChangeContents).toHaveBeenLastCalledWith(
      engine,
      "shuffle",
    );

    engine.setShuffleActive(false);

    expect(engine.isShuffleActive).toBe(false);
    expect(engine.currentIndex).toBe(1);
    expect(engine.contextSongs).toEqual(songs);
    expect(engine.userQueue.map((item) => item.id)).toEqual(["A", "B"]);
    expect(engine.shuffleHistory).toEqual([]);
    expect(delegate.queueEngineDidChangeContents).toHaveBeenLastCalledWith(
      engine,
      "unshuffle",
    );
  });

  it("marks an already shuffled queue without changing the current order", async () => {
    await engine.setContextQueue({
      songs: [song("2"), song("1")],
      currentIndex: 0,
    });

    engine.markAsShuffled([song("1"), song("2")]);

    expect(engine.isShuffleActive).toBe(true);
    expect(engine.contextSongs.map((item) => item.id)).toEqual(["2", "1"]);
    expect(engine.originalContextSongs.map((item) => item.id)).toEqual([
      "1",
      "2",
    ]);
  });
});

function song(id: string): NativeQueueSong {
  return {
    id,
    title: `Title ${id}`,
    artist: "Artist",
    album: "Album",
    duration: 100,
    coverArtId: `cover-${id}`,
    streamUrl: `https://server/rest/stream?id=${id}`,
  };
}

function fullStateOptions() {
  return {
    currentTime: 5,
    duration: 100,
    isPlaying: true,
  };
}
