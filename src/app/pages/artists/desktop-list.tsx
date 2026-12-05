import { memo } from "react";
import { useTranslation } from "react-i18next";
import { useSearchParams } from "react-router-dom";
import { ShadowHeader } from "@/app/components/album/shadow-header";
import { ArtistGridCard } from "@/app/components/artist/artist-grid-card";
import { ArtistsFallback } from "@/app/components/fallbacks/artists.tsx";
import {
  FavoritesFilterMenu,
  useFavoritesFilter,
} from "@/app/components/favorites/library-filter";
import { GridViewWrapper } from "@/app/components/grid-view-wrapper";
import { HeaderTitle } from "@/app/components/header-title";
import ListWrapper from "@/app/components/list-wrapper";
import { MainViewTypeSelector } from "@/app/components/main-grid";
import { ExpandableSearchInput } from "@/app/components/search/expandable-input";
import { DataTableList } from "@/app/components/ui/data-table-list";
import { useLibraryFavorites } from "@/app/hooks/use-library-favorites";
import { useIsMobile } from "@/app/hooks/use-mobile";
import { useSongList } from "@/app/hooks/use-song-list";
import { artistsColumns } from "@/app/tables/artists-columns";
import { offlineData, useOfflineQuery } from "@/lib/offlineQueryClient";
import { subsonic } from "@/service/subsonic";
import { useAppArtistsViewType } from "@/store/app.store";
import { usePlayerActions } from "@/store/player.store";
import { ColumnFilter } from "@/types/columnFilter";
import { ISimilarArtist } from "@/types/responses/artist";
import { queryKeys } from "@/utils/queryKeys";
import { matchesAllTokens, tokenizeQuery } from "@/utils/search";

const MemoShadowHeader = memo(ShadowHeader);
const MemoHeaderTitle = memo(HeaderTitle);
const MemoViewTypeSelector = memo(MainViewTypeSelector);
const MemoDataTableList = memo(DataTableList) as typeof DataTableList;
const MemoListWrapper = memo(ListWrapper);

export default function DesktopArtistsList() {
  const { t } = useTranslation();
  const { getArtistAllSongs } = useSongList();
  const { setSongList } = usePlayerActions();
  const isMobile = useIsMobile();
  const {
    artistsPageViewType,
    setArtistsPageViewType,
    isTableView,
    isGridView,
  } = useAppArtistsViewType();

  const columns = artistsColumns();
  const artistColumnFilter: ColumnFilter[] | undefined = isMobile
    ? (["index", "name", "starred"] as ColumnFilter[])
    : undefined;

  const [params] = useSearchParams();
  const tokens = tokenizeQuery(params.get("query") ?? "");
  const { favoritesOnly } = useFavoritesFilter();
  const favorites = useLibraryFavorites(favoritesOnly);
  const { data: allArtists, isLoading } = useOfflineQuery(
    [...queryKeys.artist.all],
    subsonic.artists.getAll,
    { offlineFn: offlineData.artists },
  );

  async function handlePlayArtistRadio(artist: ISimilarArtist) {
    const songList = await getArtistAllSongs(artist.name);

    if (songList) setSongList(songList, 0, false, undefined, artist.name);
  }

  const artists = (
    favoritesOnly ? (favorites.data?.artist ?? []) : (allArtists ?? [])
  )
    .filter(
      (artist) =>
        tokens.length === 0 || matchesAllTokens(tokens, [artist.name]),
    )
    .sort((a, b) => a.name.localeCompare(b.name));

  if (favoritesOnly ? favorites.isLoading : isLoading)
    return <ArtistsFallback />;

  return (
    <div className="w-full min-h-content">
      <MemoShadowHeader
        showGlassEffect={false}
        fixed={false}
        className="relative w-full justify-between items-center"
      >
        <MemoHeaderTitle title={t("sidebar.artists")} count={artists.length} />

        <div className="flex items-center gap-2">
          <ExpandableSearchInput keepFilters placeholder={t("common.search")} />
          <FavoritesFilterMenu />
          <MemoViewTypeSelector
            viewType={artistsPageViewType}
            setViewType={setArtistsPageViewType}
            betaMode="grid"
          />
        </div>
      </MemoShadowHeader>

      {isTableView && (
        <div className="w-full">
          <MemoDataTableList
            columns={columns}
            data={artists}
            handlePlaySong={(row) => handlePlayArtistRadio(row.original)}
            columnFilter={artistColumnFilter}
            allowRowSelection={false}
            dataType="artist"
            noRowsMessage={t(
              favoritesOnly ? "favorites.noArtists" : "common.noResults",
            )}
          />
        </div>
      )}

      {isGridView && (
        <MemoListWrapper className="pt-shadow-header-distance px-0">
          {artists.length === 0 && (
            <p className="py-16 text-center text-muted-foreground">
              {t(favoritesOnly ? "favorites.noArtists" : "common.noResults")}
            </p>
          )}
          <GridViewWrapper
            list={artists}
            data-testid="artists-grid"
            type="artists"
          >
            {(artist) => <ArtistGridCard artist={artist} />}
          </GridViewWrapper>
        </MemoListWrapper>
      )}
    </div>
  );
}
