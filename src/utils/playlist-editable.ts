import { FAVORITES_PLAYLIST_ID, Playlist } from "@/types/responses/playlist";

/**
 * Whether this account may change a playlist: never the virtual Favorite
 * Songs, otherwise the playlists it owns or those with no owner (the rule
 * every client follows).
 */
export function isPlaylistEditable(
  playlist: Pick<Playlist, "id" | "owner"> | null | undefined,
  username: string,
): boolean {
  if (!playlist || playlist.id === FAVORITES_PLAYLIST_ID) return false;
  return !playlist.owner || playlist.owner === username;
}
