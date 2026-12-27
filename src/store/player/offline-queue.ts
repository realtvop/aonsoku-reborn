import { upcomingEntries } from "@aonsoku/core/queue";
import { isCompanionPreviewId } from "@/companion/preview-song";
import { useCacheStore } from "@/store/cache.store";
import { isAudioCached } from "@/store/cache-index.store";
import { type ISongList, LoopState } from "@/types/playerContext";

/**
 * Whether this device has no way to play the song now: the server cannot be
 * reached and no copy is kept here. Companion previews come from the Companion
 * Server instead.
 */
export function isSongUnreachable(songId: string): boolean {
  return (
    !useCacheStore.getState().status.isOnline &&
    !isCompanionPreviewId(songId) &&
    !isAudioCached(songId)
  );
}

/** The next song in playing order that plays without the server. */
export function nextReachableEntry(songlist: ISongList, loopState: LoopState) {
  if (loopState === LoopState.One) return undefined;
  return upcomingEntries({
    contextQueue: songlist.contextQueue,
    userQueue: songlist.userQueue.songs,
    isInUserQueue: songlist.isInUserQueue,
    loopState: loopState === LoopState.All ? "all" : "off",
  }).find(({ song }) => !isSongUnreachable(song.id));
}
