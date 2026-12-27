import type {
  HandoffQueueState,
  LoopState,
  QueueActionEffect,
  QueueAdvanceReason,
  QueueContentsReason,
  QueueContextState,
  QueueEvent,
  QueueFullState,
  QueueMutationResult,
  QueueSong,
  QueueSourceId,
  QueueTier,
  UserQueuePosition,
} from "./models.ts";
import {
  clampQueueIndex,
  currentQueueSong,
  insertUserQueueSongs,
  isValidIndex,
  moveQueueSong,
  PREVIOUS_SEEK_THRESHOLD_SECONDS,
  restorePreviousUserSong,
  takeUserQueueSongs,
} from "./operations.ts";
import { buildContextQueueSongs, RendererLoopState } from "./renderer-queue.ts";
import {
  getMaxShuffleHistory,
  getMaxShuffleStartHistory,
  isSkippedInShuffle,
  NO_SHUFFLE_SKIP,
  pushToHistory,
  type ShuffleSkip,
  shuffleSkipApplies,
  shuffleWithGapAvoidance,
  withoutShuffleSkipped,
} from "./shuffle-engine.ts";

export interface SetContextQueueOptions {
  readonly songs: readonly QueueSong[];
  readonly currentIndex: number;
  readonly sourceId?: QueueSourceId | null;
  readonly sourceName?: string | null;
  readonly autoplay?: boolean;
  readonly startTime?: number;
  readonly repeatMode?: LoopState;
}

export interface PlayAtIndexOptions {
  readonly index: number;
  readonly tier?: QueueTier;
  readonly startTime?: number;
}

const RENDERER_LOOP_STATE: Record<LoopState, RendererLoopState> = {
  off: RendererLoopState.Off,
  one: RendererLoopState.One,
  all: RendererLoopState.All,
};

const EMPTY_STATE: QueueFullState = {
  contextQueue: {
    songs: [],
    currentIndex: 0,
    sourceId: null,
    sourceName: null,
  },
  userQueue: [],
  originalContextSongs: [],
  originalUserSongs: [],
  shuffleHistory: [],
  shuffleStartHistory: [],
  playedUserQueueHistory: [],
  isInUserQueue: false,
  isShuffleActive: false,
  loopState: "off",
  currentSongId: null,
  isRestored: false,
};

export class QueueEngine {
  #state = EMPTY_STATE;
  #shuffleSkip = NO_SHUFFLE_SKIP;
  readonly #random: () => number;
  readonly #desktop: boolean;

  constructor(random?: () => number, behavior: "core" | "desktop" = "core") {
    this.#random = random ?? Math.random;
    this.#desktop = behavior === "desktop";
  }

  get state(): QueueFullState {
    return this.#state;
  }

