import type { DraggableAttributes, SyntheticListenerMap } from "@dnd-kit/core";
import { useSortable } from "@dnd-kit/sortable";
import { CSS } from "@dnd-kit/utilities";
import clsx from "clsx";
import { EllipsisVertical, PlayIcon } from "lucide-react";
import { CSSProperties, forwardRef } from "react";
import { CompanionPreviewBadge } from "@/app/components/companion/preview-badge";
import { CachedImage } from "@/app/components/cover-image/cached-image";
import { CacheButton } from "@/app/components/table/cache-button";
import { CachedIndicator } from "@/app/components/table/cached-indicator";
import { ContextMenuProvider } from "@/app/components/table/context-menu";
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
import { ISong } from "@/types/responses/song";
import { convertSecondsToTime } from "@/utils/convertSecondsToTime";
import { ALBUM_ARTISTS_MAX_NUMBER } from "@/utils/multipleArtists";
import { QueueMenuOptions } from "./queue-menu-options";

interface QueueItemRowProps {
  song: ISong;
  isActive: boolean;
  onPlay: () => void;
  style?: CSSProperties;
  tier?: "context" | "user";
  queueIndex?: number;
  hideDownload?: boolean;
  hideDuration?: boolean;
  hideDropdownButton?: boolean;
  isMobile?: boolean;
}

export function SortableQueueItem({
  id,
  ...props
}: QueueItemRowProps & { id: string }) {
  const {
    attributes,
    listeners,
    setNodeRef,
    transform,
    transition,
    isDragging,
  } = useSortable({ id });

  const style: CSSProperties = {
    ...props.style,
    transform: CSS.Translate.toString(transform),
    transition: transition ?? "transform 180ms cubic-bezier(0.2, 0, 0, 1)",
    opacity: isDragging ? 0 : undefined,
  };

  return (
    <QueueItemRow
      ref={setNodeRef}
      {...props}
      style={style}
      dragAttributes={attributes}
      dragListeners={listeners}
    />
  );
}

interface InternalQueueItemRowProps extends QueueItemRowProps {
  dragAttributes?: DraggableAttributes;
  dragListeners?: SyntheticListenerMap;
  isDragOverlay?: boolean;
}

export const QueueItemRow = forwardRef<
  HTMLDivElement,
  InternalQueueItemRowProps
