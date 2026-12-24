import { Heart } from "lucide-react";
import { useTranslation } from "react-i18next";
import { AddToLibraryButton } from "@/app/components/companion/add-button";
import { Button } from "@/app/components/ui/button";
import { useSongStarMutation } from "@/app/hooks/use-song-star-mutation";
import { useLibrarySongs } from "@/app/hooks/use-source-songs";
import { type AddItem, previewAddItem } from "@/companion/acquisitions";
import { cn } from "@/lib/utils";
import { useCompanionAcquisition } from "@/queries/companion";
import type { ISong } from "@/types/responses/song";

interface SlotProps {
  className?: string;
  iconClassName?: string;
}

/**
 * What a preview of a source's song shows where a library song has its
 * heart: Add to library, since only a song of the library can be a favorite,
 * and the heart of the library's own copy once that is there. Nothing for a
 * run's or folder's file.
 */
export function PreviewHeartSlot({
  song,
  ...style
}: SlotProps & { song: ISong }) {
  const item = previewAddItem(song);
  return item ? <Slot item={item} {...style} /> : null;
}

function Slot({ item, ...style }: SlotProps & { item: AddItem }) {
  const acquisition = useCompanionAcquisition(item);
  const librarySongId =
    acquisition?.state === "ready" ? acquisition.librarySongIds[0] : undefined;
  const copies = useLibrarySongs([
    { librarySongId, title: acquisition?.title ?? item.title },
  ]);
  const copy = librarySongId ? copies?.[librarySongId] : undefined;
  return copy ? (
    <CopyHeart key={copy.id} song={copy} {...style} />
  ) : (
    <AddToLibraryButton item={item} {...style} />
  );
}

function CopyHeart({
  song,
  className,
  iconClassName,
}: SlotProps & { song: ISong }) {
  const { t } = useTranslation();
  const { isStarred, toggleStar, isPending } = useSongStarMutation({
    songId: song.id,
    initialStarred: typeof song.starred === "string",
    albumId: song.albumId,
    song,
  });
  const label = t(isStarred ? "options.unlike" : "options.like");
  return (
    <Button
      type="button"
      size="icon"
      variant="ghost"
      className={cn("size-9 shrink-0 rounded-full", className)}
      disabled={isPending}
      onClick={toggleStar}
      aria-label={label}
      title={label}
      unfocusable
    >
      <Heart
        className={cn(iconClassName, isStarred && "fill-red-500 text-red-500")}
      />
    </Button>
  );
}
