import {
  isSkippedInShuffle,
  type ShuffleSkip,
  shuffleSkipApplies,
} from "@aonsoku/core/queue";
import { useShuffleExclusionsStore } from "@/store/shuffle-exclusions.store";
import type { QueueSourceId } from "@/types/playerContext";

// "Skip when shuffling" for the renderer's shuffles (Web store and the
// Electron renderer controller). Marks are the account's
// (`useShuffleExclusionsStore`); `skipInPlaylists` is this device's
// `settings.shuffle.skipInPlaylists`, passed in so the player store can
// call this without importing itself.

type SkippableSong = { readonly id: string; readonly albumId?: string | null };

let cachedSongIds: Record<string, true> | null = null;
let cachedAlbumIds: Record<string, true> | null = null;
let cachedSets: { songIds: Set<string>; albumIds: Set<string> } | null = null;

function markedSets() {
  const { songIds, albumIds } = useShuffleExclusionsStore.getState();
  if (!cachedSets || cachedSongIds !== songIds || cachedAlbumIds !== albumIds) {
    cachedSongIds = songIds;
    cachedAlbumIds = albumIds;
    cachedSets = {
      songIds: new Set(Object.keys(songIds)),
      albumIds: new Set(Object.keys(albumIds)),
    };
  }
  return cachedSets;
}

/** The current marks with this device's setting. */
export function currentShuffleSkip(skipInPlaylists: boolean): ShuffleSkip {
  return { ...markedSets(), skipInPlaylists };
}

/**
 * The songs a shuffle of `sourceId` (already normalized: Favorites is null)
 * leaves out, or undefined when it leaves none out.
 */
export function shuffleSkipPredicate<Song extends SkippableSong>(
  sourceId: QueueSourceId | undefined,
  skipInPlaylists: boolean,
): ((song: Song) => boolean) | undefined {
  if (!shuffleSkipApplies(sourceId, skipInPlaylists)) return undefined;
  const skip = currentShuffleSkip(skipInPlaylists);
  if (skip.songIds.size === 0 && skip.albumIds.size === 0) return undefined;
  return (song) => isSkippedInShuffle(song, skip);
}

/** The eligibility test for `pickRandomStartIndex` over `songs`. */
export function shuffleStartEligibility<Song extends SkippableSong>(
  songs: readonly Song[],
  isSkipped: ((song: Song) => boolean) | undefined,
): ((index: number) => boolean) | undefined {
  if (!isSkipped) return undefined;
  return (index) => !isSkipped(songs[index]);
}
