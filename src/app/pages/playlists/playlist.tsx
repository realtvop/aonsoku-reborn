import { useMemo, useState } from "react";
import { useTranslation } from "react-i18next";
import { useParams } from "react-router-dom";
import ImageHeader from "@/app/components/album/image-header";
import { PlaylistFallback } from "@/app/components/fallbacks/playlist-fallbacks";
import { MobilePageHeader } from "@/app/components/header/mobile-page-header";
import { BadgesData } from "@/app/components/header-info";
import ListWrapper from "@/app/components/list-wrapper";
import { MobileSongList } from "@/app/components/mobile/mobile-media-list";
import { PlaylistButtons } from "@/app/components/playlist/buttons";
import {
  FAVORITES_HEADER_COLOR,
  FavoritesArtwork,
} from "@/app/components/playlist/favorites-artwork";
import { RemoveSongFromPlaylistDialog } from "@/app/components/playlist/remove-song-dialog";
import { DataTable } from "@/app/components/ui/data-table";
import { useHasHover } from "@/app/hooks/use-input-mode";
import { useFavoriteSongsPlaylist } from "@/app/hooks/use-library-favorites";
import { useIsMobile } from "@/app/hooks/use-mobile";
import { usePlaylistDragOrder } from "@/app/hooks/use-playlist-drag-order";
import ErrorPage from "@/app/pages/error-page";
import { songsColumns } from "@/app/tables/songs-columns";
import {
  getOfflinePlaylistDetail,
  useOfflineQuery,
} from "@/lib/offlineQueryClient";
import { subsonic } from "@/service/subsonic";
import { useAppStore } from "@/store/app.store";
import { useIsOnline } from "@/store/cache.store";
import { usePlayerActions } from "@/store/player.store";
import { ColumnFilter } from "@/types/columnFilter";
import { FAVORITES_PLAYLIST_ID } from "@/types/responses/playlist";
import { ISong } from "@/types/responses/song";
import { convertSecondsToHumanRead } from "@/utils/convertSecondsToTime";
import { isPlaylistEditable } from "@/utils/playlist-editable";
import { queryKeys } from "@/utils/queryKeys";

const getSongId = (song: ISong) => song.id;
const getSongTitle = (song: ISong) => song.title;

export default function Playlist() {
  const { playlistId } = useParams() as { playlistId: string };
  const { t } = useTranslation();
  const isMobile = useIsMobile();
  const isFavorites = playlistId === FAVORITES_PLAYLIST_ID;
  const favorites = useFavoriteSongsPlaylist(isFavorites);
  const hasHover = useHasHover();
  const [accentColor, setAccentColor] = useState("");
  const columns = useMemo(
    () =>
      songsColumns({
        hasHover,
      }),
    [hasHover],
  );
  const { setSongList } = usePlayerActions();
  const username = useAppStore((state) => state.data.username);
  const isOnline = useIsOnline();
  const saveDraggedOrder = usePlaylistDragOrder(
    isFavorites ? undefined : playlistId,
  );

  const {
    data: realPlaylist,
    isLoading,
    isFetching,
  } = useOfflineQuery(
    [...queryKeys.playlist.single, playlistId],
    () => subsonic.playlists.getOne(playlistId),
    {
      enabled: !!playlistId && !isFavorites,
      offlineFn: () => getOfflinePlaylistDetail(playlistId),
    },
  );

  const playlist = isFavorites ? favorites.playlist : realPlaylist;
  if (isFavorites ? favorites.isLoading : isFetching || isLoading)
    return <PlaylistFallback />;
  if (!playlist) {
    return <ErrorPage status={404} statusText="Not Found" />;
  }

  const columnsToShow: ColumnFilter[] = isMobile
    ? ["title", "select"]
    : ["title", "album", "duration", "playCount", "contentType", "select"];

  const hasSongs = playlist.songCount > 0;
  const emptyMessage = t(
    isFavorites ? "favorites.noSongs" : "playlist.noSongList",
  );
  const sourceId = isFavorites ? undefined : { playlistId: playlist.id };
  const duration = convertSecondsToHumanRead(playlist.duration);

  const songCount =
    isFavorites || hasSongs
      ? t("playlist.songCount", { count: playlist.songCount })
      : null;
  const playlistDuration =
    isFavorites || hasSongs ? t("playlist.duration", { duration }) : null;

  const badges: BadgesData = [
    { content: songCount, type: "text" },
    {
      content: playlistDuration,
      type: "text",
    },
  ];

  const coverArt = playlist.songCount > 0 ? playlist.coverArt : undefined;
  const songs = playlist.entry ?? [];
  // Desktop drags rows in place; the mobile layout keeps the Edit order dialog.
  const canReorder = !isMobile && isPlaylistEditable(playlist, username);

  return (
    <div className="w-full" key={playlist.id}>
      <MobilePageHeader
        variant="sub"
        title={playlist.name}
        accentColor={isFavorites ? FAVORITES_HEADER_COLOR : accentColor}
        showSpacer={false}
      />
      <ImageHeader
        type={t("playlist.headline")}
        title={playlist.name}
        subtitle={playlist.comment}
        coverArtId={coverArt}
        coverArtType="album"
        coverArtSize="700"
        coverArtAlt={playlist.name}
        badges={badges}
        isPlaylist={true}
        customIcon={isFavorites ? <FavoritesArtwork /> : undefined}
        customColor={isFavorites ? FAVORITES_HEADER_COLOR : undefined}
        onColorExtracted={setAccentColor}
      />

      <ListWrapper>
        <PlaylistButtons playlist={playlist} />

        {isMobile ? (
          <MobileSongList
            songs={playlist.entry ?? []}
            onPlaySong={(index) =>
              setSongList(playlist.entry, index, false, sourceId, playlist.name)
            }
            emptyMessage={emptyMessage}
            marksFavorites={!isFavorites}
          />
        ) : (
          <DataTable
            columns={columns}
            data={songs}
            handlePlaySong={(row) =>
              setSongList(
                playlist.entry,
                row.index,
                false,
                sourceId,
                playlist.name,
              )
            }
            columnFilter={columnsToShow}
            noRowsMessage={emptyMessage}
            variant="modern"
            reorder={
              canReorder
                ? {
                    enabled: isOnline && songs.length > 1,
                    getItemId: getSongId,
                    getItemLabel: getSongTitle,
                    onReorder: saveDraggedOrder,
                  }
                : undefined
            }
          />
        )}

        {!isFavorites && <RemoveSongFromPlaylistDialog />}
      </ListWrapper>
    </div>
  );
}
