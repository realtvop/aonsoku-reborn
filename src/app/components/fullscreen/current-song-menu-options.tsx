import { useNavigate } from "react-router-dom";
import { AddPreviewMenuItem } from "@/app/components/companion/add-button";
import {
  hasSourceLinks,
  SourceLinkMenuItems,
} from "@/app/components/companion/source-track";
import { OptionsButtons } from "@/app/components/options/buttons";
import { SkipInShuffleItem } from "@/app/components/options/skip-in-shuffle-item";
import { SleepTimerMenuOptions } from "@/app/components/player/sleep-timer-menu-options";
import { AddToPlaylistSubMenu } from "@/app/components/song/add-to-playlist";
import { SongDownloadMenuItem } from "@/app/components/song/download-menu-item";
import { DropdownMenuSeparator } from "@/app/components/ui/dropdown-menu";
import { useOptions } from "@/app/hooks/use-options";
import { isCompanionPreviewId } from "@/companion/preview-song";
import { ROUTES } from "@/routes/routesList";
import { useLibraryCaching } from "@/store/cache.store";
import { ISong } from "@/types/responses/song";

interface CurrentSongMenuOptionsProps {
  song: ISong;
}

export function CurrentSongMenuOptions({ song }: CurrentSongMenuOptionsProps) {
  const navigate = useNavigate();
  const { createNewPlaylist, addToPlaylist, openSongInfo } = useOptions();
  const libraryCaching = useLibraryCaching();

  // A Companion preview is not in the library: it can be added to it, and
  // its links lead to its source.
  if (isCompanionPreviewId(song.id)) {
    return (
      <>
        <AddPreviewMenuItem song={song} />
        <DropdownMenuSeparator />
        <SleepTimerMenuOptions />
        {hasSourceLinks(song) && (
          <>
            <DropdownMenuSeparator />
            <SourceLinkMenuItems song={song} />
          </>
        )}
      </>
    );
  }

  return (
    <>
      <OptionsButtons.AddToPlaylistOption variant="dropdown">
        <AddToPlaylistSubMenu
          type="dropdown"
          newPlaylistFn={() => createNewPlaylist(song.title, song.id)}
          addToPlaylistFn={(id) => addToPlaylist(id, song.id)}
        />
      </OptionsButtons.AddToPlaylistOption>
      <DropdownMenuSeparator />
      <SleepTimerMenuOptions />
      <DropdownMenuSeparator />
      {(song.artistId || song.albumId) && (
        <>
          {song.artistId && (
            <OptionsButtons.GotoArtist
              variant="dropdown"
              onClick={(e) => {
                e.stopPropagation();
                navigate(ROUTES.ARTIST.PAGE(song.artistId!));
              }}
            />
          )}
          {song.albumId && (
            <OptionsButtons.GotoAlbum
              variant="dropdown"
              onClick={(e) => {
                e.stopPropagation();
                navigate(ROUTES.ALBUM.PAGE(song.albumId));
              }}
            />
          )}
          <DropdownMenuSeparator />
        </>
      )}
      {libraryCaching && (
        <>
          <SongDownloadMenuItem variant="dropdown" songId={song.id} />
          <DropdownMenuSeparator />
        </>
      )}
      <SkipInShuffleItem variant="dropdown" songs={[song]} />
      <DropdownMenuSeparator />
      <OptionsButtons.SongInfo
        variant="dropdown"
        onClick={(e) => {
          e.stopPropagation();
          openSongInfo(song.id);
        }}
      />
    </>
  );
}
