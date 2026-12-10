import { useCallback } from "react";
import { toast } from "react-toastify";
import i18n from "@/i18n";
import { queryClient } from "@/lib/queryClient";
import {
  invalidatePlaylistList,
  setPlaylistOrderSaving,
} from "@/queries/playlists";
import { PlaylistChangedError } from "@/service/playlists";
import { subsonic } from "@/service/subsonic";
import type { PlaylistWithEntries } from "@/types/responses/playlist";
import type { ISong } from "@/types/responses/song";
import { queryKeys } from "@/utils/queryKeys";

interface OrderSave {
  /** The newest dropped order not sent yet. */
  pending: ISong[] | null;
  /** The playlist as the server last had it, shown again if a reload fails. */
  confirmed: PlaylistWithEntries;
}

/** One save at a time per playlist; drops made meanwhile are sent once. */
const saves = new Map<string, OrderSave>();

function detailKey(playlistId: string) {
  return [...queryKeys.playlist.single, playlistId];
}

async function reloadPlaylist(playlistId: string, save: OrderSave) {
  try {
    const playlist = await subsonic.playlists.getOne(playlistId);
    queryClient.setQueryData(detailKey(playlistId), playlist);
  } catch (err) {
    console.warn(`[playlists] failed to reload playlist ${playlistId}:`, err);
    queryClient.setQueryData(detailKey(playlistId), save.confirmed);
  }
}

async function runSaves(playlistId: string, save: OrderSave) {
  try {
    let saved: PlaylistWithEntries | null = null;

    while (save.pending) {
      const songs = save.pending;
      save.pending = null;
      saved = await subsonic.playlists.reorder(
        playlistId,
        songs.map((song) => song.id),
      );
      save.confirmed = saved ?? { ...save.confirmed, entry: songs };
    }

    // The page already shows this order; take the server's copy quietly.
    if (saved) queryClient.setQueryData(detailKey(playlistId), saved);
  } catch (error) {
    toast.error(
      i18n.t(
        error instanceof PlaylistChangedError
          ? "playlist.form.changed"
          : "playlist.reorder.toast.error",
      ),
    );
    await reloadPlaylist(playlistId, save);
  } finally {
    saves.delete(playlistId);
    setPlaylistOrderSaving(playlistId, false);
  }

  invalidatePlaylistList();
}

/**
 * Saves the songs of a playlist in a dragged order: the detail shows the
 * order at once, then `playlists.reorder` sends it. While a save runs, later
 * drops only update the detail and the newest order follows in one request.
 * A failed save shows its error and reloads the playlist from the server.
 */
function saveDraggedPlaylistOrder(playlistId: string, songs: ISong[]) {
  const key = detailKey(playlistId);
  const shown = queryClient.getQueryData<PlaylistWithEntries | null>(key);
  if (!shown) return;

  queryClient.setQueryData<PlaylistWithEntries>(key, {
    ...shown,
    entry: songs,
  });

  const running = saves.get(playlistId);
  if (running) {
    running.pending = songs;
    return;
  }

  const save: OrderSave = { pending: songs, confirmed: shown };
  saves.set(playlistId, save);
  setPlaylistOrderSaving(playlistId, true);
  runSaves(playlistId, save);
}

export function usePlaylistDragOrder(playlistId: string | undefined) {
  return useCallback(
    (songs: ISong[]) => {
      if (playlistId) saveDraggedPlaylistOrder(playlistId, songs);
    },
    [playlistId],
  );
}
