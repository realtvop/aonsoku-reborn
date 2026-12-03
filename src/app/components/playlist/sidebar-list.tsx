import { ComponentPropsWithoutRef } from "react";
import { useTranslation } from "react-i18next";
import { SidebarPlaylistButtons } from "@/app/components/playlist/sidebar-buttons";
import { SidebarPlaylistGenerator } from "@/app/components/sidebar/sidebar-generator";
import { ScrollArea } from "@/app/components/ui/scroll-area";
import { useDisplayedPlaylists } from "@/app/hooks/use-displayed-playlists";
import { cn } from "@/lib/utils";

export function SidebarPlaylists() {
  const { t } = useTranslation();

  const playlists = useDisplayedPlaylists();

  return (
    <div className="flex flex-col flex-grow overflow-y-auto">
      <div className="flex justify-between items-center px-4 pb-2">
        <SectionTitle className="mb-0">{t("sidebar.playlists")}</SectionTitle>
        <SidebarPlaylistButtons />
      </div>
      <div className="flex flex-col overflow-y-auto">
        <ScrollArea id="playlists" className="px-4 pb-2">
          <SidebarPlaylistGenerator playlists={playlists} />
        </ScrollArea>
      </div>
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
