import type { QueueSourceId } from "./models.ts";
import {
  clampQueueIndex,
  currentQueueSong,
  insertUserQueueSongs,
} from "./operations.ts";
import {
  getMaxShuffleStartHistory,
  pushToHistory,
  reshuffleUpcoming,
  shuffleWithGapAvoidance,
  withoutShuffleSkipped,
} from "./shuffle-engine.ts";

export enum RendererLoopState {
  Off = 0,
  All = 1,
  One = 2,
}

type SourceKind = QueueSourceId["_tag"];
export type RendererQueueSource =
  | { [Type in SourceKind]: { type: Type; id: string } }[SourceKind]
  | null;
export type RendererQueueSong = {
  id: string;
  album?: string;
  albumId?: string | null;
  starred?: string;
};

/**
 * Whether a shuffle leaves the song out. Callers pass one only when the rule
 * applies to the queue's source (`shuffleSkipApplies`); see
 * `isSkippedInShuffle`.
 */
export type RendererShuffleSkip<Song> = (song: Song) => boolean;

export interface RendererContextQueue<Song> {
  songs: Song[];
  currentIndex: number;
  sourceId: RendererQueueSource;
  sourceName: string | null;
}

export interface RendererSongList<Song, Radio> {
  sourceQueue: RendererContextQueue<Song>;
  contextQueue: RendererContextQueue<Song>;
  userQueue: { songs: Song[] };
  originalContextSongs: Song[];
  originalUserSongs?: Song[];
  currentSong: Song | null;
  radioList: Radio[];
  isShuffleActive: boolean;
  isInUserQueue: boolean;
  playedUserQueueHistory: Song[];
  shuffleHistory: string[];
  shuffleStartHistory: string[];
}

export const MAX_QUEUE_SIZE = 500;

function rotateSongsFromIndex<Song>(songs: Song[], index: number): Song[] {
  if (songs.length === 0) return [];
  index = clampQueueIndex(index, songs.length);
  return [...songs.slice(index), ...songs.slice(0, index)];
}

export function getSourceQueueSongs<Song, Radio>(
  songlist: RendererSongList<Song, Radio>,
): Song[] {
  if (songlist.sourceQueue?.songs.length > 0) {
    return songlist.sourceQueue.songs;
  }
  if (songlist.originalContextSongs.length > 0) {
    return songlist.originalContextSongs;
  }
  return songlist.contextQueue.songs;
}

export function getSourceQueueIndex<Song extends RendererQueueSong, Radio>(
  songlist: RendererSongList<Song, Radio>,
  song: Song | null,
): number {
  const sourceSongs = getSourceQueueSongs(songlist);
  if (!song) return 0;
  const index = sourceSongs.findIndex(
    (sourceSong) => sourceSong.id === song.id,
  );
  return index >= 0 ? index : 0;
}

/**
 * Drops a song removed from the context queue from the selection once no
 * queued copy of it remains, as the core's original order does, so shuffle
 * and repeat rebuilds do not bring it back. Call it after the removal.
 */
export function dropRemovedSourceSong<Song extends RendererQueueSong, Radio>(
  songlist: RendererSongList<Song, Radio>,
  id: string,
): void {
  const { sourceQueue, contextQueue } = songlist;
  if (contextQueue.songs.some((song) => song.id === id)) return;
  const songs = sourceQueue.songs.filter((song) => song.id !== id);
  if (songs.length === sourceQueue.songs.length) return;
  const current = sourceQueue.songs[sourceQueue.currentIndex];
  const index = current ? songs.indexOf(current) : -1;
  sourceQueue.songs = songs;
  sourceQueue.currentIndex =
    index >= 0
      ? index
      : Math.max(0, Math.min(sourceQueue.currentIndex, songs.length - 1));
}

function buildLinearQueue<Song>(songs: Song[], index: number): Song[] {
  if (songs.length === 0) return [];
  index = clampQueueIndex(index, songs.length);
  return songs.slice(index);
}

/**
 * The context queue for `songs` played from `index`, current song first.
 * Shuffled, `isSkipped` songs are left out of it, except the current one
 * and unless every other song is skipped.
 */
