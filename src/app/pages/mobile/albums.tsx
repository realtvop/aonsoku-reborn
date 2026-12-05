import { SearchIcon, SortAscIcon } from "lucide-react";
import { useCallback, useEffect, useState } from "react";
import { useTranslation } from "react-i18next";
import { useNavigate, useSearchParams } from "react-router-dom";
import { AlbumGridCard } from "@/app/components/albums/album-grid-card";
import { AlbumRows } from "@/app/components/albums/album-list-row";
import { CardSkeleton } from "@/app/components/fallbacks/ui-fallbacks";
import { MobilePageHeader } from "@/app/components/header/mobile-page-header";
import { InfiniteScroll } from "@/app/components/infinite-scroll";
import { LibraryPlaybackRow } from "@/app/components/library/playback-row";
import { MobileAlbumFilterDrawer } from "@/app/components/mobile/album-filter-drawer";
import { MobileSearchBar } from "@/app/components/mobile/search-bar";
import { Button } from "@/app/components/ui/button";
import { Skeleton } from "@/app/components/ui/skeleton";
import { ROUTES } from "@/routes/routesList";
import { useAppAlbumsViewType } from "@/store/app.store";
import { getPreferenceValue } from "@/store/native-storage";
import {
  AlbumsFilters,
  AlbumsSearchParams,
  PersistedAlbumListKeys,
} from "@/utils/albumsFilter";
import { getAlbumsSongs } from "@/utils/list-playback";
import { SearchParamsHandler } from "@/utils/searchParamsHandler";
import { shuffleSongList } from "@/utils/songListFunctions";
import { useAlbumsListModel } from "../albums/list.model";

function MobileAlbumsFallback() {
  const { t } = useTranslation();
  return (
    <div className="w-full flex flex-col">
      <MobilePageHeader
        variant="sub"
        title={t("sidebar.albums")}
        transparentTheme="default"
      />
      <div className="px-4 py-4">
        <div className="flex flex-col mb-4">
          <Skeleton id="detail-page-title" className="h-8 w-32 mb-1" />
          <Skeleton className="h-3 w-16" />
        </div>
        <div className="grid grid-cols-2 gap-x-4 gap-y-6">
          {Array.from({ length: 10 }).map((_, i) => (
            <CardSkeleton key={i} />
          ))}
        </div>
      </div>
    </div>
  );
}

export default function MobileAlbumsList() {
  const { t } = useTranslation();
  const navigate = useNavigate();
  const [searchParams] = useSearchParams();
  const { getSearchParam } = new SearchParamsHandler(searchParams);
  const [searchOpen, setSearchOpen] = useState(false);
  const [filterOpen, setFilterOpen] = useState(false);
  const handleSearchOpenChange = useCallback(
    (v: boolean) => setSearchOpen(v),
    [],
  );
  const {
    isLoading,
    favoritesOnly,
    albums,
    albumsCount,
    fetchNextPage,
    hasNextPage,
    isFetchingNextPage,
  } = useAlbumsListModel();
  const { isListView } = useAppAlbumsViewType();

  useEffect(() => {
    if (
      searchParams.has("favoritesOnly") &&
      !searchParams.has(AlbumsSearchParams.MainFilter)
    )
      return;
    const hasMainFilter = searchParams.has(AlbumsSearchParams.MainFilter);
    if (hasMainFilter) return;

    const savedFilter = getPreferenceValue(PersistedAlbumListKeys.MainFilter);
    if (!savedFilter || savedFilter === AlbumsFilters.Starred) return;

    if (
      savedFilter === AlbumsFilters.ByDiscography ||
      savedFilter === AlbumsFilters.ByGenre
    ) {
      return;
    }

    if (savedFilter === AlbumsFilters.ByYear) {
      const savedYear = getPreferenceValue(PersistedAlbumListKeys.YearFilter);
      if (savedYear) {
        navigate(ROUTES.ALBUMS.YEAR(savedYear), { replace: true });
        return;
      }
    }

    navigate(ROUTES.ALBUMS.GENERIC(savedFilter), { replace: true });
  }, [searchParams, navigate]);

  const query = getSearchParam<string>(AlbumsSearchParams.Query, "");
  const hasSearchFilter = query !== "";

  // Play takes the songs of the albums the page has loaded one album after
  // the other, Shuffle those of the same albums in a random order.
  function loadAlbumSongs(shuffled: boolean) {
    return getAlbumsSongs(shuffled ? shuffleSongList(albums, 0, true) : albums);
  }

  if (isLoading && albums.length === 0 && !hasSearchFilter) {
    return <MobileAlbumsFallback />;
  }

  return (
    <div className="w-full flex flex-col">
      <MobilePageHeader
        variant="sub"
        title={t("sidebar.albums")}
        transparentTheme="default"
      />
      <div className="px-4 py-4">
        <div className="flex items-center justify-between mb-4">
          <div className="flex flex-col">
            <h1
              id="detail-page-title"
              className="text-2xl font-bold tracking-tight"
            >
              {t("sidebar.albums")}
            </h1>
            <span className="text-xs text-muted-foreground font-medium">
              {albumsCount}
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
              onClick={() => setFilterOpen(true)}
            >
              <SortAscIcon className="size-5" />
            </Button>
          </div>
        </div>
        <MobileSearchBar
          keepFilters
          open={searchOpen}
          onOpenChange={handleSearchOpenChange}
          placeholder={t("album.list.search.placeholder")}
        />
        {albums.length > 0 && (
          <LibraryPlaybackRow
            className="mb-4"
            loadSongs={loadAlbumSongs}
            sourceName={t("sidebar.albums")}
          />
        )}
        {albums.length === 0 ? (
          <div className="flex justify-center items-center py-16">
            <p className="text-sm text-muted-foreground">
              {t(favoritesOnly ? "favorites.noAlbums" : "common.noResults")}
            </p>
          </div>
        ) : isListView ? (
          // The rows pad themselves, so the covers line up with the title.
          <div className="-mx-2">
            <AlbumRows albums={albums} />
          </div>
        ) : (
          <div className="grid grid-cols-2 gap-x-4 gap-y-6">
            {albums.map((album) => (
              <AlbumGridCard key={album.id} album={album} />
            ))}
          </div>
        )}
        <InfiniteScroll
          fetchNextPage={fetchNextPage}
          hasNextPage={hasNextPage}
          isLoading={isFetchingNextPage}
        />
      </div>
      <MobileAlbumFilterDrawer open={filterOpen} onOpenChange={setFilterOpen} />
    </div>
  );
}
