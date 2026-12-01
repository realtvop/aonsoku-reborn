import { offlineData, useOfflineQuery } from "@/lib/offlineQueryClient";
import { subsonic } from "@/service/subsonic";
import { FAVORITES_PLAYLIST_ID } from "@/types/responses/playlist";
import { queryKeys } from "@/utils/queryKeys";
import { useFavoriteSongsPlaylist } from "./use-library-favorites";

export function useDisplayedPlaylists() {
  const { playlist } = useFavoriteSongsPlaylist();
  const { data } = useOfflineQuery(
    [...queryKeys.playlist.all],
    subsonic.playlists.getAll,
    { offlineFn: offlineData.playlists },
  );

  return [
    playlist,
    ...(data ?? []).filter((item) => item.id !== FAVORITES_PLAYLIST_ID),
  ];
}