  get currentSong(): QueueSong | null {
    return currentSongOf(this.#state);
  }

  /** Import the adapter's live state without applying handoff normalization. */
  replaceState(
    state: HandoffQueueState & { readonly isRestored: boolean },
  ): void {
    this.#update(state);
  }

  /**
   * Songs a shuffle leaves out: `setShuffle(true)`, and in core mode a
   * rebuild of the shuffled queue when repeat changes. The queue as it
   * stands is never reordered or filtered here.
   */
  setShuffleSkip(skip: ShuffleSkip): void {
    this.#shuffleSkip = skip;
  }

  /**
   * Core hosts pass the whole selection: the queue starts at the selected
   * song (earlier songs follow at the end only with repeat-all), and the
   * selection stays in `originalContextSongs` as the source that shuffle and
   * repeat changes rebuild from. Electron's renderer prepares that queue
   * itself, so desktop behavior keeps the songs as given.
   */
  setContextQueue(options: SetContextQueueOptions): QueueMutationResult {
    const songs = [...options.songs];
    const loopState = options.repeatMode ?? this.#state.loopState;
    const index = this.#normalizeIndex(options.currentIndex, songs.length);
    this.#update({
      ...EMPTY_STATE,
      contextQueue: {
        songs: this.#desktop
          ? songs
          : this.#playbackSongs(songs, index, loopState, false),
        currentIndex: this.#desktop ? index : 0,
        sourceId: this.#source(options.sourceId),
        sourceName: options.sourceName ?? null,
      },
      originalContextSongs: this.#desktop ? [] : songs,
      loopState,
      shuffleStartHistory: this.#state.shuffleStartHistory,
    });
    return this.#result(
      this.#loadSong(options.autoplay ?? true, options.startTime),
    );
  }

  addToUserQueue(
    songs: readonly QueueSong[],
    position: UserQueuePosition,
  ): QueueMutationResult {
    if (!this.#desktop && songs.length === 0) return this.#result();
    if (!this.#desktop && !this.currentSong) {
      this.#update({
        ...EMPTY_STATE,
        userQueue: [...songs],
        isInUserQueue: true,
        loopState: this.#state.loopState,
      });
      return this.#result(this.#loadSong(false), [
        contentsChanged("queue-edit"),
      ]);
    }

    const { userQueue, isInUserQueue } = this.#state;
    this.#update({
      userQueue: insertUserQueueSongs(
        userQueue,
        songs,
        position,
        isInUserQueue,
      ),
    });
    return this.#result(null, [contentsChanged("queue-edit")]);
  }

  removeFromUserQueue(indices: readonly number[]): QueueMutationResult {
    const { userQueue, isInUserQueue } = this.#state;
    let remaining: QueueSong[];
    if (this.#desktop) {
      remaining = [...userQueue];
      for (const index of [...indices].sort((a, b) => b - a)) {
        if (isValidIndex(index, remaining.length)) remaining.splice(index, 1);
      }
    } else {
      const removed = new Set(indices);
      if (isInUserQueue) removed.delete(0);
      remaining = userQueue.filter((_, index) => !removed.has(index));
      if (remaining.length === userQueue.length) return this.#result();
    }
    this.#update({
      userQueue: remaining,
      isInUserQueue: isInUserQueue && remaining.length > 0,
    });
    return this.#result(null, [contentsChanged("queue-edit")]);
  }

  clearUserQueue(): QueueMutationResult {
    this.#update({
      userQueue: [],
      originalUserSongs: [],
      playedUserQueueHistory: [],
      isInUserQueue: false,
    });
    return this.#result(null, [contentsChanged("queue-edit")]);
  }

  reorderUserQueue(fromIndex: number, toIndex: number): QueueMutationResult {
    const { userQueue, isInUserQueue } = this.#state;
    if (isInUserQueue && (fromIndex === 0 || toIndex === 0)) {
      return this.#result();
    }
    const reordered = moveQueueSong(userQueue, fromIndex, toIndex);
    if (!reordered) return this.#result();
    this.#update({ userQueue: reordered });
    return this.#result(null, [contentsChanged("queue-edit")]);
  }

  reorderContextQueue(fromIndex: number, toIndex: number): QueueMutationResult {
    const { contextQueue } = this.#state;
    const songs = moveQueueSong(contextQueue.songs, fromIndex, toIndex);
    if (!songs) return this.#result();

    // Follow the exact occurrence, even when multiple entries share a song ID.
    let { currentIndex } = contextQueue;
    if (!this.#desktop) {
      if (fromIndex === currentIndex) currentIndex = toIndex;
      else if (fromIndex < currentIndex && toIndex >= currentIndex)
        currentIndex--;
      else if (fromIndex > currentIndex && toIndex <= currentIndex)
        currentIndex++;
    }

    this.#update({ contextQueue: { ...contextQueue, songs, currentIndex } });
    return this.#result(null, [contentsChanged("queue-edit")]);
  }

  updateContextQueue(
    songs: readonly QueueSong[],
    currentIndex: number,
  ): QueueMutationResult {
    const {
      contextQueue,
      currentSongId,
      isShuffleActive,
      originalContextSongs,
    } = this.#state;
    const updated = [...songs];
    this.#update({
      contextQueue: {
        ...contextQueue,
        songs: updated,
        currentIndex: this.#normalizeIndex(currentIndex, songs.length),
      },
      originalContextSongs:
        isShuffleActive || !this.#desktop
          ? reconcileContextOrder(
              originalContextSongs,
              contextQueue.songs,
              updated,
            )
          : originalContextSongs,
    });
    if (currentSongId === this.#state.currentSongId) {
      return this.#result(null, [contentsChanged("queue-edit")]);
    }
    return this.#advanceResult("skip");
  }

  playAtIndex({
    index,
    tier = "context",
    startTime,
  }: PlayAtIndexOptions): QueueMutationResult {
    const { contextQueue, userQueue, isInUserQueue, playedUserQueueHistory } =
      this.#state;
    if (tier === "context") {
      if (!isValidIndex(index, contextQueue.songs.length))
        return this.#result();
      this.#update({
        contextQueue: this.#contextAt(index),
        isInUserQueue: false,
      });
      return this.#advanceResult("skip", undefined, startTime);
    }

    if (!isValidIndex(index, userQueue.length)) return this.#result();
    if (isInUserQueue && index === 0 && startTime === undefined) {
      return this.#result();
    }
    const skipped = userQueue.slice(0, index);
    let shuffleHistory = this.#state.shuffleHistory;
    if (!isInUserQueue) shuffleHistory = this.#recordPlayed(this.currentSong);
    for (const song of skipped) {
      shuffleHistory = this.#recordPlayed(song, shuffleHistory);
    }
    const queue = takeUserQueueSongs(userQueue, playedUserQueueHistory, index);
    this.#update({
      userQueue: queue.songs,
      isInUserQueue: true,
      playedUserQueueHistory: queue.history,
      shuffleHistory,
    });
    return this.#advanceResult("skip", undefined, startTime, "queue-edit");
  }

  next(autoplay?: boolean): QueueMutationResult {
    return this.#advanceToNext("next", autoplay);
  }

  previous(currentTime = 0): QueueMutationResult {
    const { contextQueue, playedUserQueueHistory, isInUserQueue, userQueue } =
      this.#state;
    const restored = restorePreviousUserSong(
      userQueue,
      playedUserQueueHistory,
      contextQueue.currentIndex,
      isInUserQueue,
    );
    if (
      currentTime > PREVIOUS_SEEK_THRESHOLD_SECONDS ||
      (!restored &&
        (isInUserQueue
          ? !contextQueue.songs[contextQueue.currentIndex]
          : contextQueue.currentIndex <= 0))
    ) {
      return this.#seekToStart();
    }

    if (restored) {
      this.#update({
        playedUserQueueHistory: restored.history,
        userQueue: restored.songs,
        isInUserQueue: true,
        contextQueue: { ...contextQueue, currentIndex: restored.contextIndex },
      });
    } else if (isInUserQueue) {
      this.#update({ isInUserQueue: false });
    } else {
      this.#update({
        contextQueue: {
          ...contextQueue,
          currentIndex: contextQueue.currentIndex - 1,
        },
      });
    }
    return this.#advanceResult("previous");
  }

  onTrackEnded(): QueueMutationResult {
    if (this.#state.loopState === "one" && !this.peekNextDeterministic()) {
      return this.#seekToStart();
    }
    return this.#advanceToNext("ended");
  }

  setLoopState(loopState: LoopState): QueueMutationResult {
    if (this.#state.loopState === loopState) return this.#result();
    // Electron's renderer rebuilds its own queue and pushes it afterwards.
    const rebuilt = this.#desktop
      ? null
      : this.#rebuildContext(this.#state.isShuffleActive, loopState);
    this.#update({ loopState, ...rebuilt });
    return this.#result(null, rebuilt ? [contentsChanged("queue-edit")] : []);
  }

  setShuffle(active: boolean): QueueMutationResult {
    if (!this.#desktop && active === this.#state.isShuffleActive) {
      return this.#result();
    }
    if (!active) return this.#unshuffle();

    const { userQueue, isInUserQueue, shuffleHistory } = this.#state;
    if (this.#desktop && this.#state.contextQueue.songs.length <= 1) {
      return this.#result();
    }

    // Skipped songs leave the whole context, played ones included; the
    // current entry stays. `originalContextSongs` keeps them for unshuffle.
    const contextQueue = this.#withoutSkipped(
      this.#state.contextQueue,
      this.#state.contextQueue.currentIndex,
    );
    const upcomingIndex = contextQueue.currentIndex + 1;
    const headLength = Number(!this.#desktop && isInUserQueue);
    const pendingUserSongs = userQueue.slice(headLength);
    const rememberUserOrder = pendingUserSongs.length > (this.#desktop ? 0 : 1);
    this.#update({
      ...(this.#desktop
        ? {
            contextQueue: {
              ...contextQueue,
              songs:
                upcomingIndex >= contextQueue.songs.length
                  ? contextQueue.songs
                  : [
                      ...contextQueue.songs.slice(0, upcomingIndex),
                      ...shuffleWithGapAvoidance(
                        contextQueue.songs.slice(upcomingIndex),
                        shuffleHistory,
                        this.#random,
                      ),
                    ],
            },
            originalContextSongs: this.#state.contextQueue.songs,
          }
        : this.#rebuildContext(true, this.#state.loopState)),
      userQueue:
        this.#desktop && userQueue.length === 0
          ? userQueue
          : [
              ...userQueue.slice(0, headLength),
              ...shuffleWithGapAvoidance(
                pendingUserSongs,
                shuffleHistory,
                this.#random,
              ),
            ],
      originalUserSongs: rememberUserOrder
        ? pendingUserSongs
        : this.#desktop
          ? this.#state.originalUserSongs
          : [],
      shuffleStartHistory: this.#recordShuffleStart(),
      isShuffleActive: true,
    });
    return this.#result(null, [contentsChanged("shuffle")]);
  }

  markAsShuffled(originalSongs: readonly QueueSong[]): QueueMutationResult {
    this.#update({
      originalContextSongs: [...originalSongs],
      ...(!this.#desktop && {
        shuffleStartHistory: this.#recordShuffleStart(),
      }),
      isShuffleActive: true,
    });
    return this.#result();
  }

  canNextManual(): boolean {
    const { contextQueue, isInUserQueue, userQueue, loopState } = this.#state;
    return (
      userQueue.length > Number(isInUserQueue) ||
      contextQueue.currentIndex + 1 < contextQueue.songs.length ||
      (loopState === "all" && contextQueue.songs.length > 0) ||
      (isInUserQueue &&
        contextQueue.songs[contextQueue.currentIndex] !== undefined)
    );
  }

  /** Preload a forward transition. Repeat-one seeks are skipped. */
  peekNextDeterministic(): QueueSong | null {
    const { contextQueue, isInUserQueue, userQueue, loopState } = this.#state;
    const pending = userQueue[Number(isInUserQueue)];
    if (pending) return pending;
    const { songs, currentIndex } = contextQueue;

    if (loopState === "one")
      return isInUserQueue ? (songs[currentIndex] ?? null) : null;
    // Repeat-all continues with the same order, shuffled or not.
    return (
      songs[currentIndex + 1] ??
      (loopState === "all" ? (songs[0] ?? null) : null)
    );
  }

  needsReplacementConfirmation(): boolean {
    return this.#state.userQueue.length > Number(this.#state.isInUserQueue);
  }

  exportHandoffState(): HandoffQueueState {
    const {
      currentSongId: _currentSongId,
      isRestored: _isRestored,
      ...handoff
    } = this.#state;
    return handoff;
  }

  restoreState(state: HandoffQueueState): QueueMutationResult {
    const { contextQueue } = state;
    this.#update({
      ...state,
      contextQueue: {
        ...contextQueue,
        songs: [...contextQueue.songs],
        currentIndex: this.#normalizeIndex(
          contextQueue.currentIndex,
          contextQueue.songs.length,
        ),
        sourceId: this.#source(contextQueue.sourceId),
      },
      userQueue: [...state.userQueue],
      originalContextSongs: [...state.originalContextSongs],
      originalUserSongs: [...state.originalUserSongs],
      shuffleHistory: [...state.shuffleHistory],
      shuffleStartHistory: [...state.shuffleStartHistory],
      playedUserQueueHistory: [...state.playedUserQueueHistory],
      isInUserQueue: state.isInUserQueue && state.userQueue.length > 0,
      isRestored: !this.#desktop || contextQueue.songs.length > 0,
    });
    return this.#result();
  }

  clear(): QueueMutationResult {
    this.#state = EMPTY_STATE;
    return this.#result();
  }

  #advanceToNext(
    reason: "next" | "ended",
    autoplay?: boolean,
  ): QueueMutationResult {
    const {
      contextQueue,
      isInUserQueue,
      userQueue,
      playedUserQueueHistory,
      loopState,
    } = this.#state;
    const [head, ...remaining] = userQueue;
    const shuffleHistory = this.#recordPlayed(
      this.#desktop && isInUserQueue ? (head ?? null) : this.currentSong,
    );
    if (head && !isInUserQueue) {
      this.#update({ isInUserQueue: true, shuffleHistory });
      return this.#advanceResult(reason, autoplay);
    }

    let nextContext = contextQueue;
    if (
      remaining.length === 0 &&
      !(isInUserQueue && reason === "ended" && loopState === "one")
    ) {
      if (
        contextQueue.currentIndex < contextQueue.songs.length - 1 ||
        (loopState === "all" && contextQueue.songs.length > 1)
      ) {
        nextContext = this.#contextAt(contextQueue.currentIndex + 1);
      } else if (
        loopState === "all" &&
        (this.#desktop || contextQueue.songs.length > 0)
      ) {
        nextContext = { ...contextQueue, currentIndex: 0 };
      }
    }

    if (head) {
      const queue = takeUserQueueSongs(userQueue, playedUserQueueHistory, 1);
      this.#update({
        contextQueue: nextContext,
        userQueue: queue.songs,
        isInUserQueue: queue.songs.length > 0,
        playedUserQueueHistory: queue.history,
        shuffleHistory,
      });
      const exhausted =
        !this.#desktop &&
        reason === "ended" &&
        loopState === "off" &&
        remaining.length === 0 &&
        nextContext === contextQueue;
      if (!exhausted && this.currentSong) {
        return this.#advanceResult(
          reason,
          autoplay,
          undefined,
          this.#desktop ? undefined : "user-queue-consumed",
        );
      }
      if (this.#desktop) return this.#result();
      return this.#result({ _tag: "exhausted" }, [
        contentsChanged("user-queue-consumed"),
      ]);
    }

    if (
      shuffleHistory !== this.#state.shuffleHistory ||
      nextContext !== contextQueue ||
      (this.#desktop && isInUserQueue)
    ) {
      this.#update({
        contextQueue: nextContext,
        shuffleHistory,
        isInUserQueue: false,
      });
    }
    if (this.#desktop && isInUserQueue)
      return this.#advanceResult(reason, autoplay);
    return nextContext === contextQueue
      ? this.#result({ _tag: "exhausted" })
      : this.#advanceResult(reason, autoplay);
  }

  /**
   * Moves to `index`. With repeat-all, reaching the last song appends the
   * queue once more, so the next cycle repeats the order just played and
   * Previous can step back across the boundary.
   */
  #contextAt(index: number): QueueContextState {
    const { contextQueue, loopState } = this.#state;
    const { songs } = contextQueue;
    const repeat = loopState === "all" && songs.length > 1;
    return {
      ...contextQueue,
      songs: repeat && index >= songs.length - 1 ? [...songs, ...songs] : songs,
      currentIndex: index,
    };
  }

  /**
   * Rebuilds the queue around the current context song from the source
   * selection, as the Web player does when shuffle or repeat changes.
   */
  #rebuildContext(
    shuffle: boolean,
    loopState: LoopState,
  ): Pick<QueueFullState, "contextQueue" | "originalContextSongs"> | null {
    const { contextQueue, originalContextSongs } = this.#state;
    const anchor = contextQueue.songs[contextQueue.currentIndex];
    if (!anchor) return null;
    const source =
      originalContextSongs.length > 0
        ? originalContextSongs
        : contextQueue.songs;
    let index = source.indexOf(anchor);
    if (index === -1) index = source.findIndex(({ id }) => id === anchor.id);
    // A source without the current song cannot be rebuilt around it.
    const [songs, start] =
      index === -1
        ? [contextQueue.songs, contextQueue.currentIndex]
        : [source, index];
    return {
      contextQueue: {
        ...contextQueue,
        songs: this.#playbackSongs(
          songs,
          start,
          loopState,
          shuffle,
          contextQueue.sourceId,
        ),
        currentIndex: 0,
      },
      originalContextSongs: songs,
    };
  }

  /**
   * The queue for `songs` played from `index`. Shuffled, songs skipped in
   * shuffle for `sourceId` are left out, the current one kept.
   */
  #playbackSongs(
    songs: readonly QueueSong[],
    index: number,
    loopState: LoopState,
    shuffle: boolean,
    sourceId: QueueContextState["sourceId"] = null,
  ): QueueSong[] {
    return buildContextQueueSongs(
      [...songs],
      index,
      RENDERER_LOOP_STATE[loopState],
      shuffle,
      (upcoming) =>
        shuffleWithGapAvoidance(
          upcoming,
          this.#state.shuffleHistory,
          this.#random,
        ),
      shuffle ? this.#skipRule(sourceId) : undefined,
    );
  }

  #unshuffle(): QueueMutationResult {
    const { originalContextSongs, contextQueue } = this.#state;
    if (this.#desktop && originalContextSongs.length === 0) {
      this.#update({ isShuffleActive: false });
      return this.#result();
    }
    if (!this.#desktop) {
      this.#update({
        ...this.#rebuildContext(false, this.#state.loopState),
        userQueue: restoreUserQueueOrder(this.#state),
        originalUserSongs: [],
        playedUserQueueHistory: [],
        isShuffleActive: false,
        shuffleHistory: [],
      });
      return this.#result(null, [contentsChanged("unshuffle")]);
    }
    const occurrence = this.#state.isInUserQueue
      ? -1
      : matchSongOccurrences(originalContextSongs, contextQueue.songs).indexOf(
          contextQueue.currentIndex,
        );
    // A repeat-all copy has no entry of its own in the original order.
    const restoredIndex =
      occurrence === -1
        ? originalContextSongs.findIndex(
            (song) =>
              song.id ===
              (this.#state.isInUserQueue
                ? this.currentSong
                : contextQueue.songs[contextQueue.currentIndex]
              )?.id,
          )
        : occurrence;
    const restoredContext =
      originalContextSongs.length > 0
        ? {
            ...contextQueue,
            songs: originalContextSongs,
            currentIndex:
              restoredIndex === -1
                ? this.#normalizeIndex(
                    contextQueue.currentIndex,
                    originalContextSongs.length,
                  )
                : restoredIndex,
          }
        : contextQueue;

    this.#update({
      contextQueue: restoredContext,
      userQueue:
        this.#state.originalUserSongs.length > 0
          ? [...this.#state.originalUserSongs]
          : this.#state.userQueue,
      originalUserSongs: [],
      originalContextSongs: [],
      playedUserQueueHistory: [],
      isShuffleActive: false,
      shuffleHistory: [],
    });
    return this.#result(null, [contentsChanged("unshuffle")]);
  }

  /**
   * Drops the songs a shuffle of this source skips, keeping `keepIndex`;
   * returns `context` itself when nothing is skipped.
   */
  #withoutSkipped(
    context: QueueContextState,
    keepIndex?: number,
  ): QueueContextState {
    const isSkipped = this.#skipRule(context.sourceId);
    if (!isSkipped) return context;
    const indexes = withoutShuffleSkipped(
      context.songs.map((_, index) => index),
      (index) => isSkipped(context.songs[index]),
      keepIndex,
    );
    if (indexes.length === context.songs.length) return context;
    return {
      ...context,
      songs: indexes.map((index) => context.songs[index]),
      currentIndex: Math.max(0, indexes.indexOf(context.currentIndex)),
    };
  }

  /** Whether a shuffle of `sourceId` leaves a song out, if it leaves any. */
  #skipRule(
    sourceId: QueueContextState["sourceId"],
  ): ((song: QueueSong) => boolean) | undefined {
    const skip = this.#shuffleSkip;
    if (
      (skip.songIds.size === 0 && skip.albumIds.size === 0) ||
      !shuffleSkipApplies(sourceId, skip.skipInPlaylists)
    ) {
      return undefined;
    }
    return (song) => isSkippedInShuffle(song, skip);
  }

  #recordPlayed(
    song: QueueSong | null,
    history = this.#state.shuffleHistory,
  ): readonly string[] {
    return song
      ? pushToHistory(
          history,
          song.id,
          getMaxShuffleHistory(this.#state.contextQueue.songs.length),
        )
      : history;
  }

  #recordShuffleStart(): readonly string[] {
    const { shuffleStartHistory, contextQueue } = this.#state;
    return this.currentSong
      ? pushToHistory(
          shuffleStartHistory,
          this.currentSong.id,
          getMaxShuffleStartHistory(contextQueue.songs.length),
        )
      : shuffleStartHistory;
  }

  #update(patch: Partial<QueueFullState>): void {
    const state = { ...this.#state, ...patch };
    this.#state = { ...state, currentSongId: currentSongOf(state)?.id ?? null };
  }

  #normalizeIndex(index: number, length: number): number {
    if (this.#desktop) return length === 0 ? 0 : clampQueueIndex(index, length);
    return normalizeIndex(index, length);
  }

  #source(source: QueueSourceId | null | undefined): QueueSourceId | null {
    return this.#desktop ? (source ?? null) : shareableSource(source);
  }

  #loadSong(
    autoplay?: boolean,
    startTime?: number,
  ): Extract<QueueActionEffect, { _tag: "loadSong" }> | null {
    const song = this.currentSong;
    if (!song) return null;
    return {
      _tag: "loadSong",
      song,
      ...(autoplay === undefined ? {} : { autoplay }),
      ...(startTime === undefined ? {} : { startTime }),
    };
  }

  #seekToStart(): QueueMutationResult {
    const song = this.currentSong;
    return this.#result(song ? { _tag: "seekToStart", song } : null);
  }

  #advanceResult(
    reason: QueueAdvanceReason,
    autoplay?: boolean,
    startTime?: number,
    contentsReason?: QueueContentsReason,
  ): QueueMutationResult {
    const action = this.#loadSong(autoplay, startTime);
    if (!action) return this.#result();
    const { contextQueue, isInUserQueue } = this.#state;
    const events: QueueEvent[] = [
      {
        _tag: "queueStateChanged",
        currentIndex: contextQueue.currentIndex,
        songId: action.song.id,
        reason,
        isInUserQueue,
      },
    ];
    if (contentsReason) events.push(contentsChanged(contentsReason));
    return this.#result(action, events);
  }

  #result(
    action: QueueActionEffect | null = null,
    events: readonly QueueEvent[] = [],
  ): QueueMutationResult {
    return { state: this.#state, action, events };
  }
}

