import type { DragEndEvent, Modifier } from "@dnd-kit/core";
import {
  closestCenter,
  DndContext,
  KeyboardSensor,
  PointerSensor,
  TouchSensor,
  useSensor,
  useSensors,
} from "@dnd-kit/core";
import {
  arrayMove,
  SortableContext,
  sortableKeyboardCoordinates,
  useSortable,
  verticalListSortingStrategy,
} from "@dnd-kit/sortable";
import { CSS } from "@dnd-kit/utilities";
import clsx from "clsx";
import { GripVertical } from "lucide-react";
import { CSSProperties } from "react";
import { CachedImage } from "@/app/components/cover-image/cached-image";
import { ISong } from "@/types/responses/song";

export interface PlaylistReorderItem {
  /** Original position + song ID, so repeated songs keep distinct keys. */
  key: string;
  song: ISong;
}

export function toReorderItems(songs: ISong[]): PlaylistReorderItem[] {
  return songs.map((song, index) => ({ key: `${index}-${song.id}`, song }));
}

const restrictToVerticalAxis: Modifier = ({ transform }) => ({
  ...transform,
  x: 0,
});

const MODIFIERS = [restrictToVerticalAxis];

interface PlaylistReorderListProps {
  items: PlaylistReorderItem[];
  /** Nothing moves while the order saves. */
  disabled?: boolean;
  onChange: (items: PlaylistReorderItem[]) => void;
  onDraggingChange: (dragging: boolean) => void;
}

export function PlaylistReorderList({
  items,
  disabled = false,
  onChange,
  onDraggingChange,
}: PlaylistReorderListProps) {
  const sensors = useSensors(
    useSensor(PointerSensor, { activationConstraint: { distance: 5 } }),
    useSensor(TouchSensor, {
      activationConstraint: { delay: 200, tolerance: 5 },
    }),
    useSensor(KeyboardSensor, {
      coordinateGetter: sortableKeyboardCoordinates,
    }),
  );

  function handleDragEnd({ active, over }: DragEndEvent) {
    onDraggingChange(false);
    if (!over || active.id === over.id) return;

    const from = items.findIndex((item) => item.key === active.id);
    const to = items.findIndex((item) => item.key === over.id);
    if (from < 0 || to < 0) return;

    onChange(arrayMove(items, from, to));
  }

  return (
    <DndContext
      sensors={sensors}
      collisionDetection={closestCenter}
      modifiers={MODIFIERS}
      onDragStart={() => onDraggingChange(true)}
      onDragCancel={() => onDraggingChange(false)}
      onDragEnd={handleDragEnd}
    >
      <SortableContext
        items={items.map((item) => item.key)}
        strategy={verticalListSortingStrategy}
        disabled={disabled}
      >
        <div className="flex flex-col gap-0.5">
          {items.map((item) => (
            <SortableSongRow key={item.key} id={item.key} song={item.song} />
          ))}
        </div>
      </SortableContext>
    </DndContext>
  );
}

function SortableSongRow({ id, song }: { id: string; song: ISong }) {
  const {
    attributes,
    listeners,
    setNodeRef,
    setActivatorNodeRef,
    transform,
    transition,
    isDragging,
  } = useSortable({ id });

  const style: CSSProperties = {
    transform: CSS.Translate.toString(transform),
    transition,
    zIndex: isDragging ? 1 : undefined,
  };

  return (
    <div
      ref={setNodeRef}
      style={style}
      className={clsx(
        "relative flex h-14 items-center gap-3 rounded-md px-2",
        isDragging ? "bg-accent shadow-lg" : "bg-background",
      )}
    >
      <button
        type="button"
        ref={setActivatorNodeRef}
        aria-label={song.title}
        className={clsx(
          "shrink-0 touch-none select-none rounded p-2 -m-1 text-muted-foreground",
          "cursor-grab active:cursor-grabbing",
          "focus-visible:outline-none focus-visible:ring-2 focus-visible:ring-ring",
        )}
        {...attributes}
        {...listeners}
      >
        <GripVertical className="h-4 w-4" />
      </button>
      <div className="h-10 w-10 shrink-0 overflow-hidden rounded bg-accent">
        <CachedImage
          coverArtId={song.coverArt}
          coverArtType="song"
          albumId={song.albumId}
          coverArtSize="100"
          className="h-10 w-10 rounded object-cover text-transparent"
          alt={`${song.title} - ${song.artist}`}
        />
      </div>
      <div className="min-w-0 flex-1">
        <p className="truncate text-sm font-medium">{song.title}</p>
        <p className="truncate text-xs text-muted-foreground">{song.artist}</p>
      </div>
    </div>
  );
}
