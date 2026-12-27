import type {
  DragEndEvent,
  Modifier,
  PointerSensorOptions,
} from "@dnd-kit/core";
import {
  closestCenter,
  DndContext,
  KeyboardSensor,
  PointerSensor,
  useSensor,
  useSensors,
} from "@dnd-kit/core";
import {
  arrayMove,
  SortableContext,
  sortableKeyboardCoordinates,
  verticalListSortingStrategy,
} from "@dnd-kit/sortable";
import {
  ColumnFiltersState,
  flexRender,
  getCoreRowModel,
  getFilteredRowModel,
  getPaginationRowModel,
  getSortedRowModel,
  Row,
  RowData,
  RowSelectionState,
  SortingFn,
  SortingState,
  Table,
  useReactTable,
} from "@tanstack/react-table";
import clsx from "clsx";
import { Disc2Icon, XIcon } from "lucide-react";
import {
  Fragment,
  MouseEvent,
  memo,
  PointerEvent as ReactPointerEvent,
  startTransition,
  TouchEvent,
  useCallback,
  useEffect,
  useLayoutEffect,
  useMemo,
  useRef,
  useState,
} from "react";
import { isMacOs } from "react-device-detect";
import { useHotkeys } from "react-hotkeys-hook";
import { useTranslation } from "react-i18next";

import { PlaylistOptions } from "@/app/components/playlist/options";
import { SongMenuOptions } from "@/app/components/song/menu-options";
import { SelectedSongsMenuOptions } from "@/app/components/song/selected-options";
import { Button } from "@/app/components/ui/button";
import { DataTablePagination } from "@/app/components/ui/data-table-pagination";
import { Input } from "@/app/components/ui/input";
import { useDataTableKeyboardNavigation } from "@/app/hooks/use-data-table-keyboard-navigation";
import { useHasHover } from "@/app/hooks/use-input-mode";
import { refuseUnavailableSong } from "@/app/hooks/use-song-availability";
import { ColumnFilter } from "@/types/columnFilter";
import { ColumnDefType } from "@/types/react-table/columnDef";
import { Playlist } from "@/types/responses/playlist";
import { ISong } from "@/types/responses/song";
import { MouseButton } from "@/utils/browser";
import { computeMultiSelectedRows } from "@/utils/dataTable";
import { SortableTableRow, TableRow } from "./data-table-row";

const MemoTableRow = memo(TableRow) as typeof TableRow;
const MemoSortableTableRow = memo(SortableTableRow) as typeof SortableTableRow;

/**
 * A mouse drags a row from anywhere in it; touch and pen drag only from the
 * handle, so they still scroll the table and long-press its rows.
 */
class TableRowPointerSensor extends PointerSensor {
  static activators = [
    {
      eventName: "onPointerDown" as const,
      handler: (
        { nativeEvent: event }: ReactPointerEvent,
        { onActivation }: PointerSensorOptions,
      ) => {
        if (!event.isPrimary || event.button !== 0) return false;
        const target = event.target as Element | null;
        if (
          event.pointerType !== "mouse" &&
          !target?.closest("[data-drag-handle]")
        ) {
          return false;
        }
        onActivation?.({ event });
        return true;
      },
    },
  ];
}

const ROW_POINTER_OPTIONS: PointerSensorOptions = {
  activationConstraint: { distance: 5 },
};

const KEYBOARD_OPTIONS = { coordinateGetter: sortableKeyboardCoordinates };

const restrictToVerticalAxis: Modifier = ({ transform }) => ({
  ...transform,
  x: 0,
});

const DRAG_MODIFIERS = [restrictToVerticalAxis];

/**
 * Keys rows by position + item ID when first seen. A key follows its item
 * when the rows move, and stays at its position when a reload brings the same
 * item there, so repeated items stay distinct and rows are not remounted.
 */
