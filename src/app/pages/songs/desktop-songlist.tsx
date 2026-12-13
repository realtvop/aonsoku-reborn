import { useTranslation } from "react-i18next";
import { useSearchParams } from "react-router-dom";
import { useFavoritesFilter } from "@/app/components/favorites/library-filter";
import { ClearFilterButton } from "@/app/components/search/clear-filter-button";
import { ExpandableSearchInput } from "@/app/components/search/expandable-input";
import { SongListLayout } from "@/app/components/song/song-list-layout";
import {
  SongsOrderByFilter,
  SongsSortFilter,
} from "@/app/components/songs/songs-filters";
import { useLibraryFavorites } from "@/app/hooks/use-library-favorites";
import { useTotalSongs } from "@/app/hooks/use-total-songs";
import {
  getOfflineSongsList,
  useOfflineInfiniteQuery,
} from "@/lib/offlineQueryClient";
import { getArtistAllSongs, songsSearch } from "@/queries/songs";
import { useIsOnline } from "@/store/cache.store";
import {
  AlbumsSearchParams,
  SongsOrderByOptions,
  SortOptions,
} from "@/utils/albumsFilter";
import { queryKeys } from "@/utils/queryKeys";
import { SearchParamsHandler } from "@/utils/searchParamsHandler";

const DEFAULT_OFFSET = 100;

export default function DesktopSongList() {
  const { t } = useTranslation();
  const { favoritesOnly } = useFavoritesFilter();
  const favorites = useLibraryFavorites(favoritesOnly);
  const [searchParams] = useSearchParams();
  const { getSearchParam } = new SearchParamsHandler(searchParams);
  const isOnline = useIsOnline();

  const filter = getSearchParam<string>(AlbumsSearchParams.MainFilter, "");
  const query = getSearchParam<string>(AlbumsSearchParams.Query, "");
  const artistId = getSearchParam<string>(AlbumsSearchParams.ArtistId, "");
  const artistName = getSearchParam<string>(AlbumsSearchParams.ArtistName, "");
  const orderBy = getSearchParam<SongsOrderByOptions>(
    "orderBy",
    SongsOrderByOptions.LastAdded,
  );
  const sort = getSearchParam<SortOptions>("sort", SortOptions.Desc);

  const searchFilterIsSet = query !== "";
  const filterByArtist = artistId !== "" && artistName !== "";
  const hasSomeFilter = favoritesOnly || searchFilterIsSet || filterByArtist;

  async function fetchSongs({ pageParam = 0 }) {
    if (favoritesOnly) {
      const songs = await getOfflineSongsList({
        query,
        artistId,
        orderBy,
        sort,
        source: favorites.data?.song ?? [],
      });
      return { songs, nextOffset: null };
    }
    if (filterByArtist) {
      return getArtistAllSongs(artistId, { orderBy, sort });
    }

    return songsSearch({
      query: searchFilterIsSet ? query : "",
      songCount: DEFAULT_OFFSET,
      songOffset: pageParam,
      orderBy,
      sort,
    });
  }

  const { data, isLoading, isFetchingNextPage, fetchNextPage, hasNextPage } =
    useOfflineInfiniteQuery(
      [
        ...queryKeys.song.all,
        filter,
        query,
        artistId,
        orderBy,
        sort,
        favoritesOnly,
        favorites.dataUpdatedAt,
      ],
      ({ pageParam }) => fetchSongs({ pageParam }),
      {
        initialPageParam: 0,
        enabled: !favoritesOnly || !favorites.isLoading,
        getNextPageParam: (lastPage) => lastPage.nextOffset,
        isEmpty: ({ songs }) => songs.length === 0,
        table: "songs",
        offlineFn: async () => ({
          songs: await getOfflineSongsList({
            query,
            artistId,
            orderBy,
            sort,
            source: favoritesOnly ? (favorites.data?.song ?? []) : undefined,
          }),
          nextOffset: null,
        }),
      },
    );

  const { data: songCountData, isLoading: songCountIsLoading } =
    useTotalSongs();

  const songlist = data?.pages.flatMap((page) => page.songs) ?? [];
  const songCount = (hasSomeFilter ? songlist.length : songCountData) ?? 0;

  const title = filterByArtist
    ? t("songs.list.byArtist", { artist: artistName })
    : t("sidebar.songs");

  return (
    <SongListLayout
      title={title}
      songCount={songCount}
      songCountLoading={!hasSomeFilter && songCountIsLoading}
      songlist={songlist}
      isLoading={isLoading || (favoritesOnly && favorites.isLoading)}
      noRowsMessage={favoritesOnly ? t("favorites.noSongs") : undefined}
      isFetchingNextPage={isFetchingNextPage}
      fetchNextPage={() => {
        if (isOnline) fetchNextPage();
      }}
      hasNextPage={hasNextPage ?? false}
      sourceName={filterByArtist ? artistName : title}
      marksFavorites={!favoritesOnly}
      headerActions={
        <>
          {filterByArtist && <ClearFilterButton />}
          <ExpandableSearchInput
            keepFilters
            placeholder={t("songs.list.search.placeholder")}
          />
          <SongsSortFilter />
          <SongsOrderByFilter />
        </>
      }
    />
  );
}
