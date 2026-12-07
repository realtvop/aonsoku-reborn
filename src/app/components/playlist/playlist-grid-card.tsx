import { memo } from "react";
import { useTranslation } from "react-i18next";
import { PreviewCard } from "@/app/components/preview-card/card";
import { useHasHover } from "@/app/hooks/use-input-mode";
import { ROUTES } from "@/routes/routesList";
import { subsonic } from "@/service/subsonic";
import { usePlayerActions } from "@/store/player.store";
import { FAVORITES_PLAYLIST_ID, Playlist } from "@/types/responses/playlist";

type PlaylistCardProps = {
  playlist: Playlist;
};

/**
 * A playlist as a tile: its cover (the heart for Favorite Songs), its name and
 * how many songs it has, as on the native playlists page.
 */
function PlaylistCard({ playlist }: PlaylistCardProps) {
  const { t } = useTranslation();
  const { setSongList } = usePlayerActions();
  const hasHover = useHasHover();
  const link = ROUTES.PLAYLIST.PAGE(playlist.id);

  async function handlePlayPlaylist() {
    const response = await subsonic.playlists.getOne(playlist.id);
    if (!response || response.entry.length === 0) return;

    // Favorite Songs is not a playlist on the server, so it has no source.
    setSongList(
      response.entry,
      0,
      false,
      playlist.id === FAVORITES_PLAYLIST_ID
        ? undefined
        : { playlistId: playlist.id },
      playlist.name,
    );
  }

  return (
    <PreviewCard.Root>
      <PreviewCard.ImageWrapper link={link}>
        <PreviewCard.Image
          coverArtId={playlist.coverArt}
          coverArtType="playlist"
          alt={playlist.name}
        />
        {hasHover && playlist.songCount > 0 && (
          <PreviewCard.PlayButton onClick={handlePlayPlaylist} />
        )}
      </PreviewCard.ImageWrapper>
      <PreviewCard.InfoWrapper>
        <PreviewCard.Title link={link}>{playlist.name}</PreviewCard.Title>
        <PreviewCard.Subtitle enableLink={false}>
          {t("playlist.songCount", { count: playlist.songCount })}
        </PreviewCard.Subtitle>
      </PreviewCard.InfoWrapper>
    </PreviewCard.Root>
  );
}

export const PlaylistGridCard = memo(PlaylistCard);
