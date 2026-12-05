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
import { ShuffleEngine } from "./shuffle-engine.ts";

export const PREVIOUS_SEEK_THRESHOLD_SECONDS = 3;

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
  readonly #shuffle: ShuffleEngine;
  readonly #desktop: boolean;

  constructor(random?: () => number, behavior: "core" | "desktop" = "core") {
    this.#shuffle = new ShuffleEngine(random);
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

  setContextQueue(options: SetContextQueueOptions): QueueMutationResult {
    const songs = [...options.songs];
    this.#update({
      ...EMPTY_STATE,
      contextQueue: {
        songs,
        currentIndex: this.#normalizeIndex(options.currentIndex, songs.length),
        sourceId: this.#source(options.sourceId),
        sourceName: options.sourceName ?? null,
      },
      loopState: options.repeatMode ?? this.#state.loopState,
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
    const index =
      position === "last" ? userQueue.length : Number(isInUserQueue);
    this.#update({
      userQueue: [
        ...userQueue.slice(0, index),
        ...songs,
        ...userQueue.slice(index),
      ],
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
    const reordered = moveSong(userQueue, fromIndex, toIndex);
    if (!reordered) return this.#result();
    this.#update({ userQueue: reordered });
    return this.#result(null, [contentsChanged("queue-edit")]);
  }

  reorderContextQueue(fromIndex: number, toIndex: number): QueueMutationResult {
    const { contextQueue } = this.#state;
    const songs = moveSong(contextQueue.songs, fromIndex, toIndex);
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
      originalContextSongs: isShuffleActive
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
        contextQueue: { ...contextQueue, currentIndex: index },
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
    this.#update({
      userQueue: userQueue.slice(index),
      isInUserQueue: true,
      playedUserQueueHistory: [...playedUserQueueHistory, ...skipped],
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
    const restored = playedUserQueueHistory.at(-1);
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
        playedUserQueueHistory: playedUserQueueHistory.slice(0, -1),
        userQueue: [restored, ...userQueue],
        isInUserQueue: true,
        contextQueue: {
          ...contextQueue,
          currentIndex: Math.max(
            0,
            contextQueue.currentIndex - Number(!isInUserQueue),
          ),
        },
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
    if (this.#state.loopState !== loopState) this.#update({ loopState });
    return this.#result();
  }

  setShuffle(active: boolean): QueueMutationResult {
    if (!this.#desktop && active === this.#state.isShuffleActive) {
      return this.#result();
    }
    if (!active) return this.#unshuffle();

    const { contextQueue, userQueue, isInUserQueue, shuffleHistory } =
      this.#state;
    if (this.#desktop && contextQueue.songs.length <= 1) return this.#result();

    const upcomingIndex = contextQueue.currentIndex + 1;
    const headLength = Number(!this.#desktop && isInUserQueue);
    const pendingUserSongs = userQueue.slice(headLength);
    const rememberUserOrder = pendingUserSongs.length > (this.#desktop ? 0 : 1);
    this.#update({
      contextQueue: {
        ...contextQueue,
        songs:
          this.#desktop && upcomingIndex >= contextQueue.songs.length
            ? contextQueue.songs
            : [
                ...contextQueue.songs.slice(0, upcomingIndex),
                ...this.#shuffle.shuffleWithGapAvoidance(
                  contextQueue.songs.slice(upcomingIndex),
                  shuffleHistory,
                ),
              ],
      },
      originalContextSongs: contextQueue.songs,
      userQueue:
        this.#desktop && userQueue.length === 0
          ? userQueue
          : [
              ...userQueue.slice(0, headLength),
              ...this.#shuffle.shuffleWithGapAvoidance(
                pendingUserSongs,
                shuffleHistory,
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
    return userQueue.length > Number(isInUserQueue) ||
      contextQueue.currentIndex + 1 < contextQueue.songs.length ||
      (loopState === "all" && contextQueue.songs.length > 0) ||
      (isInUserQueue && contextQueue.songs[contextQueue.currentIndex] !== undefined);
  }

  /** Preload a forward transition. Repeat-one seeks and shuffled wraps are skipped. */
  peekNextDeterministic(): QueueSong | null {
    const {
      contextQueue,
      isInUserQueue,
      userQueue,
      loopState,
      isShuffleActive,
    } = this.#state;
    const pending = userQueue[Number(isInUserQueue)];
    if (pending) return pending;
    const { songs, currentIndex } = contextQueue;

    if (loopState === "one")
      return isInUserQueue ? (songs[currentIndex] ?? null) : null;
    return (
      songs[currentIndex + 1] ??
      (loopState === "all" && !isShuffleActive ? (songs[0] ?? null) : null)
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
      if (contextQueue.currentIndex < contextQueue.songs.length - 1) {
        nextContext = {
          ...contextQueue,
          currentIndex: contextQueue.currentIndex + 1,
        };
      } else if (
        loopState === "all" &&
        (this.#desktop || contextQueue.songs.length > 0)
      ) {
        nextContext = this.#wrappedContext(shuffleHistory);
      }
    }

    if (head) {
      this.#update({
        contextQueue: nextContext,
        userQueue: remaining,
        isInUserQueue: remaining.length > 0,
        playedUserQueueHistory: [...playedUserQueueHistory, head],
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

  #wrappedContext(shuffleHistory: readonly string[]): QueueContextState {
    const { contextQueue, isShuffleActive } = this.#state;
    const [first, ...upcoming] = contextQueue.songs;
    if (!isShuffleActive || !first || upcoming.length === 0) {
      return { ...contextQueue, currentIndex: 0 };
    }
    const reshuffled = this.#shuffle.shuffleWithGapAvoidance(
      upcoming,
      shuffleHistory,
    );
    const lastId = contextQueue.songs[contextQueue.currentIndex]?.id;
    const lastIndex = reshuffled.findIndex((song) => song.id === lastId);
    if (lastIndex !== -1) {
      const [last] = reshuffled.splice(lastIndex, 1);
      reshuffled.push(last);
    }
    return { ...contextQueue, currentIndex: 0, songs: [first, ...reshuffled] };
  }

  #unshuffle(): QueueMutationResult {
    const { originalContextSongs, contextQueue } = this.#state;
    if (this.#desktop && originalContextSongs.length === 0) {
      this.#update({ isShuffleActive: false });
      return this.#result();
    }
    const restoredIndex =
      this.#desktop && this.#state.isInUserQueue
        ? originalContextSongs.findIndex(
            (song) => song.id === this.currentSong?.id,
          )
        : matchSongOccurrences(
            originalContextSongs,
            contextQueue.songs,
          ).indexOf(contextQueue.currentIndex);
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
      userQueue: this.#desktop
        ? this.#state.originalUserSongs.length > 0
          ? [...this.#state.originalUserSongs]
          : this.#state.userQueue
        : restoreUserQueueOrder(this.#state),
      originalUserSongs: [],
      originalContextSongs: [],
      playedUserQueueHistory: [],
      isShuffleActive: false,
      shuffleHistory: [],
    });
    return this.#result(null, [contentsChanged("unshuffle")]);
  }

  #recordPlayed(
    song: QueueSong | null,
    history = this.#state.shuffleHistory,
  ): readonly string[] {
    return song
      ? this.#shuffle.pushShuffleHistory(
          history,
          song.id,
          this.#state.contextQueue.songs.length,
        )
      : history;
  }

  #recordShuffleStart(): readonly string[] {
    const { shuffleStartHistory, contextQueue } = this.#state;
    return this.currentSong
      ? this.#shuffle.pushShuffleStartHistory(
          shuffleStartHistory,
          this.currentSong.id,
          contextQueue.songs.length,
        )
      : shuffleStartHistory;
  }

  #update(patch: Partial<QueueFullState>): void {
    const state = { ...this.#state, ...patch };
    this.#state = { ...state, currentSongId: currentSongOf(state)?.id ?? null };
  }

  #normalizeIndex(index: number, length: number): number {
    if (this.#desktop)
      return length === 0 ? 0 : Math.max(0, Math.min(index, length - 1));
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
  return (
    (state.isInUserQueue ? state.userQueue[0] : undefined) ??
    state.contextQueue.songs[state.contextQueue.currentIndex] ??
    null
  );
}

function contentsChanged(reason: QueueContentsReason): QueueEvent {
  return { _tag: "queueContentsChanged", reason };
}

function normalizeIndex(index: number, length: number): number {
  if (!Number.isFinite(index)) return 0;
  return Math.max(0, Math.min(Math.trunc(index), length - 1));
}

function isValidIndex(index: number, length: number): boolean {
  return Number.isInteger(index) && index >= 0 && index < length;
}

function moveSong(
  songs: readonly QueueSong[],
  fromIndex: number,
  toIndex: number,
): QueueSong[] | null {
  if (
    fromIndex === toIndex ||
    !isValidIndex(fromIndex, songs.length) ||
    !isValidIndex(toIndex, songs.length)
  )
    return null;
  const reordered = [...songs];
  const [song] = reordered.splice(fromIndex, 1);
  reordered.splice(toIndex, 0, song);
  return reordered;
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

function reconcileContextOrder(
  original: readonly QueueSong[],
  previous: readonly QueueSong[],
  updated: readonly QueueSong[],
): readonly QueueSong[] {
  if (original.length === 0) return updated;

  const updatedIndices = matchSongOccurrences(previous, updated);
  const retained = new Set<number>();
  for (const index of matchSongOccurrences(original, previous)) {
    const nextIndex = index === undefined ? undefined : updatedIndices[index];
    if (nextIndex !== undefined) retained.add(nextIndex);
  }
  return [
    ...Array.from(retained, (index) => updated[index]),
    ...updated.filter((_, index) => !retained.has(index)),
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
