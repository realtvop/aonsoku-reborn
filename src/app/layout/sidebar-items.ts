import {
  CompassIcon,
  DiscAlbumIcon,
  HomeIcon,
  ListMusicIcon,
  Mic2Icon,
  Music2Icon,
  RadioIcon,
  SearchIcon,
} from "lucide-react";
import { memo, useCallback, useMemo } from "react";
import { ROUTES } from "@/routes/routesList";
import { useAppPages } from "@/store/app.store";
import { useCompanionStore } from "@/store/companion.store";

const ListMusic = memo(ListMusicIcon);
const Mic2 = memo(Mic2Icon);
const Music2 = memo(Music2Icon);
const Radio = memo(RadioIcon);
const DiscAlbum = memo(DiscAlbumIcon);
const Home = memo(HomeIcon);
const Search = memo(SearchIcon);
const Compass = memo(CompassIcon);

export enum SidebarItems {
  Search = "search",
  Home = "home",
  Artists = "artists",
  Songs = "songs",
  Albums = "albums",
  Playlists = "playlists",
  Radios = "radios",
  Companion = "companion",
}

/** Search, then Home, as the native iPad and Mac sidebars start. */
export const mainMenuItems = [
  {
    id: SidebarItems.Search,
    title: "sidebar.miniSearch",
    route: ROUTES.SEARCH,
    icon: Search,
  },
  {
    id: SidebarItems.Home,
    title: "sidebar.home",
    route: ROUTES.LIBRARY.HOME,
    icon: Home,
  },
];

const companionMenuItem = {
  id: SidebarItems.Companion,
  title: "sidebar.companion",
  route: ROUTES.COMPANION.DISCOVER,
  icon: Compass,
};

/**
 * Whether a sidebar row is the current page. Companion stays selected on
 * its own pages (runs, files, settings, a feed), but not on a source's album,
 * artist or playlist, which is a detail page as the library's are.
 */
export function isSidebarRouteActive(route: string, pathname: string) {
  if (route === ROUTES.COMPANION.DISCOVER) {
    return (
      pathname === route ||
      (pathname.startsWith(`${route}/`) &&
        !pathname.startsWith(ROUTES.COMPANION.ITEM.PREFIX))
    );
  }
  return pathname === route;
}

/**
 * The main menu, with Companion after Home once a Companion Server is set
 * up. Without one, nothing about it shows.
 */
export function useMainMenuItems() {
  const configured = useCompanionStore((state) => Boolean(state.url));
  return useMemo(
    () => (configured ? [...mainMenuItems, companionMenuItem] : mainMenuItems),
    [configured],
  );
}

export const libraryItems = [
  {
    id: SidebarItems.Artists,
    title: "sidebar.artists",
    route: ROUTES.LIBRARY.ARTISTS,
    icon: Mic2,
  },
  {
    id: SidebarItems.Songs,
    title: "sidebar.songs",
    route: ROUTES.LIBRARY.SONGS,
    icon: Music2,
  },
  {
    id: SidebarItems.Albums,
    title: "sidebar.albums",
    route: ROUTES.LIBRARY.ALBUMS,
    icon: DiscAlbum,
  },
  {
    id: SidebarItems.Playlists,
    title: "sidebar.playlists",
    route: ROUTES.LIBRARY.PLAYLISTS,
    icon: ListMusic,
  },
  {
    id: SidebarItems.Radios,
    title: "sidebar.radios",
    route: ROUTES.LIBRARY.RADIOS,
    icon: Radio,
  },
];

export type LibraryCategoryItem = (typeof libraryItems)[number];

/** The Playlists row, which has a section of its own in the sidebar. */
export const playlistsItem = libraryItems.find(
  (item) => item.id === SidebarItems.Playlists,
) as LibraryCategoryItem;

/**
 * The Library categories the user can arrange and hide, in their default
 * order. Playlists are not among them, as on the native apps.
 */
export const libraryCategories = libraryItems.filter(
  (item) => item.id !== SidebarItems.Playlists,
);

/**
 * Every Library category in the user's order, hidden ones included.
 * Categories the order leaves out follow in their default order, and
 * unknown ids are ignored, as `ContentSettings.libraryCategories` does.
 */
export function arrangeLibraryCategories(order: string[]) {
  const arranged: LibraryCategoryItem[] = [];
  for (const id of order) {
    const item = libraryCategories.find((category) => category.id === id);
    if (item && !arranged.includes(item)) arranged.push(item);
  }
  return [
    ...arranged,
    ...libraryCategories.filter((item) => !arranged.includes(item)),
  ];
}

/**
 * The Library categories in the user's order, the ones to show, and the
 * actions of the sidebar's edit mode. Radios keeps its own switch,
 * `hideRadiosSection`, which is also its visibility here.
 */
export function useLibraryCategories() {
  const {
    libraryOrder,
    setLibraryOrder,
    hiddenLibraryCategories,
    setHiddenLibraryCategories,
    hideRadiosSection,
    setHideRadiosSection,
  } = useAppPages();

  const all = useMemo(
    () => arrangeLibraryCategories(libraryOrder),
    [libraryOrder],
  );

  const isHidden = useCallback(
    (id: string) =>
      id === SidebarItems.Radios
        ? hideRadiosSection
        : hiddenLibraryCategories.includes(id),
    [hideRadiosSection, hiddenLibraryCategories],
  );

  const visible = useMemo(
    () => all.filter((item) => !isHidden(item.id)),
    [all, isHidden],
  );

  const setHidden = useCallback(
    (id: string, hidden: boolean) => {
      if (id === SidebarItems.Radios) {
        setHideRadiosSection(hidden);
        return;
      }
      const others = hiddenLibraryCategories.filter((other) => other !== id);
      setHiddenLibraryCategories(hidden ? [...others, id] : others);
    },
    [hiddenLibraryCategories, setHiddenLibraryCategories, setHideRadiosSection],
  );

  /** Arranges the categories in `ids`. The default order is kept as none. */
  const arrange = useCallback(
    (ids: string[]) => {
      const arranged = arrangeLibraryCategories(ids).map((item) => item.id);
      const isDefault = arranged.every(
        (id, index) => id === libraryCategories[index].id,
      );
      setLibraryOrder(isDefault ? [] : arranged);
    },
    [setLibraryOrder],
  );

  return { all, visible, isHidden, setHidden, arrange };
}
