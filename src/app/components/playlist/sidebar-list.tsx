import { ChevronDownIcon } from "lucide-react";
import { ComponentPropsWithoutRef } from "react";
import { useTranslation } from "react-i18next";
import { SidebarPlaylistButtons } from "@/app/components/playlist/sidebar-buttons";
import { SidebarPlaylistGenerator } from "@/app/components/sidebar/sidebar-generator";
import { ScrollArea } from "@/app/components/ui/scroll-area";
import { useDisplayedPlaylists } from "@/app/hooks/use-displayed-playlists";
import { cn } from "@/lib/utils";
import { useSidebar } from "@/store/ui.store";
import type { SidebarSectionId } from "@/types/uiContext";

export function SidebarPlaylists() {
  const { t } = useTranslation();

  const playlists = useDisplayedPlaylists();
  const { collapsedSections } = useSidebar();
  const isCollapsed = collapsedSections.playlists;

  return (
    <div className="flex flex-col flex-grow overflow-y-auto">
      <div className="flex justify-between items-center px-4 pb-2">
        <CollapsibleSectionTitle section="playlists" className="mb-0">
          {t("sidebar.playlists")}
        </CollapsibleSectionTitle>
        <SidebarPlaylistButtons />
      </div>
      {!isCollapsed && (
        <div className="flex flex-col overflow-y-auto">
          <ScrollArea id="playlists" className="px-4 pb-2">
            <SidebarPlaylistGenerator playlists={playlists} />
          </ScrollArea>
        </div>
      )}
    </div>
  );
}

export function SidebarSection({
  className,
  ...props
}: ComponentPropsWithoutRef<"div">) {
  return <div className={cn("px-4 py-2 pt-0", className)} {...props} />;
}

export function SectionTitle({
  className,
  ...props
}: ComponentPropsWithoutRef<"h2">) {
  return (
    <h2
      className={cn(
        "mb-2 px-2 text-lg font-semibold tracking-tight flex justify-between items-center",
        className,
      )}
      {...props}
    />
  );
}

interface CollapsibleSectionTitleProps extends ComponentPropsWithoutRef<"h2"> {
  section: SidebarSectionId;
}

/**
 * A section heading that folds its section away, as the Mac and iPad
 * sidebars' section headers do. The chevron shows on hover and stays while
 * the section is folded.
 */
export function CollapsibleSectionTitle({
  section,
  className,
  children,
  ...props
}: CollapsibleSectionTitleProps) {
  const { collapsedSections, toggleSection } = useSidebar();
  const isCollapsed = collapsedSections[section];

  return (
    <SectionTitle className={cn("group/title", className)} {...props}>
      <button
        type="button"
        aria-expanded={!isCollapsed}
        className="-mx-1 flex items-center gap-1 rounded-md px-1 focus-visible:outline-none focus-visible:ring-2 focus-visible:ring-ring"
        onClick={() => toggleSection(section)}
        data-testid={`sidebar-${section}-toggle`}
      >
        {children}
        <ChevronDownIcon
          aria-hidden="true"
          className={cn(
            "size-4 text-muted-foreground transition-[transform,opacity] duration-200",
            isCollapsed
              ? "-rotate-90 opacity-100"
              : "opacity-0 group-hover/title:opacity-100 group-focus-within/title:opacity-100",
          )}
        />
      </button>
    </SectionTitle>
  );
}
