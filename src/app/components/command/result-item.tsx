import { Play } from "lucide-react";
import { CachedImage } from "@/app/components/cover-image/cached-image";
import { Button } from "@/app/components/ui/button";
import { useIsSongAvailable } from "@/app/hooks/use-song-availability";
import { cn } from "@/lib/utils";
import { CoverArt } from "@/types/coverArtType";

interface ResultItemProps {
  coverArt: string;
  coverArtType: CoverArt;
  albumId?: string;
  /** Of a song result: dims it while the song cannot be played. */
  songId?: string;
  title: string;
  artist: string;
  onClick: () => void;
}

export function ResultItem({
  coverArt,
  coverArtType,
  albumId,
  songId,
  title,
  artist,
  onClick,
}: ResultItemProps) {
  const isAvailable = useIsSongAvailable(songId);

  return (
    <div
      className={cn(
        "flex w-full justify-between items-center",
        !isAvailable && "opacity-50",
      )}
    >
      <div className="flex gap-2 w-[420px]">
        <CachedImage
          coverArtId={coverArt}
          coverArtType={coverArtType}
          albumId={albumId}
          alt={`${artist} - ${title}`}
          width={40}
          height={40}
          className="aspect-square object-cover rounded shadow"
        />
        <div className="flex flex-col justify-center w-full">
          <span className="font-medium text-sm truncate w-[370px]">
            {title}
          </span>
          <span className="text-xs text-muted-foreground">{artist}</span>
        </div>
      </div>
      <div className="flex">
        <Button
          variant="outline"
          size="sm"
          className="w-7 h-7 p-[6px] rounded-full hover-supported:bg-background"
          onClick={(e) => {
            e.preventDefault();
            e.stopPropagation();
            onClick();
          }}
        >
          <Play className="w-4 h-4 fill-foreground" />
        </Button>
      </div>
    </div>
  );
}
