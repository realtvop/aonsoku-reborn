import type {
  NativeAudioEvents,
  NativeFullState,
  NativeQueueSong,
  NativeQueueSourceId,
  NativeSetContextQueueOptions,
  NativeShuffleSkipOptions,
} from "@aonsoku/audio-contract";
import {
  type HandoffQueueState,
  makeShuffleSkip,
  QueueEngine,
  type QueueMutationResult,
  type QueueSong,
  type UpcomingQueueEntry,
  upcomingEntries,
} from "@aonsoku/core/queue";
import { nativeLogger } from "../debug/native-logger";

export type DesktopQueueAdvanceReason =
  NativeAudioEvents["queueStateChanged"]["reason"];

export type DesktopQueueContentsReason =
  NativeAudioEvents["queueContentsChanged"]["reason"];

export interface DesktopQueueEngineDelegate {
  /** Whether the song cannot be loaded now, so that Previous passes it. */
  queueEngineMustPass?(song: NativeQueueSong): Promise<boolean>;
  /** The entry to load in place of a song that cannot be loaded now. */
  queueEngineReplacementFor?(
    engine: DesktopQueueEngine,
    song: NativeQueueSong,
    autoplay?: boolean,
  ): Promise<UpcomingQueueEntry<NativeQueueSong> | null>;
  /** An undefined autoplay preference preserves the player's playback intent. */
  queueEngineLoadSong(
    engine: DesktopQueueEngine,
    song: NativeQueueSong,
    autoplay?: boolean,
    startTime?: number,
  ): void | Promise<void>;
  queueEngineDidAdvanceTo(
    engine: DesktopQueueEngine,
    index: number,
    songId: string,
    reason: DesktopQueueAdvanceReason,
  ): void | Promise<void>;
  queueEngineDidChangeContents(
    engine: DesktopQueueEngine,
    reason: DesktopQueueContentsReason,
  ): void | Promise<void>;
  queueEngineDidExhaustQueue(engine: DesktopQueueEngine): void | Promise<void>;
  queueEngineSeekToStart(
    engine: DesktopQueueEngine,
    song: NativeQueueSong,
  ): void | Promise<void>;
}

export interface DesktopQueueEngineOptions {
  random?: () => number;
}

export interface DesktopQueueFullStateOptions {
  currentTime: number;
  duration: number;
  isPlaying: boolean;
}

export class DesktopQueueEngine {
  delegate: DesktopQueueEngineDelegate | null = null;

  contextSongs: NativeQueueSong[] = [];
  originalContextSongs: NativeQueueSong[] = [];
  currentIndex = 0;
  userQueue: NativeQueueSong[] = [];
  originalUserSongs: NativeQueueSong[] = [];
  isInUserQueue = false;
  playedUserQueueHistory: NativeQueueSong[] = [];
  loopState: NativeFullState["loopState"] = "off";
  isShuffleActive = false;
  shuffleHistory: string[] = [];
  shuffleStartHistory: string[] = [];
  sourceId: NativeQueueSourceId | null = null;
  sourceName: string | null = null;
  isRestored = false;

  readonly #engine: QueueEngine;
  readonly #nativeSongs = new WeakMap<QueueSong, NativeQueueSong>();

  constructor(options: DesktopQueueEngineOptions = {}) {
    this.#engine = new QueueEngine(options.random, "desktop");
  }

  get currentSong(): NativeQueueSong | null {
    return (
      (this.isInUserQueue ? this.userQueue[0] : undefined) ??
      this.contextSongs[this.currentIndex] ??
      null
    );
  }

  get hasNext(): boolean {
    if (this.userQueue.length > Number(this.isInUserQueue)) return true;
    if (this.currentIndex < this.contextSongs.length - 1) return true;
    return this.loopState === "all" && this.contextSongs.length > 0;
  }

  get hasPrevious(): boolean {
    if (this.playedUserQueueHistory.length > 0) return true;
    if (this.isInUserQueue)
      return Boolean(this.contextSongs[this.currentIndex]);
    return this.currentIndex > 0;
  }

  clear(): void {
    this.#mutate((engine) => engine.clear());
  }

