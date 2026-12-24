import { useNavigate } from "react-router-dom";
import { AddPreviewMenuItem } from "@/app/components/companion/add-button";
import {
  hasSourceLinks,
  SourceLinkMenuItems,
} from "@/app/components/companion/source-track";
import { OptionsButtons } from "@/app/components/options/buttons";
import { SkipInShuffleItem } from "@/app/components/options/skip-in-shuffle-item";
import { AddToPlaylistSubMenu } from "@/app/components/song/add-to-playlist";
import { ContextMenuSeparator } from "@/app/components/ui/context-menu";
import { useOptions } from "@/app/hooks/use-options";
import { isCompanionPreviewId } from "@/companion/preview-song";
import { ROUTES } from "@/routes/routesList";
import { usePlayerActions, usePlayerStore } from "@/store/player.store";
import { type QueueTier } from "@/types/playerContext";
import { ISong } from "@/types/responses/song";

interface QueueMenuOptionsProps {
  variant: "context" | "dropdown";
  song: ISong;
  tier?: QueueTier;
  queueIndex?: number;
}

export function QueueMenuOptions({
  variant,
  song,
  tier,
  queueIndex,
}: QueueMenuOptionsProps) {
  const navigate = useNavigate();
  const { removeSongFromQueue } = usePlayerActions();
  const { playNext, playLast, createNewPlaylist, addToPlaylist, openSongInfo } =
    useOptions();
  const isUserQueueEmpty = usePlayerStore(
    (state) => state.songlist.userQueue.songs.length === 0,
  );

  // A Companion preview is not in the library: it can leave the queue or be
  // added to the library, and its links lead to its source.
  if (isCompanionPreviewId(song.id)) {
    return (
      <>
        <OptionsButtons.RemoveFromQueue
          variant={variant}
          onClick={(e) => {
            e.stopPropagation();
            removeSongFromQueue(song.id, tier);
          }}
        />
        <ContextMenuSeparator />
        <AddPreviewMenuItem song={song} variant={variant} />
        {hasSourceLinks(song) && (
          <>
            <ContextMenuSeparator />
            <SourceLinkMenuItems song={song} variant={variant} />
          </>
        )}
      </>
    );
  }

  return (
    <>
      <OptionsButtons.RemoveFromQueue
        variant={variant}
        onClick={(e) => {
          e.stopPropagation();
          removeSongFromQueue(song.id, tier, queueIndex);
        }}
      />
      {(tier === "user" || tier === undefined) && (
        <>
          <ContextMenuSeparator />
          <OptionsButtons.PlayNext
            variant={variant}
            onClick={(e) => {
              e.stopPropagation();
              playNext([song]);
            }}
          />
          <OptionsButtons.PlayLast
            variant={variant}
            disabled={isUserQueueEmpty}
            onClick={(e) => {
              e.stopPropagation();
              playLast([song]);
            }}
          />
        </>
      )}
      <ContextMenuSeparator />
      <OptionsButtons.AddToPlaylistOption variant={variant}>
        <AddToPlaylistSubMenu
          type={variant}
          newPlaylistFn={() => createNewPlaylist(song.title, song.id)}
          addToPlaylistFn={(id) => addToPlaylist(id, song.id)}
        />
      </OptionsButtons.AddToPlaylistOption>
      <ContextMenuSeparator />
      {(song.artistId || song.albumId) && (
        <>
          {song.artistId && (
            <OptionsButtons.GotoArtist
              variant={variant}
              onClick={(e) => {
                e.stopPropagation();
                navigate(ROUTES.ARTIST.PAGE(song.artistId!));
              }}
            />
          )}
          {song.albumId && (
            <OptionsButtons.GotoAlbum
              variant={variant}
              onClick={(e) => {
                e.stopPropagation();
                navigate(ROUTES.ALBUM.PAGE(song.albumId));
              }}
            />
          )}
          <ContextMenuSeparator />
        </>
      )}
      <SkipInShuffleItem variant={variant} songs={[song]} />
      <ContextMenuSeparator />
      <OptionsButtons.SongInfo
        variant={variant}
        onClick={(e) => {
          e.stopPropagation();
          openSongInfo(song.id);
        }}
      />
    </>
  );
}
