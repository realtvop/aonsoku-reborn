import { useTranslation } from "react-i18next";
import { useMatches } from "react-router-dom";
import { toast } from "react-toastify";
import { resolvePlaylistSongs } from "@/app/components/playlist/playback";
import {
  getLoadedPlaylistName,
  getShownPlaylist,
  invalidatePlaylistList,
  showPlaylistChange,
} from "@/queries/playlists";
import { cacheManager } from "@/service/cache";
import { subsonic } from "@/service/subsonic";
import { useAppStore } from "@/store/app.store";
import { usePlayerActions } from "@/store/player.store";
import { usePlaylistRemoveSong } from "@/store/playlists.store";
import { useSongInfo } from "@/store/ui.store";
import type { QueueSourceId } from "@/types/playerContext";
import {
  FAVORITES_PLAYLIST_ID,
  Playlist,
  PlaylistWithEntries,
  UpdateParams,
} from "@/types/responses/playlist";
import { ISong } from "@/types/responses/song";
import { isPlaylistEditable } from "@/utils/playlist-editable";

type SongIdToAdd = Pick<UpdateParams, "songIdToAdd">["songIdToAdd"];

/** A playlist row the user picked, by its position and the song shown. */
export interface PlaylistEntryRef {
  index: number;
  songId: string;
}

export function useOptions() {
  const { t } = useTranslation();
  const { setNextOnQueue, setLastOnQueue, setSongList } = usePlayerActions();
  const { setActionData, setConfirmDialogState } = usePlaylistRemoveSong();
  const matches = useMatches();
  const { setSongId, setModalOpen } = useSongInfo();
  const username = useAppStore((state) => state.data.username);

  const isOnPlaylistPage = matches.find((route) => route.id === "playlist");
  const playlistId = isOnPlaylistPage?.params.playlistId ?? "";
  // Read when a menu opens, so it is the playlist the page shows.
  const canRemoveFromPlaylist =
    !!isOnPlaylistPage &&
    isPlaylistEditable(getShownPlaylist(playlistId), username);

  function play(
    list: ISong[],
    sourceId?: QueueSourceId | { albumId: string } | { playlistId: string },
    sourceName?: string,
  ) {
    setSongList(list, 0, false, sourceId, sourceName);
  }

  function playNext(
    list: ISong[],
    sourceId?: QueueSourceId | { albumId: string } | { playlistId: string },
  ) {
    setNextOnQueue(list, sourceId);
  }

  function playLast(
    list: ISong[],
    sourceId?: QueueSourceId | { albumId: string } | { playlistId: string },
  ) {
    setLastOnQueue(list, sourceId);
  }

  async function playPlaylist(playlist: Playlist | PlaylistWithEntries) {
    const songs = await resolvePlaylistSongs(playlist);
    if (!songs) return;

    play(
      songs,
      playlist.id === FAVORITES_PLAYLIST_ID
        ? undefined
        : { playlistId: playlist.id },
      playlist.name,
    );
  }

  // Menus close (and unmount) on click, so these never reject and report
  // the result themselves.
  async function addToPlaylist(id: string, songIdToAdd: SongIdToAdd) {
    const songIds =
      typeof songIdToAdd === "string" ? [songIdToAdd] : (songIdToAdd ?? []);
    const name = getLoadedPlaylistName(id);

    let playlist: PlaylistWithEntries | null;
    try {
      playlist = await subsonic.playlists.update({
        playlistId: id,
        songIdToAdd,
      });
    } catch (err) {
      console.warn(`[playlists] failed to add songs to ${id}:`, err);
      toast.error(t("playlist.form.addSong.toast.error"));
      return;
    }

    showPlaylistChange(id, playlist);
    toast.success(
      t("playlist.form.addSong.toast.success", {
        name: playlist?.name ?? name ?? "",
      }),
    );
    cacheManager
      .cachePlaylistAdditions(id, songIds, playlist)
      .catch((err) =>
        console.warn(`[playlists] failed to download songs of ${id}:`, err),
      );
  }

  async function createNewPlaylist(name: string, songIdToAdd: SongIdToAdd) {
    try {
      const { settingsSaved } = await subsonic.playlists.createWithDetails({
        name,
        comment: "",
        isPublic: "false",
        songIdToAdd,
      });
      invalidatePlaylistList();
      if (settingsSaved) {
        toast.success(t("playlist.form.create.toast.success"));
      } else {
        toast.error(t("playlist.form.edit.toast.error"));
      }
    } catch (err) {
      console.warn("[playlists] failed to create a playlist:", err);
      toast.error(t("playlist.form.create.toast.error"));
    }
  }

  function removeSongFromPlaylist(entries: PlaylistEntryRef[]) {
    setActionData({
      playlistId,
      songIndexes: entries.map((entry) => entry.index.toString()),
      songIds: entries.map((entry) => entry.songId),
    });
    setConfirmDialogState(true);
  }

  function openSongInfo(id: string) {
    setSongId(id);
    setModalOpen(true);
  }

  return {
    play,
    playPlaylist,
    playNext,
    playLast,
    addToPlaylist,
    createNewPlaylist,
    removeSongFromPlaylist,
    openSongInfo,
    canRemoveFromPlaylist,
    playlistId,
  };
}
