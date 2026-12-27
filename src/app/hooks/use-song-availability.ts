import { toast } from "react-toastify";
import { isCompanionPreviewId } from "@/companion/preview-song";
import i18n from "@/i18n";
import { useIsOfflineMode } from "@/store/cache.store";
import { useIsAudioCached } from "@/store/cache-index.store";
import { isSongUnreachable } from "@/store/player/offline-queue";
import { usePlayerStore } from "@/store/player.store";

/**
 * Whether the song can be played now. While the server cannot be reached only
 * songs kept on this device can, unless another device does the playing.
 */
export function useIsSongAvailable(songId: string | undefined): boolean {
  const isOfflineMode = useIsOfflineMode();
  const isCached = useIsAudioCached(songId ?? "");
  const isRemote = usePlayerStore((state) => state.remoteControl.active);

  return (
    songId === undefined ||
    !isOfflineMode ||
    isCached ||
    isRemote ||
    isCompanionPreviewId(songId)
  );
}

/** Says why a song cannot be played now. False when it can. */
export function refuseUnavailableSong(songId: string): boolean {
  if (usePlayerStore.getState().remoteControl.active) return false;
  if (!isSongUnreachable(songId)) return false;
  toast.error(i18n.t("offline.songUnavailable"));
  return true;
}
