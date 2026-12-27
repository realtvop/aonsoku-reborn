import { Disc2Icon, EllipsisVertical, Heart } from "lucide-react";
import { type KeyboardEvent, type ReactNode, startTransition } from "react";
import { useTranslation } from "react-i18next";
import { SourceSongAddButton } from "@/app/components/companion/source-track";
import { SongMenuOptions } from "@/app/components/song/menu-options";
import { CachedIndicator } from "@/app/components/table/cached-indicator";
import { CoverImage } from "@/app/components/table/cover-image";
import { TableArtists } from "@/app/components/table/song-title";
import { Button } from "@/app/components/ui/button";
import {
  DropdownMenu,
  DropdownMenuContent,
  DropdownMenuTrigger,
} from "@/app/components/ui/dropdown-menu";
import {
  refuseUnavailableSong,
  useIsSongAvailable,
} from "@/app/hooks/use-song-availability";
import { useTouchMenuGuard } from "@/app/hooks/use-touch-menu-guard";
import { isCompanionPreviewId } from "@/companion/preview-song";
import { cn } from "@/lib/utils";
import {
  useIsCurrentPlaying,
  usePlayerCurrentSong,
  usePlayerSongStarred,
} from "@/store/player.store";
import { ISong } from "@/types/responses/song";

interface MobileMediaListProps<TItem> {
  items: TItem[];
  children: (item: TItem, index: number) => ReactNode;
  emptyMessage?: string;
  className?: string;
}

export function MobileMediaList<TItem>({
  items,
  children,
  emptyMessage,
  className,
}: MobileMediaListProps<TItem>) {
  if (items.length === 0) {
    return emptyMessage ? (
      <div className="flex min-h-24 items-center justify-center px-4 text-sm text-muted-foreground">
        {emptyMessage}
      </div>
    ) : null;
  }

  return (
    <div
      data-testid="mobile-song-list"
      className={cn("flex flex-col gap-1", className)}
    >
      {items.map((item, index) => children(item, index))}
    </div>
  );
}

interface MobileSongListProps {
  songs: ISong[];
  onPlaySong: (index: number) => void;
  emptyMessage?: string;
  className?: string;
  getIndexLabel?: (song: ISong, index: number) => number;
  showDiscNumber?: boolean;
  /** Hearts favorite songs; lists of favorites leave the mark out. */
  marksFavorites?: boolean;
}

export function MobileSongList({
  songs,
  onPlaySong,
  emptyMessage,
  className,
  getIndexLabel = (_song, index) => index + 1,
  showDiscNumber = false,
  marksFavorites = true,
}: MobileSongListProps) {
  const { t } = useTranslation();

  const discNumbers = new Set(songs.map((s) => s.discNumber ?? 1));
  const hasMultipleDiscs = discNumbers.size > 1;

  if (songs.length === 0 && emptyMessage) {
    return (
      <div
        data-testid="mobile-song-list"
        className={cn("flex flex-col gap-1", className)}
      >
        <div className="flex min-h-24 items-center justify-center px-4 text-sm text-muted-foreground">
          {emptyMessage}
        </div>
      </div>
    );
  }

  return (
    <div
      data-testid="mobile-song-list"
      className={cn("flex flex-col gap-1", className)}
    >
      {songs.map((song, index) => {
        const discNum = song.discNumber ?? 1;
        const isFirstOfDisc =
          showDiscNumber &&
          hasMultipleDiscs &&
          (!songs[index - 1] || (songs[index - 1].discNumber ?? 1) !== discNum);

        return (
          <div key={`${song.id}-${index}`}>
            {isFirstOfDisc && (
              <div className="flex h-10 items-center text-muted-foreground">
                <div className="w-10 flex items-center justify-center">
                  <Disc2Icon strokeWidth={1.75} className="size-4" />
                </div>
                <span className="font-medium ml-[7px]">
                  {t("album.table.discNumber", { number: discNum })}
                </span>
              </div>
            )}
            <MobileSongRow
              song={song}
              index={index}
              indexLabel={getIndexLabel(song, index)}
              onPlaySong={onPlaySong}
              marksFavorite={marksFavorites}
            />
          </div>
        );
      })}
    </div>
  );
}

/**
 * A small red heart on a favorite song, in the row's leading margin beside the
 * cover, as on the native iOS song rows. The playing song follows the
 * player's heart at once; other rows follow their refreshed data.
 */