export function buildContextQueueSongs<Song extends RendererQueueSong>(
  songs: Song[],
  index: number,
  loopState: RendererLoopState,
  shuffle: boolean,
  shuffleFn: (
    items: Song[],
    history: string[],
  ) => Song[] = shuffleWithGapAvoidance,
  isSkipped?: RendererShuffleSkip<Song>,
): Song[] {
  if (songs.length === 0) return [];

  const ordered =
    loopState === RendererLoopState.All
      ? rotateSongsFromIndex(songs, index)
      : buildLinearQueue(songs, index);

  if (!shuffle || ordered.length <= 1) return ordered;

  const [currentSong, ...upcoming] = isSkipped
    ? withoutShuffleSkipped(ordered, isSkipped, 0)
    : ordered;
  return [currentSong, ...shuffleFn(upcoming, [])];
}

export function rotateContextQueueToNext<Song, Radio>(
  state: RendererSongList<Song, Radio>,
): void {
  const { songs } = state.contextQueue;
  if (songs.length <= 1) return;
  const [currentSong, ...remaining] = songs;
  state.contextQueue.songs = [...remaining, currentSong];
  state.contextQueue.currentIndex = 0;
}

export function appendPlaybackQueueCycle<Song, Radio>(
  state: RendererSongList<Song, Radio>,
): void {
  const playbackSongs = state.contextQueue.songs;
  if (playbackSongs.length === 0) return;

  const cycleLength = Math.max(
    state.sourceQueue.songs.length || state.originalContextSongs.length,
    playbackSongs.length,
  );
  const cycle = playbackSongs.slice(0, cycleLength);
  state.contextQueue.songs = [...playbackSongs, ...cycle];
}

export function advancePlaybackQueue<Song, Radio>(
  state: RendererSongList<Song, Radio>,
  loopState: RendererLoopState,
): void {
  const { contextQueue } = state;
  if (contextQueue.songs.length <= 1) return;

  const nextIndex = contextQueue.currentIndex + 1;
  if (
    loopState === RendererLoopState.All &&
    nextIndex >= contextQueue.songs.length - 1
  ) {
    appendPlaybackQueueCycle(state);
  }

  contextQueue.currentIndex = Math.min(
    nextIndex,
    contextQueue.songs.length - 1,
  );
}

export function rebuildContextQueueForLoopState<
  Song extends RendererQueueSong,
  Radio,
>(
  state: RendererSongList<Song, Radio>,
  loopState: RendererLoopState,
  shuffleFn: (
    items: Song[],
    history: string[],
  ) => Song[] = shuffleWithGapAvoidance,
  isSkipped?: RendererShuffleSkip<Song>,
): void {
  const currentSong = getCurrentSong(state);
  if (!currentSong) return;

  const sourceSongs = getSourceQueueSongs(state);
  const currentIndex = sourceSongs.findIndex(
    (song) => song.id === currentSong.id,
  );
  if (currentIndex === -1) return;

  state.contextQueue.songs = buildContextQueueSongs(
    sourceSongs,
    currentIndex,
    loopState,
    state.isShuffleActive,
    shuffleFn,
    isSkipped,
  );
  state.contextQueue.currentIndex = 0;
  state.sourceQueue.songs = [...sourceSongs];
  state.originalContextSongs = [...sourceSongs];
}

export function getCurrentSong<Song, Radio>(
  songlist: RendererSongList<Song, Radio>,
): Song | null {
  return currentQueueSong(
    songlist.contextQueue,
    songlist.userQueue.songs,
    songlist.isInUserQueue,
  );
}

export function getEffectiveQueue<Song extends RendererQueueSong, Radio>(
  songlist: RendererSongList<Song, Radio>,
): Song[] {
  const { contextQueue, userQueue } = songlist;
  const played = contextQueue.songs.slice(0, contextQueue.currentIndex + 1);
  const upcoming = contextQueue.songs.slice(contextQueue.currentIndex + 1);
  return [...played, ...userQueue.songs, ...upcoming];
}

export function getEffectiveIndex<Song extends RendererQueueSong, Radio>(
  songlist: RendererSongList<Song, Radio>,
): number {
  if (songlist.isInUserQueue && songlist.userQueue.songs.length > 0) {
    return songlist.contextQueue.currentIndex + 1;
  }
  return songlist.contextQueue.currentIndex;
}

