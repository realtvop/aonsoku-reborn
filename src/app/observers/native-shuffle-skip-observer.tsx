import { useEffect } from "react";
import { getNativeAudioPluginAvailability } from "@/native/audio/facade";
import { usePlayerStore } from "@/store/player.store";
import { useShuffleExclusionsStore } from "@/store/shuffle-exclusions.store";
import { getPlaybackCapabilities } from "@/utils/capabilities";
import { logger } from "@/utils/logger";

/**
 * Keeps the native (Electron main) queue's "Skip when shuffling" set in step
 * with the account's marks and this device's playlist setting, so shuffles
 * and repeat-all wraps that main runs on its own skip the same songs.
 */
export function NativeShuffleSkipObserver() {
  const songIds = useShuffleExclusionsStore((state) => state.songIds);
  const albumIds = useShuffleExclusionsStore((state) => state.albumIds);
  const skipInPlaylists = usePlayerStore(
    (state) => state.settings.shuffle.skipInPlaylists,
  );

  useEffect(() => {
    if (!getPlaybackCapabilities().supportsNativePlayback) return;
    const availability = getNativeAudioPluginAvailability();
    if (!availability.available) return;
    availability.plugin
      .setShuffleSkip({
        songIds: Object.keys(songIds),
        albumIds: Object.keys(albumIds),
        skipInPlaylists,
      })
      .catch((err) => {
        logger.error("[NativeShuffleSkipObserver] setShuffleSkip failed", err);
      });
  }, [songIds, albumIds, skipInPlaylists]);

  return null;
}