  async setContextQueue(options: NativeSetContextQueueOptions): Promise<void> {
    nativeLogger.info(
      `setContextQueue songs=${options.songs.length} index=${options.currentIndex}`,
      "queue-engine",
    );
    await this.#dispatch(
      this.#mutate((engine, toCoreSong) =>
        engine.setContextQueue({
          ...options,
          songs: options.songs.map(toCoreSong),
          sourceId: toCoreSource(options.sourceId),
        }),
      ),
    );
  }

  async updateContextQueue(
    songs: NativeQueueSong[],
    currentIndex: number,
  ): Promise<void> {
    await this.#dispatch(
      this.#mutate((engine, toCoreSong) =>
        engine.updateContextQueue(songs.map(toCoreSong), currentIndex),
      ),
      true,
    );
  }

  reorderContextQueue(fromIndex: number, toIndex: number): void {
    this.#notifyContents(
      this.#mutate((engine) => engine.reorderContextQueue(fromIndex, toIndex)),
    );
  }

  addToUserQueue(songs: NativeQueueSong[], position: "next" | "last"): void {
    nativeLogger.info(
      `addToUserQueue songs=${songs.length} position=${position}`,
      "queue-engine",
    );
    this.#notifyContents(
      this.#mutate((engine, toCoreSong) =>
        engine.addToUserQueue(songs.map(toCoreSong), position),
      ),
    );
  }

  removeFromUserQueue(indices: number[]): void {
    this.#notifyContents(
      this.#mutate((engine) => engine.removeFromUserQueue(indices)),
    );
  }

  clearUserQueue(): void {
    this.#notifyContents(this.#mutate((engine) => engine.clearUserQueue()));
  }

  async playAtIndex(index: number, startTime?: number): Promise<void> {
    await this.#dispatch(
      this.#mutate((engine) => engine.playAtIndex({ index, startTime })),
    );
  }

  async playUserQueueAtIndex(index: number, startTime?: number): Promise<void> {
    await this.#dispatch(
      this.#mutate((engine) =>
        engine.playAtIndex({ index, tier: "user", startTime }),
      ),
    );
  }

  /** What plays after the current song, in playing order. */
  upcoming(): UpcomingQueueEntry<NativeQueueSong>[] {
    return upcomingEntries({
      contextQueue: {
        songs: this.contextSongs,
        currentIndex: this.currentIndex,
      },
      userQueue: this.userQueue,
      isInUserQueue: this.isInUserQueue,
      loopState: this.loopState,
    });
  }

  async handleEnded(): Promise<void> {
    await this.#dispatch(this.#mutate((engine) => engine.onTrackEnded()));
  }

  async skipToNext(): Promise<void> {
    await this.#dispatch(this.#mutate((engine) => engine.next()));
  }

  async skipToPrevious(currentTime = 0): Promise<void> {
    let result = this.#mutate((engine) => engine.previous(currentTime));
    let passed = false;
    while (
      result.action?._tag === "loadSong" &&
      (await this.delegate?.queueEngineMustPass?.(
        this.#toNativeSong(result.action.song),
      ))
    ) {
      passed = true;
      result = this.#mutate((engine) => engine.previous());
    }
    if (passed) result = withQueueEdit(result);
    // The queue's first song is not the one that is loaded.
    if (passed && result.action?._tag === "seekToStart") {
      result = {
        ...result,
        action: { _tag: "loadSong", song: result.action.song },
      };
    }
    await this.#dispatch(result);
  }

  setShuffleActive(active: boolean): void {
    nativeLogger.debug(`shuffle ${active ? "on" : "off"}`, "queue-engine");
    this.#notifyContents(this.#mutate((engine) => engine.setShuffle(active)));
  }

  /** What later shuffles (and the repeat-all wrap) skip; reorders nothing. */
  setShuffleSkip(options: NativeShuffleSkipOptions): void {
    this.#engine.setShuffleSkip(makeShuffleSkip(options));
  }

  markAsShuffled(originalSongs: NativeQueueSong[]): void {
    this.#mutate((engine, toCoreSong) =>
      engine.markAsShuffled(originalSongs.map(toCoreSong)),
    );
  }

  setLoopState(state: NativeFullState["loopState"]): void {
    nativeLogger.debug(`repeat ${state}`, "queue-engine");
    this.#mutate((engine) => engine.setLoopState(state));
  }

  getFullState(options: DesktopQueueFullStateOptions): NativeFullState {
    return {
      contextQueue: {
        songs: copySongs(this.contextSongs),
        currentIndex: this.currentIndex,
        sourceId: this.sourceId,
        sourceName: this.sourceName,
      },
      userQueue: copySongs(this.userQueue),
      originalContextSongs: copySongs(this.originalContextSongs),
      originalUserSongs: copySongs(this.originalUserSongs),
      shuffleHistory: [...this.shuffleHistory],
      shuffleStartHistory: [...this.shuffleStartHistory],
      playedUserQueueHistory: copySongs(this.playedUserQueueHistory),
      isInUserQueue: this.isInUserQueue,
      isShuffleActive: this.isShuffleActive,
      loopState: this.loopState,
      isPlaying: options.isPlaying,
      currentTime: options.currentTime,
      duration: options.duration,
      currentSongId: this.currentSong?.id ?? null,
      isRestored: this.isRestored,
    };
  }

  restoreState(state: NativeFullState): void {
    this.#mutate((engine, toCoreSong) =>
      engine.restoreState(toCoreState(state, toCoreSong)),
    );
  }

  #mutate(
    change: (
      engine: QueueEngine,
      toCoreSong: ToCoreSong,
    ) => QueueMutationResult,
  ): QueueMutationResult {
    const coreSongs = new WeakMap<NativeQueueSong, QueueSong>();
    const toCoreSong = (song: NativeQueueSong): QueueSong => {
      const existing = coreSongs.get(song);
      if (existing) return existing;

      // Keep the renderer snapshot with its in-process entry across transitions.
      const { song: _snapshot, ...track } = song;
      coreSongs.set(song, track);
      this.#nativeSongs.set(track, song);
      return track;
    };
    // The native interface exposes mutable fields, including for state restoration.
    this.#engine.replaceState({
      ...toCoreState(
        {
          contextQueue: {
            songs: this.contextSongs,
            currentIndex: this.currentIndex,
            sourceId: this.sourceId,
            sourceName: this.sourceName,
          },
          userQueue: this.userQueue,
          originalContextSongs: this.originalContextSongs,
          originalUserSongs: this.originalUserSongs,
          shuffleHistory: this.shuffleHistory,
          shuffleStartHistory: this.shuffleStartHistory,
          playedUserQueueHistory: this.playedUserQueueHistory,
          isInUserQueue: this.isInUserQueue,
          isShuffleActive: this.isShuffleActive,
          loopState: this.loopState,
        },
        toCoreSong,
      ),
      isRestored: this.isRestored,
    });
    const before = this.#engine.state;
    const result = change(this.#engine, toCoreSong);
    const { state } = result;

    if (state.contextQueue.songs !== before.contextQueue.songs) {
      this.contextSongs = state.contextQueue.songs.map(this.#toNativeSong);
    }
    this.currentIndex = state.contextQueue.currentIndex;
    if (state.contextQueue.sourceId !== before.contextQueue.sourceId) {
      const source = state.contextQueue.sourceId;
      this.sourceId = source ? { type: source._tag, id: source.id } : null;
    }
    this.sourceName = state.contextQueue.sourceName;
    if (state.userQueue !== before.userQueue) {
      this.userQueue = state.userQueue.map(this.#toNativeSong);
    }
    if (state.originalContextSongs !== before.originalContextSongs) {
      this.originalContextSongs = state.originalContextSongs.map(
        this.#toNativeSong,
      );
    }
    if (state.originalUserSongs !== before.originalUserSongs) {
      this.originalUserSongs = state.originalUserSongs.map(this.#toNativeSong);
    }
    if (state.playedUserQueueHistory !== before.playedUserQueueHistory) {
      this.playedUserQueueHistory = state.playedUserQueueHistory.map(
        this.#toNativeSong,
      );
    }
    if (state.shuffleHistory !== before.shuffleHistory) {
      this.shuffleHistory = [...state.shuffleHistory];
    }
    if (state.shuffleStartHistory !== before.shuffleStartHistory) {
      this.shuffleStartHistory = [...state.shuffleStartHistory];
    }
    this.isInUserQueue = state.isInUserQueue;
    this.isShuffleActive = state.isShuffleActive;
    this.loopState = state.loopState;
    this.isRestored = state.isRestored;
    return result;
  }

  #toNativeSong = (song: QueueSong): NativeQueueSong => {
    const native = this.#nativeSongs.get(song);
    if (!native) throw new Error("Missing native queue entry");
    return native;
  };

  #notifyContents({ events }: QueueMutationResult): void | Promise<void> {
    const event = events.find((event) => event._tag === "queueContentsChanged");
    if (event)
      return this.delegate?.queueEngineDidChangeContents(this, event.reason);
  }

  async #dispatch(
    result: QueueMutationResult,
    preserveLoadArguments = false,
  ): Promise<void> {
    const { action, events } = result;
    if (action?._tag === "exhausted") {
      await this.delegate?.queueEngineDidExhaustQueue(this);
      return;
    }

    if (action) {
      const song = this.currentSong ?? this.#toNativeSong(action.song);
      if (action._tag === "seekToStart") {
        await this.delegate?.queueEngineSeekToStart(this, song);
        return;
      }

      const autoplay = preserveLoadArguments ? undefined : action.autoplay;
      const entry = await this.delegate?.queueEngineReplacementFor?.(
        this,
        song,
        autoplay,
      );
      if (entry) {
        const { index, tier } = entry;
        const replaced = this.#mutate((engine) =>
          engine.playAtIndex({ index, tier }),
        );
        if (replaced.action?._tag === "loadSong") {
          await this.#dispatch(
            withQueueEdit({
              ...replaced,
              action: { ...replaced.action, autoplay },
            }),
          );
          return;
        }
      }

      if (preserveLoadArguments) {
        await this.delegate?.queueEngineLoadSong(this, song);
      } else {
        await this.delegate?.queueEngineLoadSong(
          this,
          song,
          action.autoplay,
          action.startTime,
        );
      }
      const advance = events.find(
        (event) => event._tag === "queueStateChanged",
      );
      if (advance) {
        await this.delegate?.queueEngineDidAdvanceTo(
          this,
          this.currentIndex,
          song.id,
          advance.reason,
        );
      }
    }

    if (events.some((event) => event._tag === "queueContentsChanged")) {
      await this.#notifyContents(result);
    }
  }
}