export function hasNextEffectiveSong<Song extends RendererQueueSong, Radio>(
  songlist: RendererSongList<Song, Radio>,
  loopState: RendererLoopState,
): boolean {
  const { isInUserQueue, userQueue, contextQueue } = songlist;
  if (isInUserQueue) {
    const remainingUserSongs = userQueue.songs.length - 1;
    const remainingContextSongs =
      contextQueue.songs.length - contextQueue.currentIndex - 1;
    return (
      remainingUserSongs > 0 ||
      remainingContextSongs > 0 ||
      loopState === RendererLoopState.All
    );
  }
  const remainingContextSongs =
    contextQueue.songs.length - contextQueue.currentIndex - 1;
  return (
    userQueue.songs.length > 0 ||
    remainingContextSongs > 0 ||
    loopState === RendererLoopState.All
  );
}

export function hasPrevEffectiveSong<Song extends RendererQueueSong, Radio>(
  songlist: RendererSongList<Song, Radio>,
): boolean {
  const { playedUserQueueHistory, isInUserQueue, contextQueue } = songlist;
  if (playedUserQueueHistory.length > 0) return true;
  if (isInUserQueue)
    return Boolean(contextQueue.songs[contextQueue.currentIndex]);
  return contextQueue.currentIndex > 0;
}

export function isPlayingOneSong<Song extends RendererQueueSong, Radio>(
  songlist: RendererSongList<Song, Radio>,
): boolean {
  const total =
    songlist.contextQueue.songs.length + songlist.userQueue.songs.length;
  return total <= 1;
}

export function findSongTier<Song extends RendererQueueSong, Radio>(
  songlist: RendererSongList<Song, Radio>,
  id: string,
): "context" | "user" | null {
  if (songlist.userQueue.songs.some((s) => s.id === id)) return "user";
  if (songlist.playedUserQueueHistory.some((s) => s.id === id)) return "user";
  if (songlist.contextQueue.songs.some((s) => s.id === id)) return "context";
  return null;
}

export function dedupAgainstExisting<Song extends RendererQueueSong>(
  incoming: Song[],
  existing: Song[],
): Song[] {
  const existingIds = new Set(existing.map((s) => s.id));
  const seen = new Set<string>();
  return incoming.filter((s) => {
    if (existingIds.has(s.id) || seen.has(s.id)) return false;
    seen.add(s.id);
    return true;
  });
}

export function applyShuffleOn<Song extends RendererQueueSong, Radio>(
  state: RendererSongList<Song, Radio>,
  loopState: RendererLoopState = RendererLoopState.Off,
  isSkipped?: RendererShuffleSkip<Song>,
): void {
  const { contextQueue } = state;
  if (contextQueue.songs.length + state.userQueue.songs.length <= 1) return;

  const currentSong = getCurrentSong(state);
  if (!currentSong) return;
  if (currentSong?.id) {
    state.shuffleStartHistory = pushToHistory(
      state.shuffleStartHistory,
      currentSong.id,
      getMaxShuffleStartHistory(state.contextQueue.songs.length),
    );
  }

  const sourceSongs = getSourceQueueSongs(state);
  const sourceIndex = getSourceQueueIndex(state, currentSong);
  contextQueue.songs = buildContextQueueSongs(
    sourceSongs,
    sourceIndex,
    loopState,
    true,
    undefined,
    isSkipped,
  );
  contextQueue.currentIndex = 0;
  state.sourceQueue.songs = [...sourceSongs];
  state.originalContextSongs = [...sourceSongs];

  if (state.userQueue.songs.length > 0) {
    state.originalUserSongs = [...state.userQueue.songs];
    state.userQueue.songs = shuffleWithGapAvoidance(
      [...state.userQueue.songs],
      state.shuffleHistory,
    );
  }

  state.isShuffleActive = true;
}

export function applyShuffleOff<Song extends RendererQueueSong, Radio>(
  state: RendererSongList<Song, Radio>,
  loopState: RendererLoopState = RendererLoopState.Off,
): void {
  const currentSongId = getCurrentSong(state)?.id;
  const original = getSourceQueueSongs(state);

  if (original.length > 0) {
    const newIdx = currentSongId
      ? original.findIndex((s) => s.id === currentSongId)
      : 0;
    state.contextQueue.songs = buildContextQueueSongs(
      original,
      newIdx >= 0 ? newIdx : 0,
      loopState,
      false,
    );
    state.contextQueue.currentIndex = 0;
  }

  if (state.originalUserSongs && state.originalUserSongs.length > 0) {
    state.userQueue.songs = [...state.originalUserSongs];
  }
  state.originalUserSongs = undefined;
  state.sourceQueue.songs = [...original];
  state.originalContextSongs = [...original];
  state.playedUserQueueHistory = [];

  state.isShuffleActive = false;
  state.shuffleHistory = [];
}

