import { ArrowUpDown } from "lucide-react";
import { useTranslation } from "react-i18next";
import { MenuItemFactory } from "@/app/components/options/menu-item-factory";
import { useAppStore } from "@/store/app.store";
import { Playlist } from "@/types/responses/playlist";
import { isPlaylistEditable } from "@/utils/playlist-editable";
import { usePlaylistReorderStore } from "./reorder-store";

interface ReorderPlaylistOptionProps {
  playlist: Pick<Playlist, "id" | "name" | "owner" | "songCount">;
  variant?: "context" | "dropdown";
}

/** "Edit order" for editable playlists with at least two songs. */
export function ReorderPlaylistOption({
  playlist,
  variant = "dropdown",
}: ReorderPlaylistOptionProps) {
  const { t } = useTranslation();
  const username = useAppStore((state) => state.data.username);
  const openEditor = usePlaylistReorderStore((state) => state.openEditor);

  if (!isPlaylistEditable(playlist, username) || playlist.songCount < 2) {
    return null;
  }

  return (
    <MenuItemFactory
      variant={variant}
      icon={<ArrowUpDown className="mr-2 h-4 w-4" />}
      label={t("options.playlist.reorder")}
      onClick={(e) => {
        e.stopPropagation();
        openEditor({ id: playlist.id, name: playlist.name });
      }}
    />
  );
}