export function FavoriteMark({
  song,
  className,
}: {
  song: ISong;
  /** Where in the row's leading margin it goes. */
  className?: string;
}) {
  const { t } = useTranslation();
  const isCurrentSong = usePlayerCurrentSong()?.id === song.id;
  const currentSongStarred = usePlayerSongStarred();
  const isStarred = isCurrentSong ? currentSongStarred : !!song.starred;

  if (!isStarred) return null;

  return (
    <Heart
      role="img"
      aria-label={t("table.columns.favorite")}
      className={cn(
        "pointer-events-none absolute left-0.5 top-1/2 size-2 -translate-y-1/2 fill-red-500 text-red-500",
        className,
      )}
      data-testid="mobile-song-favorite"
    />
  );
}

interface MobileSongRowProps {
  song: ISong;
  index: number;
  indexLabel: number;
  onPlaySong: (index: number) => void;
  marksFavorite: boolean;
}

function MobileSongRow({
  song,
  index,
  indexLabel,
  onPlaySong,
  marksFavorite,
}: MobileSongRowProps) {
  const isCurrentPlaying = useIsCurrentPlaying(song.id);
  const { open, setOpen, triggerProps } = useTouchMenuGuard();
  const isAvailable = useIsSongAvailable(song.id);

  function play() {
    if (refuseUnavailableSong(song.id)) return;
    startTransition(() => {
      onPlaySong(index);
    });
  }

  function handleKeyDown(event: KeyboardEvent<HTMLDivElement>) {
    if (event.key === "Enter") {
      event.preventDefault();
      play();
      return;
    }

    if (event.key === "ArrowUp" || event.key === "ArrowDown") {
      event.preventDefault();
      const currentRow = event.currentTarget;
      const container = currentRow.closest('[data-testid="mobile-song-list"]');
      if (!container) return;

      const nextIndex = event.key === "ArrowUp" ? index - 1 : index + 1;
      const nextRow = container.querySelector<HTMLElement>(
        `[data-testid="mobile-song-row"][data-row-index="${nextIndex}"]`,
      );
      if (nextRow) {
        nextRow.focus();
      }
    }
  }

  return (
    <div
      role="button"
      tabIndex={0}
      data-testid="mobile-song-row"
      data-row-index={index}
      className={cn(
        "group relative flex min-h-14 w-full items-center gap-3 rounded-lg px-3 py-2 text-left transition-colors active:bg-accent/70",
        !isAvailable && "opacity-50",
      )}
      aria-disabled={!isAvailable || undefined}
      onClick={play}
      onKeyDown={handleKeyDown}
    >
      {marksFavorite && <FavoriteMark song={song} />}

      <CoverImage
        coverArt={song.coverArt}
        coverArtType="song"
        albumId={song.albumId}
        altText={`${song.artist} - ${song.title}`}
        size={40}
        isCurrentPlaying={isCurrentPlaying}
        songId={song.id}
      />

      <div className="flex min-w-0 flex-1 flex-col justify-center">
        <span className="truncate text-sm font-medium">{song.title}</span>
        <div className="flex min-w-0 items-center truncate">
          <TableArtists song={song} />
        </div>
      </div>

      <div
        className="flex shrink-0 items-center gap-1"
        onClick={(e) => e.stopPropagation()}
        onTouchStart={(e) => e.stopPropagation()}
        onTouchMove={(e) => e.stopPropagation()}
        onTouchEnd={(e) => e.stopPropagation()}
      >
        <CachedIndicator songId={song.id} />
        {isCompanionPreviewId(song.id) && <SourceSongAddButton song={song} />}
        <DropdownMenu open={open} onOpenChange={setOpen}>
          <DropdownMenuTrigger asChild>
            <Button
              variant="ghost"
              size="icon"
              className={cn(
                "size-11 shrink-0 rounded-full",
                triggerProps.className,
              )}
              aria-label="Song options"
              data-testid="mobile-song-options"
              onPointerDown={triggerProps.onPointerDown}
              onPointerMove={triggerProps.onPointerMove}
              onPointerUp={triggerProps.onPointerUp}
              onPointerCancel={triggerProps.onPointerCancel}
              onClick={triggerProps.onClick}
              onContextMenu={triggerProps.onContextMenu}
            >
              <EllipsisVertical className="size-4" />
            </Button>
          </DropdownMenuTrigger>
          <DropdownMenuContent
            align="end"
            onClick={(event) => event.stopPropagation()}
          >
            <SongMenuOptions
              variant="dropdown"
              song={song}
              index={index}
              showLikeOption={true}
            />
          </DropdownMenuContent>
        </DropdownMenu>
      </div>
    </div>
  );
}