export function currentSongOf(state: HandoffQueueState): QueueSong | null {
  return currentQueueSong(
    state.contextQueue,
    state.userQueue,
    state.isInUserQueue,
  );
}

export interface UpcomingQueueEntry<Song = QueueSong> {
  readonly song: Song;
  readonly index: number;
  readonly tier: QueueTier;
}

/**
 * What playback reaches after the current song, in its order, as `playAtIndex`
 * addresses it: the waiting user queue, the rest of the context, and with
 * repeat-all the context once more from its start through the current song.
 */
export function upcomingEntries<Song>(state: {
  readonly contextQueue: {
    readonly songs: readonly Song[];
    readonly currentIndex: number;
  };
  readonly userQueue: readonly Song[];
  readonly isInUserQueue: boolean;
  readonly loopState: LoopState;
}): UpcomingQueueEntry<Song>[] {
  const { contextQueue, userQueue, isInUserQueue, loopState } = state;
  const user = userQueue.map((song, index) => ({
    song,
    index,
    tier: "user" as const,
  }));
  const context = contextQueue.songs.map((song, index) => ({
    song,
    index,
    tier: "context" as const,
  }));
  const following = contextQueue.currentIndex + 1;
  return [
    ...user.slice(Number(isInUserQueue)),
    ...context.slice(following),
    ...(loopState === "all" ? context.slice(0, following) : []),
  ];
}

