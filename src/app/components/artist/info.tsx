import { CollapsibleInfo } from "@/app/components/info/collapsible-info";
import { useGetArtistInfo } from "@/app/hooks/use-artist";
import { IArtist } from "@/types/responses/artist";
import { ArtistButtons } from "./buttons";

interface ArtistInfoProps {
  artist: IArtist;
}

function isArtistEmpty(artist: IArtist) {
  return artist.albumCount === undefined || artist.albumCount === 0;
}

/** The play, shuffle, like and details buttons below the artist header. */
export function ArtistActions({ artist }: ArtistInfoProps) {
  const { data: artistInfo } = useGetArtistInfo(artist.id);

  const hasInfoToShow =
    artistInfo !== undefined && artistInfo.biography !== undefined;

  return (
    <ArtistButtons
      artist={artist}
      showInfoButton={hasInfoToShow}
      isArtistEmpty={isArtistEmpty(artist)}
    />
  );
}

/**
 * The biography, which follows the albums as it does on the native apps. The
 * details button above still shows and hides it.
 */
export function ArtistBiography({ artist }: ArtistInfoProps) {
  const { data: artistInfo } = useGetArtistInfo(artist.id);

  if (artistInfo === undefined || artistInfo.biography === undefined) {
    return null;
  }

  return (
    <CollapsibleInfo
      title={artist.name}
      bio={artistInfo.biography}
      lastFmUrl={artistInfo.lastFmUrl}
      musicBrainzId={artistInfo.musicBrainzId}
      useStateInfo={!isArtistEmpty(artist)}
    />
  );
}
