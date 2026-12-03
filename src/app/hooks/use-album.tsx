import { useQuery } from "@tanstack/react-query";
import {
  getOfflineAlbumDetail,
  getOfflineArtistDetail,
  useOfflineQuery,
} from "@/lib/offlineQueryClient";
import { subsonic } from "@/service/subsonic";
import { useIsOnline } from "@/store/cache.store";
import { queryKeys } from "@/utils/queryKeys";

export const useGetAlbum = (albumId: string) =>
  useOfflineQuery(
    [...queryKeys.album.single, albumId],
    () => subsonic.albums.getOne(albumId),
    {
      enabled: !!albumId,
      offlineFn: () => getOfflineAlbumDetail(albumId),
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
  useOfflineQuery(
    [...queryKeys.album.moreAlbums, artistId],
    () => subsonic.artists.getOne(artistId),
    {
      enabled: !!artistId,
      offlineFn: () => getOfflineArtistDetail(artistId),
    },
  );
