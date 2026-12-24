import { useEffect } from "react";
import { useSearchParams } from "react-router-dom";
import { useFavoritesFilter } from "@/app/components/favorites/library-filter";
import { useLibraryFavorites } from "@/app/hooks/use-library-favorites";
import {
  getOfflineAlbumsList,
  useOfflineInfiniteQuery,
} from "@/lib/offlineQueryClient";
import {
  albumSearch,
  getAlbumList,
  getArtistDiscography,
} from "@/queries/albums";
import { getPreferenceValue, setPreferenceValue } from "@/store/native-storage";
import { AlbumListType } from "@/types/responses/album";
import {
  AlbumsFilters,
  AlbumsSearchParams,
  PersistedAlbumListKeys,
  YearFilter,
  YearSortOptions,
} from "@/utils/albumsFilter";
import { queryKeys } from "@/utils/queryKeys";
import { SearchParamsHandler } from "@/utils/searchParamsHandler";

export function useAlbumsListModel() {
  const [searchParams, setSearchParams] = useSearchParams();
  const { favoritesOnly: fromUrl } = useFavoritesFilter();
  const storedFilter = getPreferenceValue(PersistedAlbumListKeys.MainFilter);
  const legacyFilter =
    searchParams.get(AlbumsSearchParams.MainFilter) === AlbumsFilters.Starred ||
    (!searchParams.has(AlbumsSearchParams.MainFilter) &&
      storedFilter === AlbumsFilters.Starred);
  const favoritesOnly =
    fromUrl ||
    legacyFilter ||
    (!searchParams.has("favoritesOnly") &&
      getPreferenceValue(PersistedAlbumListKeys.FavoritesOnly) === "true");
  const favorites = useLibraryFavorites(favoritesOnly);

  useEffect(() => {
    if (!legacyFilter) return;
    if (storedFilter === AlbumsFilters.Starred) {
      setPreferenceValue(PersistedAlbumListKeys.FavoritesOnly, "true");
      setPreferenceValue(
        PersistedAlbumListKeys.MainFilter,
        AlbumsFilters.RecentlyAdded,
      );
    }
    setSearchParams(
      (params) => {
        const next = new URLSearchParams(params);
        next.set(AlbumsSearchParams.MainFilter, AlbumsFilters.RecentlyAdded);
        next.set("favoritesOnly", "true");
        return next;
      },
      { replace: true },
    );
  }, [legacyFilter, setSearchParams, storedFilter]);
  const { getSearchParam } = new SearchParamsHandler(searchParams);
  const defaultOffset = 128;
  const oldestYear = "0001";
  const currentYear = new Date().getFullYear().toString();

  const requestedFilter = getSearchParam<AlbumListType>(
    AlbumsSearchParams.MainFilter,
    AlbumsFilters.RecentlyAdded,
  );
  const currentFilter =
    requestedFilter === AlbumsFilters.Starred
      ? AlbumsFilters.RecentlyAdded
      : requestedFilter;
  const yearFilter = getSearchParam<YearFilter>(
    AlbumsSearchParams.YearFilter,
    YearSortOptions.Oldest,
  );
  const genre = getSearchParam<string>(AlbumsSearchParams.Genre, "");
  const artistId = getSearchParam<string>(AlbumsSearchParams.ArtistId, "");
  const query = getSearchParam<string>(AlbumsSearchParams.Query, "");

  function getYearRange() {
    if (yearFilter === YearSortOptions.Oldest) {
      return [oldestYear, currentYear];
    } else {
      return [currentYear, oldestYear];
    }
  }

  const [fromYear, toYear] = getYearRange();

  const fetchAlbums = async ({ pageParam = 0 }) => {
    if (favoritesOnly) {
      const albums = await getOfflineAlbumsList({
        currentFilter,
        yearFilter,
        genre,
        artistId,
        query,
        source: favorites.data?.album ?? [],
      });
      return { albums, nextOffset: null, albumsCount: albums.length };
    }
    if (artistId !== "") {
      return getArtistDiscography(artistId);
    }

    if (query !== "") {
      return albumSearch({
        query,
        count: defaultOffset,
        offset: pageParam,
      });
    }

    return getAlbumList({
      type: currentFilter,
      size: defaultOffset,
      offset: pageParam,
      fromYear,
      toYear,
      genre,
    });
  };

  function enableMainQuery() {
    if (currentFilter === AlbumsFilters.ByGenre && genre === "") return false;

    return true;
  }

  const { data, fetchNextPage, hasNextPage, isLoading, isFetchingNextPage } =
    useOfflineInfiniteQuery(
      [
        ...queryKeys.album.all,
        currentFilter,
        yearFilter,
        genre,
        artistId,
        query,
        favoritesOnly,
        favorites.dataUpdatedAt,
      ],
      ({ pageParam }) => fetchAlbums({ pageParam }),
      {
        initialPageParam: 0,
        getNextPageParam: (lastPage) => lastPage.nextOffset,
        enabled: enableMainQuery() && (!favoritesOnly || !favorites.isLoading),
        isEmpty: ({ albums }) => albums.length === 0,
        table: "albums",
        offlineFn: async () => {
          const albums = await getOfflineAlbumsList({
            currentFilter,
            yearFilter,
            genre,
            artistId,
            query,
            source: favoritesOnly ? (favorites.data?.album ?? []) : undefined,
          });

          return {
            albums,
            nextOffset: null,
            albumsCount: albums.length,
          };
        },
      },
    );

  function getAlbums() {
    if (!data) return { albums: [], albumsCount: 0 };

    const albums = data.pages.flatMap((page) => page.albums);
    const albumsCount = data.pages[data.pages.length - 1].albumsCount;

    return {
      albums,
      albumsCount,
    };
  }

  const { albums, albumsCount } = getAlbums();

  const isEmpty = albums.length === 0 || !data;

  return {
    isLoading: isLoading || (favoritesOnly && favorites.isLoading),
    favoritesOnly,
    isEmpty,
    albums,
    albumsCount,
    fetchNextPage,
    hasNextPage: !!hasNextPage,
    isFetchingNextPage,
  };
}
