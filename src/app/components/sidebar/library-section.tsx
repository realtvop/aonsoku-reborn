import {
  closestCenter,
  DndContext,
  type DragEndEvent,
  KeyboardSensor,
  PointerSensor,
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
import { Circle, CircleCheck, MenuIcon } from "lucide-react";
import { type CSSProperties, memo, useState } from "react";
import { useTranslation } from "react-i18next";
import { useLocation, useNavigate } from "react-router-dom";
import {
  CollapsibleSectionTitle,
  SidebarSection,
} from "@/app/components/playlist/sidebar-list";
import { SidebarGenerator } from "@/app/components/sidebar/sidebar-generator";
import { Button } from "@/app/components/ui/button";
import {
  ContextMenu,
  ContextMenuContent,
  ContextMenuItem,
  ContextMenuTrigger,
} from "@/app/components/ui/context-menu";
import {
  type LibraryCategoryItem,
  useLibraryCategories,
} from "@/app/layout/sidebar-items";
import { cn } from "@/lib/utils";
import { ROUTES } from "@/routes/routesList";
import { useSidebar } from "@/store/ui.store";

const MemoSidebarGenerator = memo(SidebarGenerator);

/**
 * The sidebar's Library categories. Edit, beside the heading or in its
 * context menu, lists every category with a circle that shows or hides it
 * and a handle that drags it to a new place, as the native iPad and Mac
 * sidebars' edit mode does.
 */
export function SidebarLibrarySection() {
  const { t } = useTranslation();
  const location = useLocation();
  const navigate = useNavigate();
  const [isEditing, setIsEditing] = useState(false);
  const { all, visible, isHidden, setHidden, arrange } = useLibraryCategories();
  const { collapsedSections, toggleSection } = useSidebar();
  const isCollapsed = collapsedSections.library;

  function finishEditing() {
    setIsEditing(false);

    // The page shown is a category the user hid. It changes once editing
    // ends, not while the user is still choosing.
    const shown = all.find((item) => item.route === location.pathname);
    if (shown && isHidden(shown.id)) {
      navigate(visible[0]?.route ?? ROUTES.LIBRARY.HOME, { replace: true });
    }
  }

  function toggleEditing() {
    if (isEditing) {
      finishEditing();
    } else {
      // Editing a folded section unfolds it, so the user sees what changes.
      if (isCollapsed) toggleSection("library");
      setIsEditing(true);
    }
  }

  const editTitle = t(isEditing ? "sidebar.done" : "sidebar.edit");

  return (
    <SidebarSection>
      <ContextMenu>
        <ContextMenuTrigger asChild>
          <div className="group/library mb-2 flex items-center justify-between">
            <CollapsibleSectionTitle section="library" className="mb-0">
              {t("sidebar.library")}
            </CollapsibleSectionTitle>
            <Button
              variant="ghost"
              size="sm"
              className={cn(
                "h-6 px-2 text-xs",
                isEditing
                  ? "font-semibold text-primary"
                  : "text-muted-foreground opacity-0 focus-visible:opacity-100 group-hover/library:opacity-100",
              )}
              onClick={toggleEditing}
              data-testid="sidebar-library-edit"
            >
              {editTitle}
            </Button>
          </div>
        </ContextMenuTrigger>
        <ContextMenuContent>
          <ContextMenuItem onSelect={toggleEditing}>
            {editTitle}
          </ContextMenuItem>
        </ContextMenuContent>
      </ContextMenu>

      {isEditing ? (
        <EditableLibraryCategories
          items={all}
          isHidden={isHidden}
          onToggle={setHidden}
          onArrange={arrange}
        />
      ) : (
        !isCollapsed && (
          <div>
            <MemoSidebarGenerator list={visible} />
          </div>
        )
      )}
    </SidebarSection>
  );
}

interface EditableLibraryCategoriesProps {
  items: LibraryCategoryItem[];
  isHidden: (id: string) => boolean;
  onToggle: (id: string, hidden: boolean) => void;
  onArrange: (ids: string[]) => void;
}

/** Every category in the user's order, hidden ones included. */
function EditableLibraryCategories({
  items,
  isHidden,
  onToggle,
  onArrange,
}: EditableLibraryCategoriesProps) {
  const sensors = useSensors(
    useSensor(PointerSensor, { activationConstraint: { distance: 5 } }),
    useSensor(KeyboardSensor, {
      coordinateGetter: sortableKeyboardCoordinates,
    }),
  );

  const ids = items.map((item) => item.id as string);

  function handleDragEnd({ active, over }: DragEndEvent) {
    if (!over || active.id === over.id) return;

    const from = ids.indexOf(String(active.id));
    const to = ids.indexOf(String(over.id));
    if (from === -1 || to === -1) return;

    onArrange(arrayMove(ids, from, to));
  }

  return (
    <DndContext
      sensors={sensors}
      collisionDetection={closestCenter}
      onDragEnd={handleDragEnd}
    >
      <SortableContext items={ids} strategy={verticalListSortingStrategy}>
        <div className="flex flex-col" data-testid="sidebar-library-editor">
          {items.map((item) => (
            <EditableCategoryRow
              key={item.id}
              item={item}
              isShown={!isHidden(item.id)}
              onToggle={onToggle}
            />
          ))}
        </div>
      </SortableContext>
    </DndContext>
  );
}

interface EditableCategoryRowProps {
  item: LibraryCategoryItem;
  isShown: boolean;
  onToggle: (id: string, hidden: boolean) => void;
}

function EditableCategoryRow({
  item,
  isShown,
  onToggle,
}: EditableCategoryRowProps) {
  const { t } = useTranslation();
  const {
    attributes,
    listeners,
    setNodeRef,
    transform,
    transition,
    isDragging,
  } = useSortable({ id: item.id });

  const style: CSSProperties = {
    transform: CSS.Transform.toString(transform),
    transition,
  };

  const title = t(item.title);

  return (
    <div
      ref={setNodeRef}
      style={style}
      className={cn(
        "flex h-9 items-center gap-2 rounded-md px-3 text-sm font-medium",
        isDragging && "relative z-10 bg-accent shadow-sm",
      )}
    >
      <button
        type="button"
        role="checkbox"
        aria-checked={isShown}
        aria-label={title}
        className="pressable -ml-1 flex size-6 shrink-0 items-center justify-center rounded-full focus-visible:outline-none focus-visible:ring-2 focus-visible:ring-ring"
        onClick={() => onToggle(item.id, isShown)}
      >
        {isShown ? (
          <CircleCheck className="size-[18px] fill-primary text-primary-foreground" />
        ) : (
          <Circle className="size-[18px] text-muted-foreground" />
        )}
      </button>
      <item.icon className="size-4 shrink-0" aria-hidden="true" />
      <span
        className={cn(
          "min-w-0 flex-1 truncate",
          !isShown && "text-muted-foreground",
        )}
      >
        {title}
      </span>
      <button
        type="button"
        aria-label={title}
        className="-mr-1 cursor-grab touch-none rounded p-1 text-muted-foreground hover:bg-muted hover:text-foreground focus-visible:outline-none focus-visible:ring-2 focus-visible:ring-ring active:cursor-grabbing"
        {...attributes}
        {...listeners}
      >
        <MenuIcon className="size-4" />
      </button>
    </div>
  );
}
