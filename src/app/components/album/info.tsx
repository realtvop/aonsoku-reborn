import { Fragment } from "react/jsx-runtime";
import { CollapsibleInfo } from "@/app/components/info/collapsible-info";
import { useGetAlbumInfo } from "@/app/hooks/use-album";
import type { CompletedAlbum } from "@/app/hooks/use-source-songs";
import { SingleAlbum } from "@/types/responses/album";
import { AlbumButtons } from "./buttons";

interface AlbumInfoProps {
  album: SingleAlbum;
  /** The album with its missing songs, when a source has them. */
  completed?: CompletedAlbum | null;
}

export function AlbumInfo({ album, completed }: AlbumInfoProps) {
  const { data: albumInfo } = useGetAlbumInfo(album.id);

  const hasInfoToShow =
    albumInfo !== undefined && albumInfo.notes !== undefined;

  return (
    <Fragment>
      <AlbumButtons
        album={album}
        completed={completed}
        showInfoButton={hasInfoToShow}
      />

      {hasInfoToShow && (
        <CollapsibleInfo
          title={album.name}
          bio={albumInfo.notes}
          lastFmUrl={albumInfo.lastFmUrl}
        />
      )}
    </Fragment>
  );
}
