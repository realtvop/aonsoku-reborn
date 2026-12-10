import type { QueueTier } from "./models.ts";
import {
  moveQueueSong,
  PREVIOUS_SEEK_THRESHOLD_SECONDS,
  restorePreviousUserSong,
  takeUserQueueSongs,
} from "./operations.ts";
import {
  advancePlaybackQueue,
  appendPlaybackQueueCycle,
  buildContextQueueSongs,
  getCurrentSong,
  hasNextEffectiveSong,
  hasPrevEffectiveSong,
  RendererLoopState,
  type RendererQueueSong,
  type RendererQueueSource,
  type RendererShuffleSkip,
  type RendererSongList,
  trimQueueToWindow,
} from "./renderer-queue.ts";

export interface RendererQueueTransition<Song, Radio> {
  songlist: RendererSongList<Song, Radio>;
  resetProgress: boolean;
  seekToStart: boolean;
  isPlaying: boolean;
  isTransitioning: boolean;
}

function baseTransition<Song extends RendererQueueSong, Radio>(
  songlist: RendererSongList<Song, Radio>,
): RendererQueueTransition<Song, Radio> {
  return {
    songlist,
    resetProgress: false,
    seekToStart: false,
    isPlaying: true,
    isTransitioning: false,
  };
}

function withResetProgress<Song extends RendererQueueSong, Radio>(
  transition: RendererQueueTransition<Song, Radio>,
): RendererQueueTransition<Song, Radio> {
  return { ...transition, resetProgress: true };
}

function withTransitioning<Song extends RendererQueueSong, Radio>(
  transition: RendererQueueTransition<Song, Radio>,
): RendererQueueTransition<Song, Radio> {
  return { ...transition, isTransitioning: true };
}

function cloneSonglist<Song extends RendererQueueSong, Radio>(
  sl: RendererSongList<Song, Radio>,
): RendererSongList<Song, Radio> {
  return {
    sourceQueue: {
      songs: [...sl.sourceQueue.songs],
      currentIndex: sl.sourceQueue.currentIndex,
      sourceId: sl.sourceQueue.sourceId,
      sourceName: sl.sourceQueue.sourceName,
    },
    contextQueue: {
      songs: [...sl.contextQueue.songs],
      currentIndex: sl.contextQueue.currentIndex,
      sourceId: sl.contextQueue.sourceId,
      sourceName: sl.contextQueue.sourceName,
    },
    userQueue: { songs: [...sl.userQueue.songs] },
    originalContextSongs: [...sl.originalContextSongs],
    originalUserSongs: sl.originalUserSongs
      ? [...sl.originalUserSongs]
      : undefined,
    currentSong: sl.currentSong,
    radioList: [...sl.radioList],
    isShuffleActive: sl.isShuffleActive,
    isInUserQueue: sl.isInUserQueue,
    playedUserQueueHistory: [...sl.playedUserQueueHistory],
    shuffleHistory: [...sl.shuffleHistory],
    shuffleStartHistory: [...sl.shuffleStartHistory],
  };
}

export function transitionNextSong<Song extends RendererQueueSong, Radio>(
  songlist: RendererSongList<Song, Radio>,
  loopState: RendererLoopState,
): RendererQueueTransition<Song, Radio> | null {
  if (!hasNextEffectiveSong(songlist, loopState)) return null;

  const next = cloneSonglist(songlist);

  if (songlist.isInUserQueue) {
    return transitionConsumeUserQueue(next, songlist, loopState);
  }

  if (songlist.userQueue.songs.length > 0) {
    return transitionEnterUserQueue(next);
  }

  if (
    songlist.contextQueue.songs.length > 1 ||
    loopState === RendererLoopState.All
  ) {
    advancePlaybackQueue(next, loopState);
    next.currentSong = getCurrentSong(next);
    return withTransitioning(withResetProgress(baseTransition(next)));
  }

  return null;
}