function useStableRowKeys<TData>(
  data: TData[],
  getItemId: ((item: TData) => string) | undefined,
) {
  const keysByItemRef = useRef(new WeakMap<object, string>());
  const previousRef = useRef<{ data: TData[]; keys: string[] }>({
    data: [],
    keys: [],
  });

  return useMemo(() => {
    if (!getItemId) return null;

    const previous = previousRef.current;
    const keysByItem = keysByItemRef.current;
    const used = new Set<string>();

    const keys = data.map((item, index) => {
      const id = getItemId(item);
      const isObject = typeof item === "object" && item !== null;
      let key = isObject ? keysByItem.get(item) : undefined;

      const previousItem = previous.data[index];
      if (
        key === undefined &&
        previousItem !== undefined &&
        getItemId(previousItem) === id
      ) {
        key = previous.keys[index];
      }

      if (key === undefined || used.has(key)) {
        const base = `${index}-${id}`;
        key = base;
        for (let n = 1; used.has(key); n++) key = `${base}-${n}`;
      }

      used.add(key);
      if (isObject) keysByItem.set(item, key);
      return key;
    });

    previousRef.current = { data, keys };
    return keys;
  }, [data, getItemId]);
}

export interface DataTableReorder<TData> {
  /** False while the order cannot be saved; sorting or filtering also is. */
  enabled: boolean;
  /** The item's identity; repeated items still get rows of their own. */
  getItemId: (item: TData) => string;
  /** The accessible name of the row's drag handle. */
  getItemLabel: (item: TData) => string;
  /** The items in their new order, shown at once. */
  onReorder: (items: TData[]) => void;
}

declare module "@tanstack/react-table" {
  interface TableMeta<TData extends RowData> {
    handlePlaySong: ((row: Row<TData>) => void) | undefined;
  }
  interface SortingFns {
    customSortFn: SortingFn<unknown>;
  }
}

type DiscNumber = {
  discNumber: number;
};

interface DataTableProps<TData, TValue> {
  columns: ColumnDefType<TData, TValue>[];
  data: TData[];
  handlePlaySong?: (row: Row<TData>) => void;
  columnFilter?: ColumnFilter[];
  showPagination?: boolean;
  showSearch?: boolean;
  searchColumn?: string;
  noRowsMessage?: string;
  allowRowSelection?: boolean;
  showContextMenu?: boolean;
  showHeader?: boolean;
  showDiscNumber?: boolean;
  variant?: "classic" | "modern";
  dataType?: "song" | "artist" | "playlist" | "radio";
  /** Opt-in drag reordering of the rows in their own order. */
  reorder?: DataTableReorder<TData>;
}