/**
 * More than one step has been taken: the renderer, which mirrors single steps
 * from their events, has to read the whole queue.
 */
function withQueueEdit(result: QueueMutationResult): QueueMutationResult {
  return {
    ...result,
    events: [
      ...result.events.filter(({ _tag }) => _tag === "queueStateChanged"),
      { _tag: "queueContentsChanged", reason: "queue-edit" },
    ],
  };
}

type NativeQueueState = Omit<
  NativeFullState,
  keyof DesktopQueueFullStateOptions | "isRestored" | "currentSongId"
>;

type ToCoreSong = (song: NativeQueueSong) => QueueSong;

function toCoreState(
  state: NativeQueueState,
  toCoreSong: ToCoreSong,
): HandoffQueueState {
  return {
    contextQueue: {
      ...state.contextQueue,
      songs: state.contextQueue.songs.map(toCoreSong),
      sourceId: toCoreSource(state.contextQueue.sourceId),
    },
    userQueue: state.userQueue.map(toCoreSong),
    originalContextSongs: state.originalContextSongs.map(toCoreSong),
    originalUserSongs: state.originalUserSongs.map(toCoreSong),
    shuffleHistory: state.shuffleHistory,
    shuffleStartHistory: state.shuffleStartHistory,
    playedUserQueueHistory: state.playedUserQueueHistory.map(toCoreSong),
    isInUserQueue: state.isInUserQueue,
    isShuffleActive: state.isShuffleActive,
    loopState: state.loopState,
  };
}

function toCoreSource(
  source: NativeQueueSourceId | null | undefined,
): HandoffQueueState["contextQueue"]["sourceId"] {
  return source ? { _tag: source.type, id: source.id } : null;
}

function copySongs(songs: NativeQueueSong[]): NativeQueueSong[] {
  return songs.map((song) => ({ ...song }));
}