function transitionConsumeUserQueue<Song extends RendererQueueSong, Radio>(
  next: RendererSongList<Song, Radio>,
  original: RendererSongList<Song, Radio>,
  loopState: RendererLoopState,
): RendererQueueTransition<Song, Radio> {
  const { songs, history } = takeUserQueueSongs(
    original.userQueue.songs,
    original.playedUserQueueHistory,
    1,
  );
  next.playedUserQueueHistory = history;
  next.userQueue.songs = songs;

  if (next.userQueue.songs.length > 0) {
    next.currentSong = getCurrentSong(next);
    return withTransitioning(withResetProgress(baseTransition(next)));
  }

  next.isInUserQueue = false;
  if (
    next.contextQueue.songs.length > 1 ||
    loopState === RendererLoopState.All
  ) {
    advancePlaybackQueue(next, loopState);
    next.currentSong = getCurrentSong(next);
    return withTransitioning(withResetProgress(baseTransition(next)));
  }

  next.currentSong = getCurrentSong(next);
  return withTransitioning(withResetProgress(baseTransition(next)));
}

function transitionEnterUserQueue<Song extends RendererQueueSong, Radio>(
  next: RendererSongList<Song, Radio>,
): RendererQueueTransition<Song, Radio> {
  next.isInUserQueue = true;
  next.currentSong = getCurrentSong(next);
  return withTransitioning(withResetProgress(baseTransition(next)));
}

export function transitionPrevSong<Song extends RendererQueueSong, Radio>(
  songlist: RendererSongList<Song, Radio>,
  currentProgress: number,
  _loopState: RendererLoopState,
): RendererQueueTransition<Song, Radio> | null {
  const currentSong = getCurrentSong(songlist);

  if (currentSong && currentProgress > PREVIOUS_SEEK_THRESHOLD_SECONDS) {
    return { ...baseTransition(cloneSonglist(songlist)), seekToStart: true };
  }

  if (!hasPrevEffectiveSong(songlist)) {
    if (currentSong) {
      return { ...baseTransition(cloneSonglist(songlist)), seekToStart: true };
    }
    return null;
  }

  const next = cloneSonglist(songlist);

  const restored = restorePreviousUserSong(
    next.userQueue.songs,
    next.playedUserQueueHistory,
    next.contextQueue.currentIndex,
    songlist.isInUserQueue,
  );
  if (restored) {
    next.playedUserQueueHistory = restored.history;
    next.userQueue.songs = restored.songs;
    next.isInUserQueue = true;
    next.contextQueue.currentIndex = restored.contextIndex;

    next.currentSong = getCurrentSong(next);
    return withTransitioning(withResetProgress(baseTransition(next)));
  }

  if (songlist.isInUserQueue) {
    next.isInUserQueue = false;
    next.currentSong = getCurrentSong(next);
    return withTransitioning(withResetProgress(baseTransition(next)));
  }

  if (songlist.contextQueue.currentIndex > 0) {
    next.contextQueue.currentIndex = songlist.contextQueue.currentIndex - 1;
    next.currentSong = getCurrentSong(next);
    return withTransitioning(withResetProgress(baseTransition(next)));
  }

  return null;
}

export function transitionRemoveFromContextQueue<
  Song extends RendererQueueSong,
  Radio,