>(function QueueItemRow(
  {
    song,
    isActive,
    onPlay,
    style,
    dragAttributes,
    dragListeners,
    isDragOverlay,
    tier,
    queueIndex,
    hideDownload,
    hideDuration,
    hideDropdownButton,
    isMobile,
  },
  ref,
) {
  const {
    open: dropdownOpen,
    setOpen: setDropdownOpen,
    triggerProps,
  } = useTouchMenuGuard();
  const isPreview = isCompanionPreviewId(song.id);
  const isAvailable = useIsSongAvailable(song.id);
  const handlePlay = () => {
    if (!refuseUnavailableSong(song.id)) onPlay();
  };
  const showHandle = Boolean(dragListeners || isDragOverlay);

  const content = (
    <div
      ref={ref}
      data-queue-tier={tier}
      data-queue-index={queueIndex}
      data-song-id={song.id}
      className={clsx([
        "group/queuerow flex items-center w-full h-16 text-sm rounded-md px-3 gap-2",
        isDragOverlay ? "cursor-grabbing" : "cursor-pointer",
        !isDragOverlay && "hover-supported:bg-muted",
        !isAvailable && "opacity-50",
      ])}
      style={style}
      aria-disabled={!isAvailable || undefined}
      onClick={handlePlay}
      {...dragAttributes}
    >
      {/* Isolated, so the source badge stays below the queue's sticky headers. */}
      <div
        className="group/cover relative isolate w-10 h-10 flex-shrink-0 cursor-pointer"
        onClick={(e) => {
          e.stopPropagation();
          handlePlay();
        }}
      >
        <div className="w-10 h-10 bg-accent rounded overflow-hidden">
          <CachedImage
            coverArtId={song.coverArt}
            coverArtType="song"
            albumId={song.albumId}
            coverArtSize="100"
            className="w-10 h-10 rounded text-transparent object-cover"
            alt={`${song.title} - ${song.artist}`}
          />
        </div>
        <div
          className={clsx(
            "absolute inset-0 flex items-center justify-center bg-black/40 rounded",
            "opacity-0 group-hover-supported/cover:opacity-100 transition-opacity",
          )}
        >
          <PlayIcon size={16} className="text-white fill-white" />
        </div>
        <CompanionPreviewBadge songId={song.id} />
      </div>

      <div className="flex flex-col min-w-0 flex-1">
        <span className="font-semibold truncate text-sm">{song.title}</span>
        <QueueArtists song={song} />
      </div>

      <div
        className="relative flex-shrink-0 flex items-center justify-end gap-1"
        onClick={(e) => e.stopPropagation()}
        onTouchStart={(e) => e.stopPropagation()}
        onTouchMove={(e) => e.stopPropagation()}
        onTouchEnd={(e) => e.stopPropagation()}
      >
        {/* Companion previews are never cached or downloaded. */}
        {!hideDownload && !isPreview && <CachedIndicator songId={song.id} />}
        {!hideDownload && !isPreview && (
          <CacheButton songId={song.id} groupName="queuerow" />
        )}
        {!hideDuration && (
          <span
            className={clsx(
              "text-xs transition-opacity",
              !dropdownOpen && "group-hover-supported/queuerow:opacity-0",
              dropdownOpen && "opacity-0",
            )}
          >
            {convertSecondsToTime(song.duration)}
          </span>
        )}
        {!hideDropdownButton && (
          <div className="absolute inset-0 flex items-center justify-end">
            <DropdownMenu open={dropdownOpen} onOpenChange={setDropdownOpen}>
              <DropdownMenuTrigger asChild>
                <Button
                  variant="ghost"
                  size="icon"
                  className={clsx(
                    "w-8 h-8 p-1 rounded-full",
                    "data-[state=open]:opacity-100",
                    "opacity-0 group-hover-supported/queuerow:opacity-100 transition-opacity",
                    triggerProps.className,
                  )}
                  onPointerDown={triggerProps.onPointerDown}
                  onPointerMove={triggerProps.onPointerMove}
                  onPointerUp={triggerProps.onPointerUp}
                  onPointerCancel={triggerProps.onPointerCancel}
                  onClick={triggerProps.onClick}
                  onContextMenu={triggerProps.onContextMenu}
                >
                  <EllipsisVertical className="w-4 h-4" />
                </Button>
              </DropdownMenuTrigger>
              <DropdownMenuContent
                align="end"
                onClick={(e) => e.stopPropagation()}
              >
                <QueueMenuOptions
                  variant="dropdown"
                  song={song}
                  tier={tier}
                  queueIndex={queueIndex}
                />
              </DropdownMenuContent>
            </DropdownMenu>
          </div>
        )}
      </div>

      {showHandle && (
        <span
          className={clsx(
            "shrink-0 select-none touch-none transition-colors",
            isDragOverlay
              ? "cursor-grabbing text-foreground/65"
              : "cursor-grab text-foreground/35 group-hover-supported/queuerow:text-foreground/50 hover-supported:text-foreground/75 active:text-foreground/75",
            isMobile
              ? "py-4 pl-2 pr-1 -my-2 -mr-1"
              : "py-3 pl-1.5 pr-0.5 -my-2 -mr-1",
          )}
          onClick={(e) => e.stopPropagation()}
          {...dragListeners}
        >
          <QueueDragHandle
            className={isMobile ? "w-[18px] h-[18px]" : "w-4 h-4"}
          />
        </span>
      )}
    </div>
  );

  return (
    <ContextMenuProvider
      options={
        <QueueMenuOptions
          variant="context"
          song={song}
          tier={tier}
          queueIndex={queueIndex}
        />
      }
    >
      {content}
    </ContextMenuProvider>
  );
});

function QueueArtists({ song }: { song: ISong }) {
  const { artist, artists } = song;

  if (artists && artists.length > 1) {
    const names = artists
      .slice(0, ALBUM_ARTISTS_MAX_NUMBER)
      .map((a) => a.name)
      .join(", ");

    return (
      <span className="font-normal text-xs opacity-70 truncate">{names}</span>
    );
  }

  return (
    <span className="font-normal text-xs opacity-70 truncate">{artist}</span>
  );
}

function QueueDragHandle({ className }: { className?: string }) {
  return (
    <svg
      viewBox="0 0 16 16"
      fill="none"
      aria-hidden="true"
      className={className}
    >
      <path
        d="M2.5 4.5h11M2.5 8h11M2.5 11.5h11"
        stroke="currentColor"
        strokeWidth="1.5"
        strokeLinecap="round"
      />
    </svg>
  );
}
