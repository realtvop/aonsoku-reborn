import { useSortable } from "@dnd-kit/sortable";
import { CSS } from "@dnd-kit/utilities";
import { Cell, flexRender, Row } from "@tanstack/react-table";
import clsx from "clsx";
import { GripVertical } from "lucide-react";
import {
  ComponentPropsWithoutRef,
  CSSProperties,
  memo,
  PointerEventHandler,
  ReactNode,
  Ref,
  TouchEvent,
  useMemo,
  useState,
} from "react";
import { ContextMenuProvider } from "@/app/components/table/context-menu";
import { useIsSongAvailable } from "@/app/hooks/use-song-availability";
import { usePlayerCurrentSong } from "@/store/player.store";
import { ColumnDefType } from "@/types/react-table/columnDef";

interface RowProps<TData> extends ComponentPropsWithoutRef<"div"> {
  index: number;
  row: Row<TData>;
  contextMenuOptions: ReactNode;
  isPrevRowSelected: boolean;
  isNextRowSelected: boolean;
  variant?: "classic" | "modern";
  dataType?: "song" | "artist" | "playlist" | "radio";
  rowRef?: Ref<HTMLDivElement>;
  /** A cell before the columns (the drag handle in reorder mode). */
  leading?: ReactNode;
  isDragging?: boolean;
}

const MemoContextMenuProvider = memo(ContextMenuProvider);
const MemoTableCell = memo(TableCell) as typeof TableCell;

export function TableRow<TData>({
  index,
  row,
  contextMenuOptions,
  variant,
  dataType,
  isPrevRowSelected,
  isNextRowSelected,
  rowRef,
  leading,
  isDragging = false,
  ...props
}: RowProps<TData>) {
  const currentSong = usePlayerCurrentSong();
  const [isPressed, setIsPressed] = useState(false);

  const isClassic = variant === "classic";
  const isModern = variant === "modern";

  // @ts-expect-error row type
  const songId = row.original.id as string;
  const isSongAvailable = useIsSongAvailable(songId);
  const isDimmed = dataType === "song" && !isSongAvailable;

  const isRowSongActive = useMemo(() => {
    if (dataType !== "song") return false;

    return songId === currentSong?.id;
  }, [currentSong?.id, dataType, songId]);

  function handleTouchStart(e: TouchEvent<HTMLDivElement>) {
    setIsPressed(true);
    props.onTouchStart?.(e);
  }

  function handleTouchMove(e: TouchEvent<HTMLDivElement>) {
    setIsPressed(false);
    props.onTouchMove?.(e);
  }

  function handleTouchEnd(e: TouchEvent<HTMLDivElement>) {
    setIsPressed(false);
    props.onTouchEnd?.(e);
  }

  function handleTouchCancel(e: TouchEvent<HTMLDivElement>) {
    setIsPressed(false);
    props.onTouchCancel?.(e);
  }

  return (
    <MemoContextMenuProvider options={contextMenuOptions}>
      <div
        {...props}
        ref={rowRef}
        role="row"
        tabIndex={0}
        data-test-id="table-row"
        data-row-index={index}
        aria-disabled={isDimmed || undefined}
        data-state={row.getIsSelected() && "selected"}
        onTouchStart={handleTouchStart}
        onTouchMove={handleTouchMove}
        onTouchEnd={handleTouchEnd}
        onTouchCancel={handleTouchCancel}
        className={clsx(
          "group/tablerow w-full flex flex-row",
          isModern &&
            row.getIsSelected() &&
            !isPrevRowSelected &&
            "rounded-t-md",
          isModern &&
            row.getIsSelected() &&
            !isNextRowSelected &&
            "rounded-b-md",
          isModern && !row.getIsSelected() && "rounded-md",
          "hover-supported:bg-muted md:data-[state=selected]:bg-primary/75 focus:outline-none",
          isPressed && "bg-muted",
          isClassic && "border-b",
          isRowSongActive && isModern && "row-active",
          isDimmed && "opacity-50",
          isDragging && "relative bg-accent shadow-lg",
        )}
      >
        {leading}
        {row.getVisibleCells().map((cell) => (
          <MemoTableCell key={cell.id} cell={cell} />
        ))}
      </div>
    </MemoContextMenuProvider>
  );
}

interface SortableTableRowProps<TData> extends RowProps<TData> {
  sortableId: string;
  /** Off while the table is sorted or filtered, or saving is off. */
  dragDisabled: boolean;
  handleLabel: string;
  /** Pointers that hover see the handle only on the hovered row. */
  hasHover: boolean;
}

/**
 * A row of a reorderable table. A mouse drags it from anywhere once it moves
 * a few pixels, so clicks, double-clicks and context menus still work; touch
 * and keyboard drag it from the handle.
 */
export function SortableTableRow<TData>({
  sortableId,
  dragDisabled,
  handleLabel,
  hasHover,
  style,
  ...props
}: SortableTableRowProps<TData>) {
  const {
    attributes,
    listeners,
    setNodeRef,
    setActivatorNodeRef,
    transform,
    transition,
    isDragging,
  } = useSortable({ id: sortableId, disabled: dragDisabled });

  const sortableStyle: CSSProperties = {
    ...style,
    transform: CSS.Translate.toString(transform),
    transition,
    zIndex: isDragging ? 1 : undefined,
  };

  const handle = !dragDisabled && (
    <button
      type="button"
      ref={setActivatorNodeRef}
      data-drag-handle=""
      {...attributes}
      aria-label={handleLabel}
      className={clsx(
        "flex h-8 w-6 touch-none select-none items-center justify-center rounded text-muted-foreground",
        "cursor-grab active:cursor-grabbing",
        "focus-visible:opacity-100 focus-visible:outline-none focus-visible:ring-2 focus-visible:ring-ring",
        hasHover &&
          !isDragging &&
          "opacity-0 group-hover-supported/tablerow:opacity-100",
      )}
      onPointerDown={(e) => {
        listeners?.onPointerDown?.(e);
        // Keeps the row's long-press menu from opening under a touch drag.
        e.stopPropagation();
      }}
      onKeyDown={(e) => {
        listeners?.onKeyDown?.(e);
        // A drag started here; the row must not also play the song.
        if (e.defaultPrevented) e.stopPropagation();
      }}
      onClick={(e) => e.stopPropagation()}
    >
      <GripVertical className="h-4 w-4" />
    </button>
  );

  return (
    <TableRow
      {...props}
      rowRef={setNodeRef}
      style={sortableStyle}
      isDragging={isDragging}
      onPointerDown={
        listeners?.onPointerDown as PointerEventHandler<HTMLDivElement>
      }
      leading={
        <div
          className="flex w-6 shrink-0 items-center justify-center"
          role="cell"
        >
          {handle}
        </div>
      }
    />
  );
}

interface TableCellProps<TData, TValue> {
  cell: Cell<TData, TValue>;
}

function TableCell<TData, TValue>({ cell }: TableCellProps<TData, TValue>) {
  const columnDef = cell.column.columnDef as ColumnDefType<TData>;

  return (
    <div
      key={cell.id}
      className={clsx(
        "p-2 flex flex-row items-center justify-start [&:has([role=checkbox])]:pr-4",
        columnDef.className,
      )}
      style={columnDef.style}
      role="cell"
    >
      {flexRender(cell.column.columnDef.cell, cell.getContext())}
    </div>
  );
}
