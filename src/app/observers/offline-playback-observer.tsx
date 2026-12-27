import { useEffect } from "react";
import { useTranslation } from "react-i18next";
import { toast } from "react-toastify";
import { checkServerReachability } from "@/app/hooks/use-network-status";
import { isCompanionPreviewId } from "@/companion/preview-song";
import { getNativeQueueController } from "@/player/queue-controller";
import { useIsOfflineMode } from "@/store/cache.store";
import { useIsAudioCached } from "@/store/cache-index.store";
import { getCurrentSong } from "@/store/player/queue-utils";
import { usePlayerStore } from "@/store/player.store";

/** How long a song waits for audio before the server is asked about it. */
const FIRST_CHECK_MS = 5_000;
const CHECK_INTERVAL_MS = 15_000;

/**
 * Moves the Web player on to the next song kept on this device once the server
 * cannot be reached and the current one waits for it. Electron's main process
 * does the same for its own playback.
 */
export function OfflinePlaybackObserver() {
  const { t } = useTranslation();
  const isOfflineMode = useIsOfflineMode();
  const songId = usePlayerStore((state) =>
    state.playerState.mediaType === "song"
      ? (getCurrentSong(state.songlist)?.id ?? "")
      : "",
  );
  const isWaiting = usePlayerStore(
    ({ playerState, remoteControl }) =>
      playerState.isPlaying && playerState.isBuffering && !remoteControl.active,
  );
  const isCached = useIsAudioCached(songId);
  const waitsForServer =
    isWaiting &&
    songId !== "" &&
    !isCached &&
    !isCompanionPreviewId(songId) &&
    getNativeQueueController() === null;

  useEffect(() => {
    if (!waitsForServer || isOfflineMode) return;
    let timer = setTimeout(function check() {
      checkServerReachability();
      timer = setTimeout(check, CHECK_INTERVAL_MS);
    }, FIRST_CHECK_MS);
    return () => clearTimeout(timer);
  }, [waitsForServer, isOfflineMode]);

  useEffect(() => {
    if (!waitsForServer || !isOfflineMode) return;
    const { actions, songlist } = usePlayerStore.getState();
    if (getCurrentSong(songlist)?.id !== songId) return;
    if (!actions.skipToReachableSong()) return;
    const song = getCurrentSong(usePlayerStore.getState().songlist);
    // The same toast for each skip of an outage, so they do not pile up.
    toast.info(t("offline.skippedTo", { title: song?.title ?? "" }), {
      toastId: "offline-skip",
    });
  }, [waitsForServer, isOfflineMode, songId, t]);

  return null;
}
