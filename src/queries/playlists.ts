import { queryClient } from "@/lib/queryClient";
import type { Playlist, PlaylistWithEntries } from "@/types/responses/playlist";
import { queryKeys } from "@/utils/queryKeys";

function playlistQueryKey(playlistId: string) {
  return [...queryKeys.playlist.single, playlistId];
}

/** The playlist list the sidebar, Playlists page and picker show. */
export function invalidatePlaylistList() {
  return queryClient.invalidateQueries({
    queryKey: queryKeys.playlist.all,
    exact: true,
  });
}

/**
 * Shows a write this device made to a playlist: its detail takes the copy
 * the service read back (re-read when there is none), and the playlist list
 * refreshes its song count, duration and cover.
 */
export function showPlaylistChange(
  playlistId: string,
  playlist: PlaylistWithEntries | null,
) {
  if (playlist) {
    queryClient.setQueryData(playlistQueryKey(playlistId), playlist);
  } else {
    queryClient.invalidateQueries({
      queryKey: playlistQueryKey(playlistId),
    });
  }
  invalidatePlaylistList();
}

/** A deleted playlist: its detail shows as missing and the list drops it. */
export function showPlaylistRemoved(playlistId: string) {
  queryClient.setQueryData(playlistQueryKey(playlistId), null);
  invalidatePlaylistList();
}

/** The detail the page shows, as last loaded. */
export function getShownPlaylist(playlistId: string) {
  return queryClient.getQueryData<PlaylistWithEntries | null>(
    playlistQueryKey(playlistId),
  );
}

/** A playlist's name from what is already loaded. */
export function getLoadedPlaylistName(playlistId: string) {
  const list = queryClient.getQueryData<Playlist[]>(queryKeys.playlist.all);
  return (
    getShownPlaylist(playlistId)?.name ??
    list?.find((playlist) => playlist.id === playlistId)?.name
  );
}