function contentsChanged(reason: QueueContentsReason): QueueEvent {
  return { _tag: "queueContentsChanged", reason };
}

function normalizeIndex(index: number, length: number): number {
  if (!Number.isFinite(index)) return 0;
  return Math.max(0, Math.min(Math.trunc(index), length - 1));
}

function shareableSource(
  source: QueueSourceId | null | undefined,
): QueueSourceId | null {
  return source?._tag === "playlist" && source.id === "__aonsoku_favorites__"
    ? null
    : (source ?? null);
}

function matchSongOccurrences(
  reference: readonly QueueSong[],
  songs: readonly QueueSong[],
): (number | undefined)[] {
  const byEntry = new Map<QueueSong, number[]>();
  for (let index = songs.length - 1; index >= 0; index--) {
    const song = songs[index];
    const positions = byEntry.get(song) ?? [];
    positions.push(index);
    byEntry.set(song, positions);
  }
  const matches = reference.map((song) => byEntry.get(song)?.pop());
  const matched = new Set(matches);

  // Independently decoded RPC entries fall back to their order within each ID.
  const byId = new Map<string, number[]>();
  for (let index = songs.length - 1; index >= 0; index--) {
    if (matched.has(index)) continue;
    const { id } = songs[index];
    const positions = byId.get(id) ?? [];
    positions.push(index);
    byId.set(id, positions);
  }
  return matches.map(
    (index, position) => index ?? byId.get(reference[position].id)?.pop(),
  );
}