export function DataTable<TData, TValue>({
  columns,
  data,
  handlePlaySong: onPlayRow,
  columnFilter,
  showPagination = false,
  showSearch = false,
  searchColumn,
  noRowsMessage = "No results.",
  allowRowSelection = true,
  showContextMenu = true,
  showHeader = true,
  showDiscNumber = false,
  variant = "classic",
  dataType = "song",
  reorder,
}: DataTableProps<TData, TValue>) {
  const { t } = useTranslation();
  const hasHover = useHasHover();
  const handlePlaySong = useMemo(() => {
    if (!onPlayRow || dataType !== "song") return onPlayRow;
    return (row: Row<TData>) => {
      const { id } = row.original as { id: string };
      if (!refuseUnavailableSong(id)) onPlayRow(row);
    };
  }, [dataType, onPlayRow]);
  const newColumns = useMemo(() => {
    return columns.filter((column) => {
      return columnFilter?.includes(column.id as ColumnFilter);
    });
  }, [columns, columnFilter]);

  const [columnSearch, setColumnSearch] = useState<ColumnFiltersState>([]);
  const [sorting, setSorting] = useState<SortingState>([]);
  const [rowSelection, setRowSelection] = useState<RowSelectionState>({});
  const [lastRowSelected, setLastRowSelected] = useState<number | null>(null);
  const tableRef = useRef<HTMLDivElement>(null);
  const tapStateRef = useRef({
    isTap: false,
    tapTimeout: null as ReturnType<typeof setTimeout> | null,
  });

  const isClassic = variant === "classic";
  const isModern = variant === "modern";

  // A drop shows the new order before the data the parent passes catches up.
  const [droppedOrder, setDroppedOrder] = useState<{
    base: TData[];
    items: TData[];
  } | null>(null);
  const isDropShown = droppedOrder !== null && droppedOrder.base === data;
  if (droppedOrder && !isDropShown) setDroppedOrder(null);
  const tableData = isDropShown ? droppedOrder.items : data;

  const rowKeys = useStableRowKeys(tableData, reorder?.getItemId);
  const dragActiveRef = useRef(false);
  const sensors = useSensors(
    useSensor(TableRowPointerSensor, ROW_POINTER_OPTIONS),
    useSensor(KeyboardSensor, KEYBOARD_OPTIONS),
  );

  const selectedRows = useMemo(
    () => Object.keys(rowSelection).map(Number),
    [rowSelection],
  );
  const isRowSelected = useCallback(
    (rowIndex: number) => selectedRows.includes(rowIndex),
    [selectedRows],
  );

  const table = useReactTable({
    data: tableData,
    columns: columnFilter ? newColumns : columns,
    getCoreRowModel: getCoreRowModel(),
    getPaginationRowModel: showPagination ? getPaginationRowModel() : undefined,
    onColumnFiltersChange: setColumnSearch,
    getFilteredRowModel: showSearch ? getFilteredRowModel() : undefined,
    onSortingChange: setSorting,
    getSortedRowModel: getSortedRowModel(),
    onRowSelectionChange: setRowSelection,
    enableSorting: true,
    sortingFns: {
      customSortFn: (rowA, rowB, columnId) => {
        return rowA.original[columnId].localeCompare(rowB.original[columnId]);
      },
    },
    meta: {
      handlePlaySong,
    },
    state: {
      columnFilters: columnSearch,
      sorting,
      rowSelection,
    },
  });

  const { rows } = table.getRowModel();
  const canDrag =
    reorder !== undefined &&
    reorder.enabled &&
    sorting.length === 0 &&
    columnSearch.length === 0;

  // Selection holds positions: after rows move it follows the same rows,
  // and drops the ones that are gone.
  const previousRowKeysRef = useRef(rowKeys);
  useLayoutEffect(() => {
    const previousKeys = previousRowKeysRef.current;
    previousRowKeysRef.current = rowKeys;
    if (!rowKeys || !previousKeys || previousKeys === rowKeys) return;

    const indexByKey = new Map(rowKeys.map((key, index) => [key, index]));
    const remap = (index: number) => {
      const key = previousKeys[index];
      return key === undefined ? undefined : indexByKey.get(key);
    };

    setRowSelection((selection) => {
      const next: RowSelectionState = {};
      let changed = false;
      for (const [index, selected] of Object.entries(selection)) {
        if (!selected) continue;
        const nextIndex = remap(Number(index));
        if (nextIndex !== Number(index)) changed = true;
        if (nextIndex !== undefined) next[nextIndex] = true;
      }
      return changed ? next : selection;
    });
    setLastRowSelected((last) =>
      last === null ? null : (remap(last) ?? null),
    );
  }, [rowKeys]);

  const handleDragStart = useCallback(() => {
    dragActiveRef.current = true;
  }, []);

  const handleDragCancel = useCallback(() => {
    dragActiveRef.current = false;
  }, []);

  const handleDragEnd = useCallback(
    ({ active, over }: DragEndEvent) => {
      dragActiveRef.current = false;
      if (!reorder || !rowKeys || !over || active.id === over.id) return;

      const from = rowKeys.indexOf(String(active.id));
      const to = rowKeys.indexOf(String(over.id));
      if (from < 0 || to < 0) return;

      const items = arrayMove(tableData, from, to);
      setDroppedOrder({ base: data, items });
      reorder.onReorder(items);
    },
    [data, reorder, rowKeys, tableData],
  );

  const selectAllShortcut = useCallback(
    (state = true) => {
      if (allowRowSelection) {
        table.toggleAllRowsSelected(state);
      }
    },
    [allowRowSelection, table],
  );

  useHotkeys("mod+a", () => selectAllShortcut(), {
    preventDefault: true,
    enabled: !table.getIsAllRowsSelected(),
  });

  useHotkeys("esc", () => selectAllShortcut(false), {
    preventDefault: true,
    enabled: table.getIsAllRowsSelected() || table.getIsSomeRowsSelected(),
  });

  useEffect(() => {
    if (selectedRows.length === 0) return;

    function handleClickOutside(e: globalThis.MouseEvent) {
      const target = e.target as HTMLElement;
      if (target.closest("[data-radix-menu-content]")) return;

      if (tableRef.current && !tableRef.current.contains(target)) {
        setRowSelection({});
      }
    }

    document.addEventListener("mousedown", handleClickOutside);
    return () => document.removeEventListener("mousedown", handleClickOutside);
  }, [selectedRows.length]);

  const inputValue =
    searchColumn !== undefined
      ? (table.getColumn(searchColumn || "")?.getFilterValue() as string)
      : undefined;

  const discIndexes = useMemo(() => {
    const uniqueIndices: number[] = [];
    const seen = new Set<number>();

    if (!showDiscNumber) {
      return {
        uniqueIndices,
        seen,
      };
    }

    rows.forEach(({ original }, index) => {
      const item = original as DiscNumber;
      if (!("discNumber" in item)) return;

      if (!seen.has(item.discNumber)) {
        seen.add(item.discNumber);
        uniqueIndices.push(index);
      }
    });

    return {
      uniqueIndices,
      seen,
    };
  }, [rows, showDiscNumber]);

  const isSingleDisk = discIndexes.seen.size <= 1;
  const discNumberIndexes = discIndexes.uniqueIndices;

  const getContextMenuOptions = useCallback(
    (row: Row<TData>) => {
      if (!showContextMenu) return undefined;

      if (dataType === "song") {
        if (table.getIsSomeRowsSelected() || table.getIsAllRowsSelected()) {
          return (
            <SelectedSongsMenuOptions
              table={table as unknown as Table<ISong>}
            />
          );
        } else {
          return (
            <SongMenuOptions
              variant="context"
              index={row.index}
              song={row.original as ISong}
            />
          );
        }
      }

      if (dataType === "playlist") {
        return (
          <PlaylistOptions
            variant="context"
            playlist={row.original as Playlist}
            showPlay={true}
          />
        );
      }

      return undefined;
    },
    [dataType, showContextMenu, table],
  );

  const handleLeftClick = useCallback(
    (e: MouseEvent<HTMLDivElement>, row: Row<TData>) => {
      if (!allowRowSelection) return;

      const target = e.target as HTMLElement;
      if (target.closest("[data-radix-menu-content]")) return;

      // Check the correct key depending on the OS (Meta for macOS, Ctrl for others)
      const isMultiSelectKey = isMacOs ? e.metaKey : e.ctrlKey;

      if (isMultiSelectKey) {
        row.toggleSelected();
        setLastRowSelected(row.index);
        return;
      }

      if (e.shiftKey && lastRowSelected !== null) {
        const selectedRowsUpdater = computeMultiSelectedRows(
          lastRowSelected,
          row.index,
        );
        table.setRowSelection(selectedRowsUpdater);
        return;
      }

      // Deselect all rows, except current one
      table.setRowSelection({
        [row.index]: true,
      });
      setLastRowSelected(row.index);
    },
    [allowRowSelection, lastRowSelected, table],
  );

  const handleRightClick = useCallback(
    (row: Row<TData>) => {
      if (!allowRowSelection) return;

      const hasSelectedRows = selectedRows.length > 0;
      const isSelected = isRowSelected(row.index);

      if (hasSelectedRows && !isSelected) {
        table.resetRowSelection();
      }

      row.toggleSelected(true);
      setLastRowSelected(row.index);
    },
    [allowRowSelection, isRowSelected, selectedRows.length, table],
  );

  const handleClicks = useCallback(
    (e: MouseEvent<HTMLDivElement>, row: Row<TData>) => {
      startTransition(() => {
        if (e.nativeEvent.button === MouseButton.Left) {
          handleLeftClick(e, row);
        }
        if (e.nativeEvent.button === MouseButton.Right) {
          handleRightClick(row);
        }
      });
    },
    [handleLeftClick, handleRightClick],
  );

  const handleRowDbClick = useCallback(
    (e: MouseEvent<HTMLDivElement>, row: Row<TData>) => {
      if (!handlePlaySong) return;

      const target = e.target as HTMLElement;
      if (target.closest("[data-radix-menu-content]")) return;

      e.stopPropagation();
      startTransition(() => {
        handlePlaySong(row);
      });
    },
    [handlePlaySong],
  );

  const handleRowKeyDown = useCallback(
    (e: React.KeyboardEvent<HTMLDivElement>, row: Row<TData>) => {
      // Enter drops a row dragged with the keyboard.
      if (dragActiveRef.current) return;
      if (e.key === "Enter" && handlePlaySong) {
        e.preventDefault();
        e.stopPropagation();
        startTransition(() => {
          handlePlaySong(row);
        });
      }
    },
    [handlePlaySong],
  );

  const { handleTableKeyDown } = useDataTableKeyboardNavigation({
    table,
    rows,
    tableContainerRef: tableRef,
    setLastRowSelected,
    lastRowSelected,
    allowRowSelection,
  });

  const handleRowTap = useCallback(
    (e: TouchEvent<HTMLDivElement>, row: Row<TData>) => {
      if (tapStateRef.current.tapTimeout) {
        clearTimeout(tapStateRef.current.tapTimeout);
      }
      if (tapStateRef.current.isTap && handlePlaySong) {
        // Check if the touch target is within a button or interactive element
        const target = e.target as HTMLElement;
        const isButton = target.closest("button");
        const isInteractive = target.closest('[role="button"]');
        const isMenuContent = target.closest("[data-radix-menu-content]");

        // Don't trigger the row tap if touching a button, interactive element, or menu
        if (!isButton && !isInteractive && !isMenuContent) {
          e.stopPropagation();
          startTransition(() => {
            handlePlaySong(row);
          });
        }
      }
    },
    [handlePlaySong],
  );

  const handleTouchStart = useCallback(() => {
    tapStateRef.current.isTap = true;
    tapStateRef.current.tapTimeout = setTimeout(() => {
      tapStateRef.current.isTap = false;
    }, 500);
  }, []);

  const handleTouchMove = useCallback(() => {
    tapStateRef.current.isTap = false;
  }, []);

  const handleTouchCancel = useCallback(() => {
    if (tapStateRef.current.tapTimeout) {
      clearTimeout(tapStateRef.current.tapTimeout);
    }
    tapStateRef.current.isTap = false;
  }, []);

  function getRowProps(row: Row<TData>, index: number) {
    return {
      index,
      row,
      contextMenuOptions: getContextMenuOptions(row),
      isPrevRowSelected: isRowSelected(index - 1),
      isNextRowSelected: isRowSelected(index + 1),
      variant,
      dataType,
      onClick: (e: MouseEvent<HTMLDivElement>) => handleClicks(e, row),
      onDoubleClick: (e: MouseEvent<HTMLDivElement>) =>
        handleRowDbClick(e, row),
      onTouchStart: handleTouchStart,
      onTouchMove: handleTouchMove,
      onTouchEnd: (e: TouchEvent<HTMLDivElement>) => handleRowTap(e, row),
      onTouchCancel: handleTouchCancel,
      onContextMenu: (e: MouseEvent<HTMLDivElement>) => handleClicks(e, row),
      onKeyDown: (e: React.KeyboardEvent<HTMLDivElement>) =>
        handleRowKeyDown(e, row),
    };
  }

  const sortableIds = useMemo(
    () => (rowKeys ? rows.map((row) => rowKeys[row.index]) : []),
    [rowKeys, rows],
  );

  const rowList = rows?.length ? (
    rows.map((row, index) => (
      <Fragment key={rowKeys?.[row.index] ?? row.id}>
        {showDiscNumber &&
          !isSingleDisk &&
          discNumberIndexes.includes(index) && (
            <div
              className={clsx(
                "w-full h-14 flex flex-row items-center text-muted-foreground",
                isClassic && "border-b",
              )}
              role="row"
              onClick={() => {
                if (selectedRows.length > 0) {
                  setRowSelection({});
                }
              }}
            >
              <div className="w-12 flex items-center justify-center">
                <Disc2Icon strokeWidth={1.75} />
              </div>
              <span className="font-medium ml-[7px]">
                {t("album.table.discNumber", {
                  number: (row.original as DiscNumber).discNumber,
                })}
              </span>
            </div>
          )}
        {reorder && rowKeys ? (
          <MemoSortableTableRow
            sortableId={rowKeys[row.index]}
            dragDisabled={!canDrag}
            handleLabel={reorder.getItemLabel(row.original)}
            hasHover={hasHover}
            {...getRowProps(row, index)}
          />
        ) : (
          <MemoTableRow {...getRowProps(row, index)} />
        )}
      </Fragment>
    ))
  ) : (
    <div role="row">
      <div className="flex h-24 items-center justify-center p-2" role="cell">
        {noRowsMessage}
      </div>
    </div>
  );

  return (
    <>
      {showSearch && searchColumn && (
        <div className="flex items-center mb-4" data-testid="table-search">
          <div className="w-72 relative">
            <Input
              placeholder={t("sidebar.search")}
              value={inputValue ?? ""}
              onChange={(event) =>
                table
                  .getColumn(searchColumn)
                  ?.setFilterValue(event.target.value)
              }
              autoCorrect="false"
              autoCapitalize="false"
              spellCheck="false"
            />
            {inputValue !== "" && inputValue !== undefined && (
              <Button
                variant="ghost"
                size="icon"
                className="absolute right-2 top-2 w-6 h-6"
                onClick={() =>
                  table.getColumn(searchColumn)?.setFilterValue("")
                }
              >
                <XIcon className="w-4 h-4" />
              </Button>
            )}
          </div>
        </div>
      )}

      <div className={clsx(isClassic && "rounded-md border")}>
        <div
          ref={tableRef}
          className={clsx(
            "relative w-full overflow-hidden rounded-md cursor-default caption-bottom text-sm",
            isClassic ? "bg-background" : "bg-transparent",
          )}
          data-testid="data-table"
          role="table"
          onKeyDown={(e) => {
            // The arrow keys move a row dragged with the keyboard.
            if (dragActiveRef.current) return;
            handleTableKeyDown(e);
          }}
        >
          {showHeader && (
            <div>
              {table.getHeaderGroups().map((headerGroup) => (
                <div
                  key={headerGroup.id}
                  className={clsx(
                    "w-full flex flex-row border-b",
                    isModern && "mb-2 border-foreground/20",
                  )}
                  role="row"
                >
                  {reorder && (
                    <div className="w-6 shrink-0" role="columnheader" />
                  )}
                  {headerGroup.headers.map((header) => {
                    const columnDef = header.column
                      .columnDef as ColumnDefType<TData>;

                    return (
                      <div
                        key={header.id}
                        className={clsx(
                          "p-2 h-12 flex items-center justify-start align-middle font-medium text-muted-foreground [&:has([role=checkbox])]:pr-4",
                          columnDef.className,
                        )}
                        style={columnDef.style}
                        role="columnheader"
                        onClick={(e) => {
                          const target = e.target as HTMLElement;
                          if (target.closest("button")) return;
                          if (selectedRows.length > 0) {
                            setRowSelection({});
                          }
                        }}
                      >
                        {header.isPlaceholder
                          ? null
                          : flexRender(
                              header.column.columnDef.header,
                              header.getContext(),
                            )}
                      </div>
                    );
                  })}
                </div>
              ))}
            </div>
          )}
          <div className="[&_div:last-child]:border-0">
            <div className="w-full h-full overflow-hidden">
              {reorder && rowKeys ? (
                <DndContext
                  sensors={sensors}
                  collisionDetection={closestCenter}
                  modifiers={DRAG_MODIFIERS}
                  onDragStart={handleDragStart}
                  onDragCancel={handleDragCancel}
                  onDragEnd={handleDragEnd}
                >
                  <SortableContext
                    items={sortableIds}
                    strategy={verticalListSortingStrategy}
                  >
                    {rowList}
                  </SortableContext>
                </DndContext>
              ) : (
                rowList
              )}
            </div>
          </div>
        </div>
      </div>

      {showPagination && <DataTablePagination table={table} />}
    </>
  );
}
