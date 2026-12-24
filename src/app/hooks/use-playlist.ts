import {
  getOfflinePlaylistDetail,
  useDetailQuery,
} from "@/lib/offlineQueryClient";
import { isPlaylistOrderSaving } from "@/queries/playlists";
import { subsonic } from "@/service/subsonic";
import type { PlaylistWithEntries } from "@/types/responses/playlist";
import { queryKeys } from "@/utils/queryKeys";

export const useGetPlaylist = (playlistId: string, enabled = true) =>
  useDetailQuery<PlaylistWithEntries | null>(
    [...queryKeys.playlist.single, playlistId],
    () => subsonic.playlists.getOne(playlistId),
    {
      enabled: enabled && !!playlistId,
      offlineFn: () => getOfflinePlaylistDetail(playlistId),
      canReplace: () => !isPlaylistOrderSaving(playlistId),
    },
  );
