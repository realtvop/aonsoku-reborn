import { useTranslation } from "react-i18next";
import { useNavigate } from "react-router-dom";
import { CommandGroup, CommandItem } from "@/app/components/ui/command";
import {
  playlistsItem,
  useLibraryCategories,
  useMainMenuItems,
} from "@/app/layout/sidebar-items";
import { GridViewWrapperType, resetGridClickedItem } from "@/utils/gridTools";
import { CommandItemProps } from "./command-menu";

export function CommandGotoPage({ runCommand }: CommandItemProps) {
  const { t } = useTranslation();
  const navigate = useNavigate();
  const { visible } = useLibraryCategories();
  const mainItems = useMainMenuItems();

  const pages = [...mainItems, ...visible, playlistsItem];

  return (
    <CommandGroup heading={t("command.pages")}>
      {pages.map(({ id, route, title }) => (
        <CommandItem
          key={route}
          onSelect={() => {
            resetGridClickedItem({ name: id as GridViewWrapperType });
            runCommand(() => navigate(route));
          }}
        >
          {t(title)}
        </CommandItem>
      ))}
    </CommandGroup>
  );
}
