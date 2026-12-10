import { Table } from "@tanstack/react-table";
import { useTranslation } from "react-i18next";
import { useNavigate } from "react-router-dom";
import { OptionsButtons } from "@/app/components/options/buttons";
import { SkipInShuffleItem } from "@/app/components/options/skip-in-shuffle-item";

import {
  ContextMenuItem,
  ContextMenuSeparator,
} from "@/app/components/ui/context-menu";
import { useOptions } from "@/app/hooks/use-options";
import { ROUTES } from "@/routes/routesList";
import { audioKey, cacheManager } from "@/service/cache";
import { useLibraryCaching } from "@/store/cache.store";
import { useCacheIndexStore } from "@/store/cache-index.store";
import { usePlayerStore } from "@/store/player.store";
import { ISong } from "@/types/responses/song";
import { AddToPlaylistSubMenu } from "./add-to-playlist";

interface SelectedSongsProps {
  table: Table<ISong>;
}

export function SelectedSongsMenuOptions({ table }: SelectedSongsProps) {
  const { t } = useTranslation();
  const navigate = useNavigate();
  const songOptions = useOptions();
  const libraryCaching = useLibraryCaching();
  const isUserQueueEmpty = usePlayerStore(
    (state) => state.songlist.userQueue.songs.length === 0,
  );

  const { rows } = table.getFilteredSelectedRowModel();
  const isSingleSelected = rows.length === 1;
  const songs = rows.map((row) => row.original);
  const firstSong = songs[0];

  function reset(action: () => void) {
    action();
    table.resetRowSelection();
  }

  async function handlePlayNext() {
    reset(() => songOptions.playNext(songs));
  }

  async function handlePlayLast() {
    reset(() => songOptions.playLast(songs));
  }

  async function handleCacheSongs() {
    const uncached = songs.filter(
      (s) => !(audioKey(s.id) in useCacheIndexStore.getState().items),
    );
    await Promise.all(
      uncached.map((s) =>
        cacheManager.cacheSong(s.id).catch(() => {
          // Best-effort: skip songs that fail to cache
        }),
      ),
    );
    reset(() => {});
  }

  async function handleRemoveCachedSongs() {
    for (const song of songs) {
      const key = audioKey(song.id);
      const isCached = key in useCacheIndexStore.getState().items;
      if (isCached) {
        await cacheManager.evictItem(key);
      }
    }
    reset(() => {});
  }

  const hasUncached = songs.some(
    (s) => !(audioKey(s.id) in useCacheIndexStore.getState().items),
  );
  const hasCached = songs.some(
    (s) => audioKey(s.id) in useCacheIndexStore.getState().items,
  );

  async function handleAddToPlaylist(id: string) {
    const songIdToAdd = songs.map((s) => s.id);

    reset(() => songOptions.addToPlaylist(id, songIdToAdd));
  }

  async function handleCreateNewPlaylist() {
    const songIdToAdd = songs.map((s) => s.id);

    reset(() => songOptions.createNewPlaylist(firstSong.title, songIdToAdd));
  }

  function handleRemoveSongsFromPlaylist() {
    const entries = rows.map((row) => ({
      index: row.index,
      songId: row.original.id,
    }));

    reset(() => songOptions.removeSongFromPlaylist(entries));
  }

  function handleSongInfoOption() {
    if (!isSingleSelected) return;

    reset(() => songOptions.openSongInfo(firstSong.id));
  }

  return (
    <>
      <OptionsButtons.PlayNext
        variant="context"
        onClick={(e) => {
          e.stopPropagation();
          handlePlayNext();
        }}
      />
      <OptionsButtons.PlayLast
        variant="context"
        disabled={isUserQueueEmpty}
        onClick={(e) => {
          e.stopPropagation();
          handlePlayLast();
        }}
      />
      <ContextMenuSeparator />
      <OptionsButtons.AddToPlaylistOption variant="context">
        <AddToPlaylistSubMenu
          type="context"
          newPlaylistFn={handleCreateNewPlaylist}
          addToPlaylistFn={handleAddToPlaylist}
        />
      </OptionsButtons.AddToPlaylistOption>
      {songOptions.canRemoveFromPlaylist && (
        <OptionsButtons.RemoveFromPlaylist
          variant="context"
          onClick={(e) => {
            e.stopPropagation();
            handleRemoveSongsFromPlaylist();
          }}
        />
      )}
      {isSingleSelected && (
        <>
          <ContextMenuSeparator />
          {(firstSong.artistId || firstSong.albumId) && (
            <>
              {firstSong.artistId && (
                <OptionsButtons.GotoArtist
                  variant="context"
                  onClick={(e) => {
                    e.stopPropagation();
                    navigate(ROUTES.ARTIST.PAGE(firstSong.artistId!));
                  }}
                />
              )}
              {firstSong.albumId && (
                <OptionsButtons.GotoAlbum
                  variant="context"
                  onClick={(e) => {
                    e.stopPropagation();
                    navigate(ROUTES.ALBUM.PAGE(firstSong.albumId));
                  }}
                />
              )}
            </>
          )}
          <ContextMenuSeparator />
          <OptionsButtons.SongInfo
            variant="context"
            onClick={(e) => {
              e.stopPropagation();
              handleSongInfoOption();
            }}
          />
        </>
      )}
      {libraryCaching && (
        <>
          <ContextMenuSeparator />
          {hasUncached && (
            <OptionsButtons.DownloadSong
              variant="context"
              onClick={(e) => {
                e.stopPropagation();
                handleCacheSongs();
              }}
            />
          )}
          {hasCached && (
            <OptionsButtons.RemoveDownload
              variant="context"
              onClick={(e) => {
                e.stopPropagation();
                handleRemoveCachedSongs();
              }}
            />
          )}
        </>
      )}
      <ContextMenuSeparator />
      <SkipInShuffleItem
        variant="context"
        songs={songs}
        onToggled={() => table.resetRowSelection()}
      />
      {rows.length > 1 && (
        <>
          <ContextMenuSeparator />
          <ContextMenuItem disabled inset>
            {t("table.menu.selectedCount", { count: rows.length })}
          </ContextMenuItem>
        </>
      )}
    </>
  );
}
