import { CheckIcon, ListFilter } from "lucide-react";
import { useTranslation } from "react-i18next";
import { useLocation, useSearchParams } from "react-router-dom";
import { Button } from "@/app/components/ui/button";
import {
  DropdownMenu,
  DropdownMenuCheckboxItem,
  DropdownMenuContent,
  DropdownMenuTrigger,
} from "@/app/components/ui/dropdown-menu";
import { ROUTES } from "@/routes/routesList";
import { getPreferenceValue, setPreferenceValue } from "@/store/native-storage";
import { PersistedAlbumListKeys } from "@/utils/albumsFilter";

export function useFavoritesFilter() {
  const [params, setParams] = useSearchParams();
  const isAlbumList = useLocation().pathname === ROUTES.LIBRARY.ALBUMS;
  const stored = isAlbumList
    ? getPreferenceValue(PersistedAlbumListKeys.FavoritesOnly)
    : null;
  return {
    favoritesOnly:
      (params.get("favoritesOnly") ?? stored) === "true" ||
      params.get("filter") === "starred",
    setFavoritesOnly: (enabled: boolean) => {
      if (isAlbumList)
        setPreferenceValue(
          PersistedAlbumListKeys.FavoritesOnly,
          String(enabled),
        );
      setParams(
        (previous) => {
          const next = new URLSearchParams(previous);
          if (next.get("filter") === "starred") next.delete("filter");
          if (enabled) next.set("favoritesOnly", "true");
          else next.delete("favoritesOnly");
          return next;
        },
        { replace: true },
      );
    },
  };
}

export function FavoritesMenuItem() {
  const { t } = useTranslation();
  const { favoritesOnly, setFavoritesOnly } = useFavoritesFilter();
  return (
    <DropdownMenuCheckboxItem
      checked={favoritesOnly}
      onCheckedChange={setFavoritesOnly}
    >
      {t("album.list.filter.favorites")}
    </DropdownMenuCheckboxItem>
  );
}

export function FavoritesDrawerItem() {
  const { t } = useTranslation();
  const { favoritesOnly, setFavoritesOnly } = useFavoritesFilter();
  return (
    <button
      type="button"
      aria-pressed={favoritesOnly}
      className="flex w-full items-center justify-between rounded-md px-3 py-2.5 text-sm active:bg-accent/50"
      onClick={() => setFavoritesOnly(!favoritesOnly)}
    >
      {t("album.list.filter.favorites")}
      {favoritesOnly && <CheckIcon className="size-4 text-primary" />}
    </button>
  );
}

export function FavoritesFilterMenu() {
  const { t } = useTranslation();
  const { favoritesOnly } = useFavoritesFilter();
  return (
    <DropdownMenu>
      <DropdownMenuTrigger asChild>
        <Button
          variant={favoritesOnly ? "default" : "outline"}
          size="icon"
          aria-label={t("album.list.filter.label")}
        >
          <ListFilter className="size-4" />
        </Button>
      </DropdownMenuTrigger>
      <DropdownMenuContent align="end">
        <FavoritesMenuItem />
      </DropdownMenuContent>
    </DropdownMenu>
  );
}
