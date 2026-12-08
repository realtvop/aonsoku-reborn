import { toast } from "react-toastify";
import { endRemoteControl } from "@/app/components/remote-control/use-device-playback-actions";
import i18n from "@/i18n";
import { usePlayerStore } from "@/store/player.store";
import type { ISong } from "@/types/responses/song";

/**
 * Plays a list of Companion previews from `index` through the standard
 * queue. It replaces the queue with the whole list as its context (with the
 * usual confirmation, which protects remaining user-queued songs), without a
 * source ID and named `sourceName`. The current song toggles instead.
 * Previews play only on this device: one that controls another device stops
 * controlling it first, and that device keeps playing its own music.
 */
export function playCompanionPreviews(
  songs: ISong[],
  index: number,
  sourceName: string,
) {
  const song = songs[index];
  if (!song) return;

  if (endRemoteControl()) {
    toast.info(
      i18n.t("settings.crossDevice.toast.exitRemoteControl", {
        defaultValue: "Exited remote control",
      }),
    );
  }

  const { songlist, playerState, actions } = usePlayerStore.getState();
  if (
    playerState.mediaType === "song" &&
    songlist.currentSong?.id === song.id
  ) {
    actions.togglePlayPause();
    return;
  }

  actions.setSongList(songs, index, false, undefined, sourceName);
}

/** Whether the main player is playing this preview on this device. */
export function useCompanionPreviewPlaying(songId: string): boolean {
  return usePlayerStore(
    (state) =>
      !state.remoteControl.active &&
      state.playerState.mediaType === "song" &&
      state.playerState.isPlaying &&
      state.songlist.currentSong?.id === songId,
  );
}
