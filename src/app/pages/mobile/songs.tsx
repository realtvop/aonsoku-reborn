import { EllipsisVertical, SearchIcon, SortAscIcon } from "lucide-react";
import { useCallback, useState } from "react";
import { useTranslation } from "react-i18next";
import { useSearchParams } from "react-router-dom";
import { useFavoritesFilter } from "@/app/components/favorites/library-filter";
import { MobilePageHeader } from "@/app/components/header/mobile-page-header";
import { InfiniteScroll } from "@/app/components/infinite-scroll";
import { LibraryPlaybackRow } from "@/app/components/library/playback-row";
import { FavoriteMark } from "@/app/components/mobile/mobile-media-list";
import { MobileSearchBar } from "@/app/components/mobile/search-bar";
import { MobileSortDrawer } from "@/app/components/mobile/sort-drawer";
import { SongMenuOptions } from "@/app/components/song/menu-options";
import { CachedIndicator } from "@/app/components/table/cached-indicator";
import { CoverImage } from "@/app/components/table/cover-image";
import { Button } from "@/app/components/ui/button";
import {
  DropdownMenu,
  DropdownMenuContent,
  DropdownMenuTrigger,
} from "@/app/components/ui/dropdown-menu";
import { Skeleton } from "@/app/components/ui/skeleton";
import { useLibraryFavorites } from "@/app/hooks/use-library-favorites";
import {
  refuseUnavailableSong,
  useIsSongAvailable,
} from "@/app/hooks/use-song-availability";
import { useTotalSongs } from "@/app/hooks/use-total-songs";
import {
  getOfflineSongsList,
  useOfflineInfiniteQuery,
} from "@/lib/offlineQueryClient";
import { getArtistAllSongs, songsSearch } from "@/queries/songs";
import { subsonic } from "@/service/subsonic";
import { useIsCurrentPlaying, usePlayerActions } from "@/store/player.store";
import { ISong } from "@/types/responses/song";
import {
  AlbumsSearchParams,
  SongsOrderByOptions,
  SortOptions,
} from "@/utils/albumsFilter";
import { cn } from "@/lib/utils";
import { LIST_QUEUE_LIMIT } from "@/utils/list-playback";
import { queryKeys } from "@/utils/queryKeys";
import { SearchParamsHandler } from "@/utils/searchParamsHandler";

const DEFAULT_OFFSET = 100;

type SongsPage = Awaited<ReturnType<typeof songsSearch>>;

function MobileSongsFallback() {
  const { t } = useTranslation();
  return (
    <div className="w-full flex flex-col">
      <MobilePageHeader
        variant="sub"
        title={t("sidebar.songs")}
        transparentTheme="default"
      />
      <div className="flex flex-col">
        <div className="px-4 py-4 flex items-center justify-between">
          <div className="flex flex-col">
            <Skeleton id="detail-page-title" className="h-8 w-32 mb-1" />
            <Skeleton className="h-3 w-16" />
          </div>
          <div className="flex gap-1">
            <Skeleton className="size-10 rounded-md" />
            <Skeleton className="size-10 rounded-md" />
          </div>
        </div>
        {Array.from({ length: 12 }).map((_, i) => (
          <div key={i} className="flex items-center gap-3 px-4 py-2">
            <Skeleton className="size-12 rounded shadow shrink-0" />
            <div className="flex-1 space-y-2">
              <Skeleton className="h-4 w-3/4" />
              <Skeleton className="h-3 w-1/2" />
            </div>
            <Skeleton className="size-10 rounded-md" />
          </div>
        ))}
      </div>
    </div>
  );
}