>(
  songlist: RendererSongList<Song, Radio>,
  songId: string,
): RendererQueueTransition<Song, Radio> | null {
  const { contextQueue, isInUserQueue } = songlist;
  const removedIndex = contextQueue.songs.findIndex((s) => s.id === songId);
  if (removedIndex === -1) return null;

  const newSongs = [...contextQueue.songs];
  newSongs.splice(removedIndex, 1);

  if (newSongs.length === 0) {
    return null;
  }

  const next = cloneSonglist(songlist);
  next.contextQueue.songs = newSongs;
  next.originalContextSongs = next.originalContextSongs.filter(
    (s) => s.id !== songId,
  );

  if (isInUserQueue) {
    next.contextQueue.currentIndex =
      contextQueue.currentIndex -
      (removedIndex <= contextQueue.currentIndex ? 1 : 0);
  } else {
    if (removedIndex < contextQueue.currentIndex) {
      next.contextQueue.currentIndex = contextQueue.currentIndex - 1;
    } else if (removedIndex === contextQueue.currentIndex) {
      next.contextQueue.currentIndex = Math.min(
        contextQueue.currentIndex,
        newSongs.length - 1,
      );
    }
  }
  next.contextQueue.currentIndex = Math.max(next.contextQueue.currentIndex, 0);

  const shouldResetProgress =
    removedIndex === contextQueue.currentIndex && !isInUserQueue;

  const result = baseTransition(next);
  if (shouldResetProgress) {
    result.resetProgress = true;
  }

  return result;
}

export function transitionRemoveFromUserQueue<
  Song extends RendererQueueSong,
  Radio,
>(
  songlist: RendererSongList<Song, Radio>,
  songId: string,
): RendererQueueTransition<Song, Radio> | null {
  const { userQueue, isInUserQueue } = songlist;
  const removedIndex = userQueue.songs.findIndex((s) => s.id === songId);
  if (removedIndex === -1) return null;

  const newUserSongs = [...userQueue.songs];
  newUserSongs.splice(removedIndex, 1);

  const next = cloneSonglist(songlist);
  next.userQueue.songs = newUserSongs;

  if (isInUserQueue && removedIndex === 0 && newUserSongs.length === 0) {
    next.isInUserQueue = false;
  }

  return baseTransition(next);
}

export function transitionReorderQueue<Song extends RendererQueueSong, Radio>(
  songlist: RendererSongList<Song, Radio>,
  fromIndex: number,
  toIndex: number,
): RendererQueueTransition<Song, Radio> | null {
  if (fromIndex === toIndex) return null;

  const { contextQueue, userQueue } = songlist;
  const contextPlayedCount = contextQueue.currentIndex + 1;

  const fromInUser =
    fromIndex >= contextPlayedCount &&
    fromIndex < contextPlayedCount + userQueue.songs.length;
  const toInUser =
    toIndex >= contextPlayedCount &&
    toIndex < contextPlayedCount + userQueue.songs.length;
  const fromInUpcoming =
    fromIndex >= contextPlayedCount + userQueue.songs.length;
  const toInUpcoming = toIndex >= contextPlayedCount + userQueue.songs.length;

  const next = cloneSonglist(songlist);

  if (fromInUser && toInUser) {
    const localFrom = fromIndex - contextPlayedCount;
    const localTo = toIndex - contextPlayedCount;
    const songs = moveQueueSong(userQueue.songs, localFrom, localTo);
    if (!songs) return null;
    next.userQueue.songs = songs;
    return baseTransition(next);
  }

  if (fromInUpcoming && toInUpcoming) {
    const localFrom = fromIndex - userQueue.songs.length;
    const localTo = toIndex - userQueue.songs.length;
    const songs = moveQueueSong(contextQueue.songs, localFrom, localTo);
    if (!songs) return null;
    next.contextQueue.songs = songs;
    return baseTransition(next);
  }

  return null;
}

export function transitionEnterUserQueueMode<
  Song extends RendererQueueSong,
  Radio,
>(
  songlist: RendererSongList<Song, Radio>,
  userQueueIndex: number,
): RendererQueueTransition<Song, Radio> | null {
  const { userQueue } = songlist;
  if (userQueueIndex < 0 || userQueueIndex >= userQueue.songs.length)
    return null;

  const next = cloneSonglist(songlist);
  const { songs, history } = takeUserQueueSongs(
    userQueue.songs,
    next.playedUserQueueHistory,
    userQueueIndex,
  );
  next.userQueue.songs = songs;
  next.playedUserQueueHistory = history;
  next.isInUserQueue = true;
  next.currentSong = getCurrentSong(next);

  return withResetProgress(baseTransition(next));
}

