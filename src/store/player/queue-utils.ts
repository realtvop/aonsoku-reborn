import {
  getCurrentSong as currentSong,
  emptyContextQueue as emptyQueue,
  initSonglistState as initState,
} from "@aonsoku/core/queue";
import type { Draft } from "immer";
import { LanControlMessageType } from "@/types/lanControl";
import type {
  IPlayerContext,
  ISongList,
  QueueSourceId,
} from "@/types/playerContext";
import { LoopState } from "@/types/playerContext";
import { FAVORITES_PLAYLIST_ID } from "@/types/responses/playlist";
import type { Radio } from "@/types/responses/radios";
import type { ISong } from "@/types/responses/song";

export {
  advancePlaybackQueue,
  appendPlaybackQueueCycle,
  applyShuffleOff,
  applyShuffleOn,
  applyStarToAllLists,
  buildContextQueueSongs,
  clearSonglistState,
  dedupAgainstExisting,
  dropRemovedSourceSong,
  findSongTier,
  getEffectiveIndex,
  getEffectiveQueue,
  getSourceQueueIndex,
  getSourceQueueSongs,
  hasAnySongs,
  hasNextEffectiveSong,
  hasPrevEffectiveSong,
  isPlayingOneSong,
  MAX_QUEUE_SIZE,
  rebuildContextQueueForLoopState,
  reshuffleContextForWrap,
  rotateContextQueueToNext,
  setLastOnUserQueue,
  setNextOnUserQueue,
  trimQueueToWindow,
} from "@aonsoku/core/queue";

export const MAX_USER_QUEUE_IDB_SIZE = 100;
export const emptyContextQueue = emptyQueue<ISong>;
export const getCurrentSong = currentSong<ISong, Radio>;
export const initSonglistState = initState<ISong, Radio>;

/** The song `playNextSong` moves to, when the queue already holds it. */
export function getNextEffectiveSong(songlist: ISongList): ISong | null {
  const { isInUserQueue, userQueue, contextQueue } = songlist;
  const nextInContext = contextQueue.songs[contextQueue.currentIndex + 1];
  const nextUserSong = isInUserQueue ? userQueue.songs[1] : userQueue.songs[0];
  return nextUserSong ?? nextInContext ?? null;
}

/** The song `playPrevSongNow` goes back to. */
export function getPrevEffectiveSong(songlist: ISongList): ISong | null {
  const { playedUserQueueHistory, isInUserQueue, contextQueue } = songlist;
  const lastUserSong =
    playedUserQueueHistory[playedUserQueueHistory.length - 1];
  if (lastUserSong) return lastUserSong;
  const index = isInUserQueue
    ? contextQueue.currentIndex
    : contextQueue.currentIndex - 1;
  return contextQueue.songs[index] ?? null;
}

export function resetPlaybackState(state: Draft<IPlayerContext>): void {
  state.playerState.isPlaying = false;
  state.playerState.isBuffering = false;
  state.playerProgress.progress = 0;
  state.playerProgress.bufferedProgress = 0;
  state.playerState.currentDuration = 0;
  state.songlist.isShuffleActive = false;
  state.songlist.shuffleHistory = [];
  state.songlist.shuffleStartHistory = [];
  state.playerState.loopState = LoopState.Off;
  state.playerState.hasPrev = false;
  state.playerState.hasNext = false;
}

export function normalizeSourceId(
  sourceId?:
    | QueueSourceId
    | { albumId: string }
    | { playlistId: string }
    | null,
): QueueSourceId {
  if (!sourceId) return null;
  if ("type" in sourceId) {
    if (sourceId.type === "playlist" && sourceId.id === FAVORITES_PLAYLIST_ID)
      return null;
    if (
      sourceId.type === "album" ||
      sourceId.type === "playlist" ||
      sourceId.type === "radio" ||
      sourceId.type === "artist" ||
      sourceId.type === "genre"
    ) {
      return sourceId;
    }
    return null;
  }
  if ("albumId" in sourceId) return { type: "album", id: sourceId.albumId };
  if ("playlistId" in sourceId && sourceId.playlistId !== FAVORITES_PLAYLIST_ID)
    return { type: "playlist", id: sourceId.playlistId };
  return null;
}

export function sendAddToQueueRemote(
  remoteSend: (type: LanControlMessageType, data?: unknown) => boolean,
  list: ISong[],
  position: "next" | "last",
): void {
  remoteSend(LanControlMessageType.ADD_TO_QUEUE, {
    songIds: list.map((song) => song.id),
    position,
  });
}
