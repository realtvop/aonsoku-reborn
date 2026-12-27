import { useEffect, useRef } from "react";
import { useTranslation } from "react-i18next";
import { toast } from "react-toastify";
import {
  checkServerReachability,
  markServerUnreachable,
} from "@/app/hooks/use-network-status";
import { isCompanionPreviewId } from "@/companion/preview-song";
import { getNativeAudioPluginAvailability } from "@/native/audio/facade";
import { getNativeQueueController } from "@/player/queue-controller";
import { useIsOfflineMode } from "@/store/cache.store";
import { useIsAudioCached } from "@/store/cache-index.store";
import { getCurrentSong } from "@/store/player/queue-utils";
import { usePlayerStore } from "@/store/player.store";
import { logger } from "@/utils/logger";

/** How long a song waits for audio before the server is asked about it. */
const FIRST_CHECK_MS = 5_000;
const CHECK_INTERVAL_MS = 15_000;

function nativePlugin() {
  if (getNativeQueueController() === null) return null;
  const availability = getNativeAudioPluginAvailability();
  return availability.available ? availability.plugin : null;
}

/**
 * Moves the Web player on to the next song kept on this device once the server
 * cannot be reached and the current one waits for it. Electron's main process
 * does the same for its own playback: the two tell each other what they find
 * out about the server.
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
  /** One toast for each time the server goes away. */
  const announced = useRef(false);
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
    if (!isOfflineMode) announced.current = false;
    nativePlugin()
      ?.setServerReachable({ reachable: !isOfflineMode })
      .catch((err) => {
        logger.error(
          "[OfflinePlaybackObserver] setServerReachable failed",
          err,
        );
      });
  }, [isOfflineMode]);

  useEffect(() => {
    const plugin = nativePlugin();
    if (!plugin) return;
    const handles = [
      plugin.addListener("serverUnreachable", () => markServerUnreachable()),
      plugin.addListener("offlineSkip", ({ title }) => {
        toast.info(t("offline.skippedTo", { title }));
      }),
    ];
    return () => {
      for (const handle of handles) {
        handle.then((listener) => listener.remove()).catch(() => {});
      }
    };
  }, [t]);

  useEffect(() => {
    if (!waitsForServer || !isOfflineMode) return;
    const { actions, songlist } = usePlayerStore.getState();
    if (getCurrentSong(songlist)?.id !== songId) return;
    if (!actions.skipToReachableSong() || announced.current) return;
    announced.current = true;
    const song = getCurrentSong(usePlayerStore.getState().songlist);
    toast.info(t("offline.skippedTo", { title: song?.title ?? "" }));
  }, [waitsForServer, isOfflineMode, songId, t]);

  return null;
}