export function transitionClearUserQueue<Song extends RendererQueueSong, Radio>(
  songlist: RendererSongList<Song, Radio>,
): RendererQueueTransition<Song, Radio> {
  const next = cloneSonglist(songlist);
  next.userQueue.songs = [];
  next.playedUserQueueHistory = [];
  if (next.isInUserQueue) {
    next.isInUserQueue = false;
  }
  next.currentSong = getCurrentSong(next);
  return baseTransition(next);
}

export function transitionHandleSongEnded<
  Song extends RendererQueueSong,
  Radio,
>(
  songlist: RendererSongList<Song, Radio>,
  loopState: RendererLoopState,
): { action: "playNext" | "resumeContext" | "seekToStart" | "stop" } {
  const userQueueRemaining = songlist.isInUserQueue
    ? songlist.userQueue.songs.length - 1
    : songlist.userQueue.songs.length;

  if (loopState === RendererLoopState.One) {
    if (userQueueRemaining > 0) return { action: "playNext" };

    const { contextQueue } = songlist;
    if (
      songlist.isInUserQueue &&
      userQueueRemaining === 0 &&
      contextQueue.songs[contextQueue.currentIndex]
    ) {
      return { action: "resumeContext" };
    }
    return { action: "seekToStart" };
  }

  if (hasNextEffectiveSong(songlist, loopState)) {
    if (
      loopState === RendererLoopState.All &&
      !songlist.isInUserQueue &&
      userQueueRemaining === 0 &&
      songlist.contextQueue.songs.length <= 1
    ) {
      return { action: "seekToStart" };
    }
    return { action: "playNext" };
  }
  return { action: "stop" };
}

export function transitionSetSongList<Song extends RendererQueueSong, Radio>(
  songlist: RendererSongList<Song, Radio>,
  newSongs: Song[],
  index: number,
  sourceId: RendererQueueSource,
  sourceName: string | null,
  shuffle: boolean,
  existingStartHistory: string[],
  shuffleFn: (items: Song[], history: string[]) => Song[],
  _pickStartIndex: (
    length: number,
    history: string[],
    idFn: (i: number) => string,
  ) => number,
  isSkipped?: RendererShuffleSkip<Song>,
): RendererQueueTransition<Song, Radio> {
  index = Math.max(0, Math.min(index, newSongs.length - 1));
  const next = cloneSonglist(songlist);

  if (shuffle) {
    const startSong = newSongs[index];
    const shuffledRemaining = buildContextQueueSongs(
      newSongs,
      index,
      RendererLoopState.Off,
      true,
      shuffleFn,
      isSkipped,
    );
    const updatedStartHistory = [
      ...existingStartHistory.slice(-99),
      startSong.id,
    ];
    next.contextQueue = {
      songs: shuffledRemaining,
      currentIndex: 0,
      sourceId,
      sourceName,
    };
    next.sourceQueue = {
      songs: [...newSongs],
      currentIndex: index,
      sourceId,
      sourceName,
    };
    next.userQueue = { songs: [] };
    next.originalContextSongs = [...newSongs];
    next.radioList = [];
    next.shuffleHistory = [];
    next.isShuffleActive = true;
    next.shuffleStartHistory = updatedStartHistory;
    next.isInUserQueue = false;
    next.playedUserQueueHistory = [];
    next.currentSong = getCurrentSong(next);
  } else {
    const queueSongs = buildContextQueueSongs(
      newSongs,
      index,
      RendererLoopState.Off,
      false,
    );
    const trimmed = trimQueueToWindow(queueSongs, 0);
    next.contextQueue = {
      songs: trimmed.songs,
      currentIndex: 0,
      sourceId,
      sourceName,
    };
    next.sourceQueue = {
      songs: [...newSongs],
      currentIndex: index,
      sourceId,
      sourceName,
    };
    next.userQueue = { songs: [] };
    next.originalContextSongs = [...newSongs];
    next.radioList = [];
    next.shuffleHistory = [];
    next.isShuffleActive = false;
    next.isInUserQueue = false;
    next.playedUserQueueHistory = [];
    next.currentSong = getCurrentSong(next);
  }

  return withResetProgress(baseTransition(next));
}

