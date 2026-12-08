import { create } from "zustand";

/**
 * A page of Discovery's Settings tab. `plugin` is one installed plugin's
 * page, named by `pluginId`.
 */
export type CompanionSettingsSection =
  | "general"
  | "connection"
  | "server"
  | "plugins"
  | "plugin";

interface CompanionSettingsState {
  /**
   * The page shown, or null for the default one: Connection while the
   * server cannot be used, otherwise General. On phones null is the list
   * of pages.
   */
  section: CompanionSettingsSection | null;
  /** The plugin the `plugin` page shows. */
  pluginId: string | null;
  open: (section: CompanionSettingsSection | null) => void;
  openPlugin: (id: string) => void;
}

/**
 * The page Discovery's Settings tab shows. It is not a route parameter:
 * `KeepAliveOutlet` caches the tab by its route, so the page keeps its
 * state here, where other code can open a page before navigating there.
 * Not persisted: a new start begins on the default page.
 */
export const useCompanionSettingsStore = create<CompanionSettingsState>()(
  (set) => ({
    section: null,
    pluginId: null,
    open: (section) => set({ section }),
    openPlugin: (id) => set({ section: "plugin", pluginId: id }),
  }),
);

/**
 * Prepares a way into the Settings tab from elsewhere (the app settings'
 * entry, the tabs' connection gates): it lands on Connection while the
 * server is missing or cannot be used, otherwise on the default page.
 */
export function landOnCompanionSettings(needsConnection: boolean) {
  useCompanionSettingsStore
    .getState()
    .open(needsConnection ? "connection" : null);
}
