import { memo } from "react";
import { Link } from "react-router-dom";
import { CachedImage } from "@/app/components/cover-image/cached-image";
import { ROUTES } from "@/routes/routesList";
import { Albums } from "@/types/responses/album";

type AlbumListRowProps = {
  album: Albums;
};

/**
 * An album as a row: the list layout of the native album pages, a small
 * cover beside the name and the artist.
 */
function AlbumRow({ album }: AlbumListRowProps) {
  return (
    <Link
      to={ROUTES.ALBUM.PAGE(album.id)}
      className="flex w-full items-center gap-3 rounded-lg px-2 py-1 text-left transition-colors active:bg-accent/70 hover-supported:bg-accent/50"
      data-testid="album-list-row"
    >
      <div className="relative size-11 shrink-0 overflow-hidden rounded-[5px] bg-skeleton">
        <CachedImage
          coverArtId={album.coverArt}
          coverArtType="album"
          coverArtSize="100"
          alt={album.name}
          effect="opacity"
          width="100%"
          height="100%"
          className="absolute inset-0 aspect-square h-full w-full object-cover"
        />
      </div>

      <div className="flex min-w-0 flex-1 flex-col gap-0.5">
        <span className="truncate text-[15px] font-medium leading-tight">
          {album.name}
        </span>
        <span className="truncate text-[13px] text-muted-foreground">
          {album.artist}
        </span>
      </div>
    </Link>
  );
}

export const AlbumListRow = memo(AlbumRow);

type AlbumRowsProps = {
  albums: Albums[];
};

/** The albums one below the other, for pages set to the list layout. */
export function AlbumRows({ albums }: AlbumRowsProps) {
  return (
    <div className="flex flex-col" data-testid="albums-list">
      {albums.map((album) => (
        <AlbumListRow key={album.id} album={album} />
      ))}
    </div>
  );
}
