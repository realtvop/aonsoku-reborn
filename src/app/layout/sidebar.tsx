import { memo } from "react";

import { SidebarAccountBar } from "@/app/components/header/user-dropdown";
import { CreatePlaylistDialog } from "@/app/components/playlist/form-dialog";
import {
  SidebarPlaylists,
  SidebarSection,
} from "@/app/components/playlist/sidebar-list";
import { SidebarLibrarySection } from "@/app/components/sidebar/library-section";
import { SidebarGenerator } from "@/app/components/sidebar/sidebar-generator";
import { ResizeHandle } from "@/app/components/ui/resize-handle";
import { useResizePanel } from "@/app/hooks/use-resize-panel";
import { cn } from "@/lib/utils";
import { DEFAULT_SIDEBAR_WIDTH, useSidebar } from "@/store/ui.store";
import { useMainMenuItems } from "./sidebar-items";

interface SidebarProps extends React.HTMLAttributes<HTMLDivElement> {}

const MemoSidebarGenerator = memo(SidebarGenerator);

export function Sidebar({ className }: SidebarProps) {
  const { isCollapsed, setWidth, setIsCollapsed } = useSidebar();
  const mainItems = useMainMenuItems();

  const { handleMouseDown, handleDoubleClick } = useResizePanel({
    cssVar: "--sidebar-width",
    min: 160,
    max: 420,
    defaultWidth: DEFAULT_SIDEBAR_WIDTH,
    direction: "right",
    onWidthChange: setWidth,
    collapseThreshold: 120,
    onCollapse: setIsCollapsed,
    isCollapsed,
  });

  return (
    <aside>
      <div
        className={cn(
          "hidden flex-col min-w-sidebar max-w-sidebar border-r fixed top-header left-0 bottom-0 pb-safe-bottom bg-background z-30",
          isCollapsed ? "xl:hidden" : "xl:flex",
          className,
        )}
        style={{ paddingLeft: "var(--safe-area-left)" }}
      >
        <div className="space-y-4 py-4 pt-4">
          <SidebarSection>
            <div>
              <MemoSidebarGenerator list={mainItems} />
            </div>
          </SidebarSection>
          <SidebarLibrarySection />
        </div>

        <SidebarPlaylists />
        <SidebarAccountBar />
        <ResizeHandle
          side="right"
          onMouseDown={handleMouseDown}
          onDoubleClick={handleDoubleClick}
        />
      </div>

      <CreatePlaylistDialog />
    </aside>
  );
}