export default function MobileSongsList() {
  const { t } = useTranslation();
  const { favoritesOnly } = useFavoritesFilter();
  const favorites = useLibraryFavorites(favoritesOnly);
  const [searchParams] = useSearchParams();
  const { getSearchParam } = new SearchParamsHandler(searchParams);
  const { setSongList } = usePlayerActions();
  const { data: songCountData } = useTotalSongs();

  const [searchOpen, setSearchOpen] = useState(false);
  const [sortOpen, setSortOpen] = useState(false);
  const handleSearchOpenChange = useCallback(
    (v: boolean) => setSearchOpen(v),
    [],
  );

  const filter = getSearchParam<string>(AlbumsSearchParams.MainFilter, "");
  const query = getSearchParam<string>(AlbumsSearchParams.Query, "");
  const artistId = getSearchParam<string>(AlbumsSearchParams.ArtistId, "");
  const artistName = getSearchParam<string>(AlbumsSearchParams.ArtistName, "");
  const orderBy = getSearchParam<SongsOrderByOptions>(
    "orderBy",
    SongsOrderByOptions.LastAdded,
  );
  const sort = getSearchParam<SortOptions>("sort", SortOptions.Desc);

  const filterByArtist = artistId !== "" && artistName !== "";

  async function fetchSongs({ pageParam = 0 }) {
    if (favoritesOnly) {
      const songs = await getOfflineSongsList({
        filter,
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
      query: query,
      songCount: DEFAULT_OFFSET,
      songOffset: pageParam,
      orderBy,
      sort,
    });
  }

  const { data, fetchNextPage, hasNextPage, isFetchingNextPage, isLoading } =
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
        offlineFn: async () => ({
          songs: await getOfflineSongsList({
            filter,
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

  const songlist = data?.pages.flatMap((page) => page.songs) ?? [];

  // Play and Shuffle take the songs the page has yet to load too. Shuffling
  // the whole library takes a random sample of it, as on the native apps.
  async function loadSongsToPlay(shuffled: boolean) {
    if (!hasNextPage) return songlist;

    if (shuffled && query === "") {
      const songs = await subsonic.songs.getRandomSongs({
        size: LIST_QUEUE_LIMIT,
      });
      return songs ?? [];
    }

    if (!shuffled) {
      const { songs } = await songsSearch({
        query,
        songCount: LIST_QUEUE_LIMIT,
        songOffset: 0,
        orderBy,
        sort,
      });
      return songs;
    }

    const songs: ISong[] = [];
    let offset: number | null = 0;
    while (offset !== null) {
      // Typed here: the loop would otherwise infer it from itself.
      const page: SongsPage = await songsSearch({
        query,
        songCount: LIST_QUEUE_LIMIT,
        songOffset: offset,
        orderBy,
        sort,
      });
      if (page.songs.length === 0) break;
      songs.push(...page.songs);
      offset = page.nextOffset;
    }
    return songs;
  }

  const title = filterByArtist
    ? t("songs.list.byArtist", { artist: artistName })
    : t("sidebar.songs");

  const hasSearchFilter = query !== "";

  if (isLoading && songlist.length === 0 && !hasSearchFilter) {
    return <MobileSongsFallback />;
  }

  const songCount =
    (favoritesOnly || filterByArtist || hasSearchFilter
      ? songlist.length
      : songCountData) ?? 0;

  return (
    <div className="w-full flex flex-col">
      <MobilePageHeader
        variant="sub"
        title={title}
        transparentTheme="default"
      />
      <div className="flex flex-col pb-4">
        <div className="px-4 py-4 flex items-center justify-between">
          <div className="flex flex-col">
            <h1
              id="detail-page-title"
              className="text-2xl font-bold tracking-tight"
            >
              {title}
            </h1>
            <span className="text-xs text-muted-foreground font-medium">
              {songCount}
            </span>
          </div>
          <div className="flex items-center gap-1">
            <Button
              variant="ghost"
              size="icon"
              className="size-10"
              onClick={() => setSearchOpen(!searchOpen)}
            >
              <SearchIcon className="size-5" />
            </Button>
            <Button
              variant={favoritesOnly ? "default" : "ghost"}
              size="icon"
              className="size-10"
              onClick={() => setSortOpen(true)}
            >
              <SortAscIcon className="size-5" />
            </Button>
          </div>
        </div>
        <div className="px-4">
          <MobileSearchBar
            keepFilters
            open={searchOpen}
            onOpenChange={handleSearchOpenChange}
            placeholder={t("songs.list.search.placeholder")}
          />
        </div>
        {songlist.length > 0 && (
          <LibraryPlaybackRow
            className="px-4 pb-2"
            loadSongs={loadSongsToPlay}
            sourceName={title}
          />
        )}
        {songlist.length === 0 ? (
          <div className="flex justify-center items-center py-16">
            <p className="text-sm text-muted-foreground">
              {t(favoritesOnly ? "favorites.noSongs" : "common.noResults")}
            </p>
          </div>
        ) : (
          songlist.map((song, index) => (
            <MobileSongRow
              key={`${song.id}-${index}`}
              song={song}
              index={index}
              marksFavorite={!favoritesOnly}
              onClick={() =>
                setSongList(songlist, index, false, undefined, title)
              }
            />
          ))
        )}
        <InfiniteScroll
          fetchNextPage={fetchNextPage}
          hasNextPage={!!hasNextPage}
          isLoading={isFetchingNextPage}
        />
      </div>
      <MobileSortDrawer open={sortOpen} onOpenChange={setSortOpen} />
    </div>
  );
}

function MobileSongRow({
  song,
  index,
  marksFavorite,
  onClick,
}: {
  song: ISong;
  index: number;
  /** Favorites get a heart in the margin, unless the list is only those. */
  marksFavorite: boolean;
  onClick: () => void;
}) {
  const isCurrentPlaying = useIsCurrentPlaying(song.id);
  const isAvailable = useIsSongAvailable(song.id);
  const play = () => {
    if (!refuseUnavailableSong(song.id)) onClick();
  };

  return (
    <div
      role="button"
      tabIndex={0}
      aria-disabled={!isAvailable || undefined}
      className={cn(
        "relative flex items-center gap-3 px-4 py-2 active:bg-accent/50 transition-colors focus:outline-none focus:bg-accent/30",
        !isAvailable && "opacity-50",
      )}
      onClick={play}
      onKeyDown={(e) => {
        if (e.key === "Enter" || e.key === " ") {
          e.preventDefault();
          play();
        }
      }}
    >
      {marksFavorite && <FavoriteMark song={song} className="left-1" />}
      <CoverImage
        coverArt={song.coverArt}
        coverArtType="song"
        albumId={song.albumId}
        altText={song.title}
        size={48}
        isCurrentPlaying={isCurrentPlaying}
      />
      <div className="flex-1 min-w-0">
        <h3 className="font-medium text-sm truncate">{song.title}</h3>
        <p className="text-xs text-muted-foreground truncate">
          {song.artist} • {song.album}
        </p>
      </div>
      <div className="flex items-center gap-1">
        <CachedIndicator songId={song.id} />
        <DropdownMenu>
          <DropdownMenuTrigger asChild>
            <Button
              variant="ghost"
              size="icon"
              className="size-10"
              onClick={(e) => e.stopPropagation()}
            >
              <EllipsisVertical className="size-4" />
            </Button>
          </DropdownMenuTrigger>
          <DropdownMenuContent align="end" onClick={(e) => e.stopPropagation()}>
            <SongMenuOptions
              variant="dropdown"
              song={song}
              index={index}
              showLikeOption={true}
            />
          </DropdownMenuContent>
        </DropdownMenu>
      </div>
    </div>
  );
}