export function clearSonglistState<Song extends RendererQueueSong, Radio>(
  state: RendererSongList<Song, Radio>,
): void {
  state.sourceQueue = emptyContextQueue();
  state.contextQueue = emptyContextQueue();
  state.userQueue = { songs: [] };
  state.originalContextSongs = [];
  state.originalUserSongs = undefined;
  state.currentSong = null;
  state.radioList = [];
  state.isShuffleActive = false;
  state.isInUserQueue = false;
  state.playedUserQueueHistory = [];
  state.shuffleHistory = [];
  state.shuffleStartHistory = [];
}

export function initSonglistState<
  Song extends RendererQueueSong,
  Radio,
>(): RendererSongList<Song, Radio> {
  return {
    sourceQueue: emptyContextQueue(),
    contextQueue: emptyContextQueue(),
    userQueue: { songs: [] },
    originalContextSongs: [],
    currentSong: null,
    radioList: [],
    isShuffleActive: false,
    isInUserQueue: false,
    playedUserQueueHistory: [],
    shuffleHistory: [],
    shuffleStartHistory: [],
  };
}

export function setNextOnUserQueue<Song>(
  existingUser: Song[],
  incoming: Song[],
): Song[] {
  return insertUserQueueSongs(existingUser, incoming, "next");
}

export function setLastOnUserQueue<Song>(
  existingUser: Song[],
  incoming: Song[],
): Song[] {
  return insertUserQueueSongs(existingUser, incoming, "last");
}

export function emptyContextQueue<Song>(
  overrides?: Partial<RendererContextQueue<Song>>,
): RendererContextQueue<Song> {
  return {
    songs: [],
    currentIndex: 0,
    sourceId: null,
    sourceName: null,
    ...overrides,
  };
}

export function applyStarToAllLists<Song extends RendererQueueSong, Radio>(
  state: RendererSongList<Song, Radio>,
  id: string,
  newStarred: string | undefined,
): void {
  const allLists = [
    state.sourceQueue.songs,
    state.contextQueue.songs,
    state.userQueue.songs,
    state.playedUserQueueHistory,
    state.originalContextSongs,
    state.originalUserSongs,
  ];
  for (const list of allLists) {
    if (!list) continue;
    const song = list.find((s) => s.id === id);
    if (song) {
      song.starred = newStarred;
    }
  }
  if (state.currentSong?.id === id) {
    state.currentSong = { ...state.currentSong, starred: newStarred };
  }
}

export function hasAnySongs<Song extends RendererQueueSong, Radio>(
  songlist: RendererSongList<Song, Radio>,
): boolean {
  return (
    songlist.contextQueue.songs.length > 0 ||
    songlist.userQueue.songs.length > 0
  );
}

export function reshuffleContextForWrap<Song extends RendererQueueSong, Radio>(
  state: RendererSongList<Song, Radio>,
  lastPlayedSongId: string | undefined,
  isSkipped?: RendererShuffleSkip<Song>,
): void {
  if (!state.isShuffleActive || state.contextQueue.songs.length <= 1) return;

  const songs = isSkipped
    ? withoutShuffleSkipped(state.contextQueue.songs, isSkipped)
    : state.contextQueue.songs;
  const [first, ...upcoming] = songs;
  state.contextQueue.songs = [
    first,
    ...reshuffleUpcoming(upcoming, state.shuffleHistory, lastPlayedSongId),
  ];
  if (isSkipped) {
    state.contextQueue.currentIndex = clampQueueIndex(
      state.contextQueue.currentIndex,
      songs.length,
    );
  }
}

export function trimQueueToWindow<Song>(
  songs: Song[],
  currentIndex: number,
): { songs: Song[]; currentIndex: number } {
  if (songs.length === 0) {
    return { songs, currentIndex: 0 };
  }
  if (songs.length <= MAX_QUEUE_SIZE) {
    return { songs, currentIndex };
  }

  currentIndex = Math.max(0, Math.min(currentIndex, songs.length - 1));
  const halfWindow = Math.floor(MAX_QUEUE_SIZE / 2);
  let start = Math.max(0, currentIndex - halfWindow);
  const end = Math.min(songs.length, start + MAX_QUEUE_SIZE);
  start = Math.max(0, end - MAX_QUEUE_SIZE);

  return {
    songs: songs.slice(start, end),
    currentIndex: currentIndex - start,
  };
}
