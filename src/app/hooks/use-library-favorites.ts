import { useQuery } from "@tanstack/react-query";
import { useMemo } from "react";
import { useTranslation } from "react-i18next";
import { libraryAccountKey } from "@/lib/library-owner";
import {
  favoriteSongsPlaylist,
  getCachedFavorites,
  getFavorites,
} from "@/service/favorites";
import { useAppStore } from "@/store/app.store";
import { useIsOnline } from "@/store/cache.store";
import { queryKeys } from "@/utils/queryKeys";

export function useLibraryFavorites(enabled = true) {
  const online = useIsOnline();
  const account = useAppStore((state) => libraryAccountKey(state.data));
  return useQuery({
    queryKey: [...queryKeys.favorites.list, "library", account, online],
    queryFn: ({ signal }) =>
      online ? getFavorites(signal) : getCachedFavorites(),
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
