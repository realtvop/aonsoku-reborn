import { useQuery } from "@tanstack/react-query";
import { useMemo } from "react";
import { useTranslation } from "react-i18next";
import { libraryAccountKey } from "@/lib/library-owner";
import { localThenServer } from "@/lib/offlineQueryClient";
import {
  favoriteSongsPlaylist,
  getCachedFavorites,
  getFavorites,
} from "@/service/favorites";
import { useAppStore } from "@/store/app.store";
import { useIsOnline, useLibraryCaching } from "@/store/cache.store";
import { queryKeys } from "@/utils/queryKeys";

export function useLibraryFavorites(enabled = true) {
  const online = useIsOnline();
  const libraryCaching = useLibraryCaching();
  const account = useAppStore((state) => libraryAccountKey(state.data));
  return useQuery({
    queryKey: [...queryKeys.favorites.list, "library", account, online],
    queryFn: localThenServer({
      local: getCachedFavorites,
      server: () => getFavorites(),
      isOnline: online,
      preferLocal: libraryCaching,
      isEmpty: ({ song, album, artist }) =>
        !song.length && !album?.length && !artist?.length,
    }),
    networkMode: "always",
    enabled,
  });
}

export function useFavoriteSongsPlaylist(enabled = true) {
  const { t } = useTranslation();
  const query = useLibraryFavorites(enabled);
  const title = t("favorites.playlistTitle");
  const songs = query.data?.song;
  const playlist = useMemo(
    () => favoriteSongsPlaylist(songs, title),
    [songs, title],
  );
  return { isLoading: query.isLoading, playlist };
}
