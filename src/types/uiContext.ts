interface ISongInfo {
  songId: string;
  setSongId: (id: string) => void;
  modalOpen: boolean;
  setModalOpen: (open: boolean) => void;
  reset: () => void;
}

interface ISidebar {
  isCollapsed: boolean;
  toggleSidebar: () => void;
  setIsCollapsed: (collapsed: boolean) => void;
  width: number;
  setWidth: (width: number) => void;
  resetWidth: () => void;
  /** The sidebar sections the user folded away. */
  collapsedSections: Record<SidebarSectionId, boolean>;
  toggleSection: (section: SidebarSectionId) => void;
}

export type SidebarSectionId = "library" | "playlists";

interface IRightPanel {
  width: number;
  setWidth: (width: number) => void;
  resetWidth: () => void;
}

interface IMobileSearch {
  query: string;
  setQuery: (query: string) => void;
}

/**
 * The dialogs the account menus open, shared so that the header's, the
 * sidebar's and the phone pages' menus open the same ones.
 */
interface IAccountDialogs {
  shortcutsOpen: boolean;
  setShortcutsOpen: (open: boolean) => void;
  toggleShortcuts: () => void;
  aboutOpen: boolean;
  setAboutOpen: (open: boolean) => void;
}

export interface IUiContext {
  songInfo: ISongInfo;
  sidebar: ISidebar;
  rightPanel: IRightPanel;
  mobileSearch: IMobileSearch;
  accountDialogs: IAccountDialogs;
}
