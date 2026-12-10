import { useTranslation } from "react-i18next";
import { OptionsButtons } from "@/app/components/options/buttons";
import { AddToPlaylistSubMenu } from "@/app/components/song/add-to-playlist";
import {
  DropdownMenuCheckboxItem,
  DropdownMenuGroup,
  DropdownMenuSeparator,
} from "@/app/components/ui/dropdown-menu";
import { useOptions } from "@/app/hooks/use-options";
import { cacheManager } from "@/service/cache";
import {
  useAlbumTrackCoversActions,
  useAlbumUsesTrackCovers,
} from "@/store/album-track-covers.store";
import {
  useIsPinnedHomeItem,
  usePinnedHomeActions,
} from "@/store/pinned-home.store";
import { usePlayerStore } from "@/store/player.store";
import {
  useAlbumSkippedInShuffle,
  useShuffleExclusionsActions,
} from "@/store/shuffle-exclusions.store";
import { SingleAlbum } from "@/types/responses/album";

interface AlbumOptionsProps {
  album: SingleAlbum;
}

export function AlbumOptions({ album }: AlbumOptionsProps) {
  const { t } = useTranslation();
  const { playNext, playLast, addToPlaylist, createNewPlaylist } = useOptions();
  const { toggle } = usePinnedHomeActions();
  const isUserQueueEmpty = usePlayerStore(
    (state) => state.songlist.userQueue.songs.length === 0,
  );
  const isPinned = useIsPinnedHomeItem({ id: album.id, type: "album" });
  const useAlbumCoverForSongs = usePlayerStore(
    (state) => state.settings.coverArt.useAlbumCoverForSongs,
  );
  const usesTrackCovers = useAlbumUsesTrackCovers(album.id);
  const { setAlbumUsesTrackCovers } = useAlbumTrackCoversActions();
  const skippedInShuffle = useAlbumSkippedInShuffle(album.id);
  const { setAlbumSkipped } = useShuffleExclusionsActions();

  function handlePlayNext() {
    playNext(album.song, { albumId: album.id });
  }

  function handlePlayLast() {
    playLast(album.song, { albumId: album.id });
  }

  function handleAddToPlaylist(id: string) {
    const songIdToAdd = album.song.map((song) => song.id);

    addToPlaylist(id, songIdToAdd);
  }

  function handleCreateNewPlaylist() {
    const songIdToAdd = album.song.map((song) => song.id);

    createNewPlaylist(album.name, songIdToAdd);
  }

  return (
    <>
      <DropdownMenuGroup>
        <OptionsButtons.PlayNext onClick={handlePlayNext} />
        <OptionsButtons.PlayLast
          onClick={handlePlayLast}
          disabled={isUserQueueEmpty}
        />
      </DropdownMenuGroup>
      <DropdownMenuSeparator />
      <OptionsButtons.AddToPlaylistOption variant="dropdown">
        <AddToPlaylistSubMenu
          type="dropdown"
          newPlaylistFn={handleCreateNewPlaylist}
          addToPlaylistFn={handleAddToPlaylist}
        />
      </OptionsButtons.AddToPlaylistOption>
      <DropdownMenuSeparator />
      <DropdownMenuGroup>
        <OptionsButtons.DownloadAlbum
          onClick={() => cacheManager.cacheAlbum(album.id)}
        />
      </DropdownMenuGroup>
      <DropdownMenuSeparator />
      <DropdownMenuGroup>
        {isPinned ? (
          <OptionsButtons.UnpinItem
            onClick={() => toggle({ id: album.id, type: "album" })}
          />
        ) : (
          <OptionsButtons.PinItem
            onClick={() => toggle({ id: album.id, type: "album" })}
          />
        )}
      </DropdownMenuGroup>
      <DropdownMenuSeparator />
      <DropdownMenuGroup>
        <DropdownMenuCheckboxItem
          checked={skippedInShuffle}
          onCheckedChange={(checked) =>
            setAlbumSkipped(album.id, checked === true)
          }
        >
          {t("options.skipInShuffle")}
        </DropdownMenuCheckboxItem>
        {useAlbumCoverForSongs && (
          <DropdownMenuCheckboxItem
            checked={usesTrackCovers}
            onCheckedChange={(checked) =>
              setAlbumUsesTrackCovers(album.id, checked === true)
            }
          >
            {t("options.alwaysUseTrackCovers")}
          </DropdownMenuCheckboxItem>
        )}
      </DropdownMenuGroup>
    </>
  );
}
