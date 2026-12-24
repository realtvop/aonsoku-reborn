import { useQuery } from "@tanstack/react-query";
import {
  getOfflineAlbumDetail,
  getOfflineArtistDetail,
  useDetailQuery,
} from "@/lib/offlineQueryClient";
import { subsonic } from "@/service/subsonic";
import { useIsOnline } from "@/store/cache.store";
import { queryKeys } from "@/utils/queryKeys";

export const useGetAlbum = (albumId: string) =>
  useDetailQuery(
    [...queryKeys.album.single, albumId],
    () => subsonic.albums.getOne(albumId),
    {
      enabled: !!albumId,
      offlineFn: () => getOfflineAlbumDetail(albumId),
      isEmpty: (album) => !album || !!album.songsUnavailable,
    },
  );

export const useGetAlbumInfo = (albumId: string) => {
  const isOnline = useIsOnline();

  return useQuery({
    queryKey: [...queryKeys.album.info, albumId],
    queryFn: () => subsonic.albums.getInfo(albumId),
    enabled: !!albumId && isOnline,
  });
};

export const useGetArtistAlbums = (artistId: string) =>
  useDetailQuery(
    [...queryKeys.album.moreAlbums, artistId],
    () => subsonic.artists.getOne(artistId),
    {
      enabled: !!artistId,
      offlineFn: () => getOfflineArtistDetail(artistId),
    },
  );