/**
 * Applies a context edit to the source selection in its own order: songs
 * edited out of the queue leave it and new songs join at the end. Source
 * songs the queue never held (before the selected song) stay, and repeat
 * cycles add no copies.
 */
function reconcileContextOrder(
  original: readonly QueueSong[],
  previous: readonly QueueSong[],
  updated: readonly QueueSong[],
): readonly QueueSong[] {
  if (original.length === 0) return updated;

  const updatedIndices = matchSongOccurrences(previous, updated);
  const carried = new Set(updatedIndices);
  // Entries new to `updated`, by ID, first occurrence first.
  const added = new Map<string, number[]>();
  for (let index = updated.length - 1; index >= 0; index--) {
    if (carried.has(index)) continue;
    const { id } = updated[index];
    const positions = added.get(id) ?? [];
    positions.push(index);
    added.set(id, positions);
  }
  const retained = new Set<number>();
  const reconciled: QueueSong[] = [];
  const previousIndices = matchSongOccurrences(original, previous);
  original.forEach((song, position) => {
    const index = previousIndices[position];
    if (index === undefined) {
      // Left out of the shuffled order (skipped in shuffle): keep it for
      // unshuffle, unless the update brings the song back.
      const back = added.get(song.id)?.pop();
      if (back === undefined) {
        reconciled.push(song);
      } else {
        retained.add(back);
        reconciled.push(updated[back]);
      }
      return;
    }
    const nextIndex = updatedIndices[index];
    if (nextIndex !== undefined && !retained.has(nextIndex)) {
      retained.add(nextIndex);
      reconciled.push(updated[nextIndex]);
    }
  });
  // Entries carried over but not matched are repeat-all copies: the source
  // already holds them.
  return [
    ...reconciled,
    ...updated.filter(
      (_, index) => !retained.has(index) && !carried.has(index),
    ),
  ];
}

function restoreUserQueueOrder(state: HandoffQueueState): readonly QueueSong[] {
  const { originalUserSongs, userQueue, isInUserQueue } = state;
  if (originalUserSongs.length === 0) return userQueue;
  const headLength = Number(isInUserQueue);
  const originalIds = new Set(originalUserSongs.map((song) => song.id));
  const pending = userQueue.slice(headLength);
  const restored = userQueue.slice(0, headLength);
  const firstOriginal = pending.findIndex((song) => originalIds.has(song.id));
  if (firstOriginal === -1) return userQueue;
  restored.push(...pending.splice(0, firstOriginal));

  // Restore only occurrences still pending, keeping new Play Next items first.
  for (const original of originalUserSongs) {
    const index = pending.findIndex((song) => song.id === original.id);
    if (index !== -1) {
      const [song] = pending.splice(index, 1);
      restored.push(song);
    }
  }
  return [...restored, ...pending];
}
