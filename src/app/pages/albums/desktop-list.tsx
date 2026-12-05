import { useEffect } from "react";
import { useTranslation } from "react-i18next";
import { useNavigate, useSearchParams } from "react-router-dom";
import { AlbumGridCard } from "@/app/components/albums/album-grid-card";
import { AlbumRows } from "@/app/components/albums/album-list-row";
import { AlbumsHeader } from "@/app/components/albums/header";
import { AlbumsFallback } from "@/app/components/fallbacks/album-fallbacks";
import { GridViewWrapper } from "@/app/components/grid-view-wrapper";
import { InfiniteScroll } from "@/app/components/infinite-scroll";
import ListWrapper from "@/app/components/list-wrapper";
import { ROUTES } from "@/routes/routesList";
import { useAppAlbumsViewType } from "@/store/app.store";
import { getPreferenceValue, setPreferenceValue } from "@/store/native-storage";
import {
  AlbumsFilters,
  AlbumsSearchParams,
  PersistedAlbumListKeys,
} from "@/utils/albumsFilter";
import { useAlbumsListModel } from "./list.model";

export default function DesktopAlbumsList() {
  const { t } = useTranslation();
  const [searchParams] = useSearchParams();
  const navigate = useNavigate();
  const {
    isLoading,
    isEmpty,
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
    const hasArtistNameFilter = searchParams.has(AlbumsSearchParams.ArtistName);
    const hasArtistIdFilter = searchParams.has(AlbumsSearchParams.ArtistId);
    const hasGenreFilter = searchParams.has(AlbumsSearchParams.Genre);
    const hasYearFilter = searchParams.has(AlbumsSearchParams.YearFilter);

    const savedArtistName = getPreferenceValue(
      PersistedAlbumListKeys.ArtistNameFilter,
    );
    const savedArtistId = getPreferenceValue(
      PersistedAlbumListKeys.ArtistIdFilter,
    );
    const savedFilter = getPreferenceValue(PersistedAlbumListKeys.MainFilter);
    const isDiscography = savedFilter === AlbumsFilters.ByDiscography;
    const hasPersistedValues = savedArtistName && savedArtistId;
    const hasArtistFilter = hasArtistNameFilter && hasArtistIdFilter;

    if (
      hasPersistedValues &&
      !hasArtistFilter &&
      !hasMainFilter &&
      isDiscography
    ) {
      navigate(ROUTES.ALBUMS.ARTIST(savedArtistId, savedArtistName), {
        replace: true,
      });
      return;
    }

    if (hasArtistFilter) {
      const artistName = searchParams.get(AlbumsSearchParams.ArtistName) || "";
      const artistId = searchParams.get(AlbumsSearchParams.ArtistId) || "";
      setPreferenceValue(
        PersistedAlbumListKeys.MainFilter,
        AlbumsFilters.ByDiscography,
      );
      setPreferenceValue(PersistedAlbumListKeys.ArtistNameFilter, artistName);
      setPreferenceValue(PersistedAlbumListKeys.ArtistIdFilter, artistId);
    }

    const persistedYear = getPreferenceValue(PersistedAlbumListKeys.YearFilter);
    const persistedMainFilter = getPreferenceValue(
      PersistedAlbumListKeys.MainFilter,
    );
    const isByYearFilter = persistedMainFilter === AlbumsFilters.ByYear;

    if (persistedYear && !hasYearFilter && isByYearFilter) {
      navigate(ROUTES.ALBUMS.YEAR(persistedYear), { replace: true });
      return;
    }

    if (hasYearFilter) {
      const yearFilter = searchParams.get(AlbumsSearchParams.YearFilter) || "";
      setPreferenceValue(PersistedAlbumListKeys.YearFilter, yearFilter);
    }

    const savedGenre = getPreferenceValue(PersistedAlbumListKeys.GenreFilter);
    const isByGenreFilter = persistedMainFilter === AlbumsFilters.ByGenre;

    if (savedGenre && !hasMainFilter && !hasGenreFilter && isByGenreFilter) {
      navigate(ROUTES.ALBUMS.GENRE(savedGenre), { replace: true });
      return;
    }

    if (hasGenreFilter) {
      const genre = searchParams.get(AlbumsSearchParams.Genre) || "";
      setPreferenceValue(PersistedAlbumListKeys.GenreFilter, genre);
    }

    if (
      savedFilter &&
      savedFilter !== AlbumsFilters.Starred &&
      !hasMainFilter
    ) {
      navigate(ROUTES.ALBUMS.GENERIC(savedFilter), { replace: true });
    }
  }, [searchParams, navigate]);

  if (isLoading) return <AlbumsFallback />;

  return (
    <div className="w-full min-h-content">
      <AlbumsHeader albumCount={albumsCount} />

      <ListWrapper className="pt-[--shadow-header-distance] px-0">
        {isEmpty && (
          <p className="py-16 text-center text-muted-foreground">
            {t(favoritesOnly ? "favorites.noAlbums" : "common.noResults")}
          </p>
        )}
        {isListView ? (
          <div className="px-6">
            <AlbumRows albums={albums} />
          </div>
        ) : (
          <GridViewWrapper
            list={albums}
            data-testid="albums-grid"
            type="albums"
          >
            {(album) => <AlbumGridCard album={album} />}
          </GridViewWrapper>
        )}
        <InfiniteScroll
          fetchNextPage={fetchNextPage}
          hasNextPage={hasNextPage}
          isLoading={isFetchingNextPage}
        />
      </ListWrapper>
    </div>
  );
}