export function transitionPlayFromQueue<Song extends RendererQueueSong, Radio>(
  songlist: RendererSongList<Song, Radio>,
  contextSongs: Song[],
  contextIndex: number,
  sameList: boolean,
  loopState: RendererLoopState = RendererLoopState.Off,
): RendererQueueTransition<Song, Radio> | null {
  if (!contextSongs || contextSongs.length === 0) return null;
  contextIndex = Math.max(0, Math.min(contextIndex, contextSongs.length - 1));

  const next = cloneSonglist(songlist);

  if (sameList) {
    next.contextQueue.currentIndex = contextIndex;
    if (
      loopState === RendererLoopState.All &&
      contextIndex >= next.contextQueue.songs.length - 1
    ) {
      appendPlaybackQueueCycle(next);
    }
    next.isInUserQueue = false;
    next.currentSong = getCurrentSong(next);
    return withResetProgress(baseTransition(next));
  }

  const trimmed = trimQueueToWindow(contextSongs, contextIndex);
  next.contextQueue = {
    songs: trimmed.songs,
    currentIndex: trimmed.currentIndex,
    sourceId: next.contextQueue.sourceId,
    sourceName: next.contextQueue.sourceName,
  };
  if (
    loopState === RendererLoopState.All &&
    next.contextQueue.currentIndex >= next.contextQueue.songs.length - 1
  ) {
    appendPlaybackQueueCycle(next);
  }
  next.sourceQueue = {
    songs: [...contextSongs],
    currentIndex: contextIndex,
    sourceId: next.contextQueue.sourceId,
    sourceName: next.contextQueue.sourceName,
  };
  next.userQueue = { songs: [] };
  next.originalContextSongs = [];
  next.isShuffleActive = false;
  next.shuffleHistory = [];
  next.isInUserQueue = false;
  next.playedUserQueueHistory = [];
  next.currentSong = getCurrentSong(next);

  return withResetProgress(baseTransition(next));
}

export function transitionPlaySong<Song extends RendererQueueSong, Radio>(
  songlist: RendererSongList<Song, Radio>,
  song: Song,
  sourceName: string | null,
): RendererQueueTransition<Song, Radio> {
  const next = cloneSonglist(songlist);
  next.contextQueue = {
    songs: [song],
    currentIndex: 0,
    sourceId: null,
    sourceName: sourceName ?? song.album ?? null,
  };
  next.sourceQueue = {
    songs: [song],
    currentIndex: 0,
    sourceId: null,
    sourceName: sourceName ?? song.album ?? null,
  };
  next.userQueue = { songs: [] };
  next.originalContextSongs = [song];
  next.isShuffleActive = false;
  next.shuffleHistory = [];
  next.isInUserQueue = false;
  next.playedUserQueueHistory = [];
  next.radioList = [];
  next.currentSong = getCurrentSong(next);

  return withResetProgress(baseTransition(next));
}

export function transitionRemoveSongFromQueue<
  Song extends RendererQueueSong,
  Radio,
>(
  songlist: RendererSongList<Song, Radio>,
  songId: string,
  tier: QueueTier,
): RendererQueueTransition<Song, Radio> | null {
  if (tier === "user") {
    return transitionRemoveFromUserQueue(songlist, songId);
  }
  return transitionRemoveFromContextQueue(songlist, songId);
}

export function transitionUpdatePrevNextFlags<
  Song extends RendererQueueSong,
  Radio,
>(
  songlist: RendererSongList<Song, Radio>,
  loopState: RendererLoopState,
): { hasPrev: boolean; hasNext: boolean } {
  return {
    hasPrev: hasPrevEffectiveSong(songlist),
    hasNext: hasNextEffectiveSong(songlist, loopState),
  };
}
