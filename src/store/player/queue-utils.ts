import {
  emptyContextQueue as emptyQueue,
  getCurrentSong as currentSong,
  initSonglistState as initState,
} from "@aonsoku/core/queue";
import type { Draft } from "immer";
import { LanControlMessageType } from "@/types/lanControl";
import type { IPlayerContext, QueueSourceId } from "@/types/playerContext";
import { LoopState } from "@/types/playerContext";
import { FAVORITES_PLAYLIST_ID } from "@/types/responses/playlist";
import type { Radio } from "@/types/responses/radios";
import type { ISong } from "@/types/responses/song";

export {
  MAX_QUEUE_SIZE,
  advancePlaybackQueue,
  appendPlaybackQueueCycle,
  applyShuffleOff,
  applyShuffleOn,
  applyStarToAllLists,
  buildContextQueueSongs,
  clearSonglistState,
  dedupAgainstExisting,
  findSongTier,
  getEffectiveIndex,
  getEffectiveQueue,
  getSourceQueueIndex,
  getSourceQueueSongs,
  hasAnySongs,
  hasNextEffectiveSong,
  hasPrevEffectiveSong,
  isPlayingOneSong,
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
