import { toast } from "react-toastify";
import { endRemoteControl } from "@/app/components/remote-control/use-device-playback-actions";
import { isCompanionPreviewId } from "@/companion/preview-song";
import i18n from "@/i18n";
import { usePlayerStore } from "@/store/player.store";
import type { ISong } from "@/types/responses/song";

/**
 * Previews play only on this device: one that controls another device stops
 * controlling it first, and that device keeps playing its own music.
 */
function playHere() {
  if (endRemoteControl()) {
    toast.info(
      i18n.t("settings.crossDevice.toast.exitRemoteControl", {
        defaultValue: "Exited remote control",
      }),
    );
  }
}

/**
 * Plays a list of Companion previews from `index` through the standard
 * queue. It replaces the queue with the whole list as its context (with the
 * usual confirmation, which protects remaining user-queued songs), without a
 * source ID and named `sourceName`. The current song toggles instead. The
 * list may also hold library songs, which play as they do anywhere else.
 */
export function playCompanionPreviews(
  songs: ISong[],
  index: number,
  sourceName: string,
) {
  const song = songs[index];
  if (!song) return;

  if (songs.some(({ id }) => isCompanionPreviewId(id))) playHere();

  const { songlist, playerState, remoteControl, actions } =
    usePlayerStore.getState();
  if (
    !remoteControl.active &&
    playerState.mediaType === "song" &&
    songlist.currentSong?.id === song.id
  ) {
    actions.togglePlayPause();
    return;
  }

  actions.setSongList(songs, index, false, undefined, sourceName);
}

/** Shuffles such a list from a random song. */
export function shuffleCompanionPreviews(songs: ISong[], sourceName: string) {
  if (songs.length === 0) return;
  if (songs.some(({ id }) => isCompanionPreviewId(id))) playHere();
  usePlayerStore
    .getState()
    .actions.setSongList(songs, undefined, true, undefined, sourceName);
}

/** Adds a preview to the user queue, next or last. */
export function queueCompanionPreview(song: ISong, place: "next" | "last") {
  playHere();
  const { actions } = usePlayerStore.getState();
  if (place === "next") actions.setNextOnQueue([song]);
  else actions.setLastOnQueue([song]);
}

/** Plays a preview of the play history now, keeping the queue. */
export function playPreviewFromHistory(song: ISong) {
  playHere();
  const { actions, songlist } = usePlayerStore.getState();
  actions.setNextOnQueue([song]);
  actions.playFromUserQueue(songlist.isInUserQueue ? 1 : 0);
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
