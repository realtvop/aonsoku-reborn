import type { CompanionWorkflowSource } from "@aonsoku/core/companion-shared";
import { create } from "zustand";

/**
 * A page of Discovery's Settings tab. `plugin` is one installed plugin's
 * page, named by `pluginId`; `workflow` is one workflow file's editor,
 * named by `workflow`.
 */
export type CompanionSettingsSection =
  | "general"
  | "connection"
  | "server"
  | "workflows"
  | "workflow"
  | "plugins"
  | "plugin";

/** The workflow file an editor page shows. */
export interface CompanionWorkflowTarget {
  source: CompanionWorkflowSource;
  file: string;
  /** A custom file not saved yet, started from a template with this id. */
  newId?: string;
}

export type CompanionWorkflowEditorMode = "form" | "yaml";

interface Page {
  section: CompanionSettingsSection | null;
  pluginId: string | null;
  workflow: CompanionWorkflowTarget | null;
}

interface CompanionSettingsState extends Page {
  /** The workflow editor's last mode, kept when another file opens. */
  workflowMode: CompanionWorkflowEditorMode;
  /** The workflow editor has unsaved changes. */
  dirty: boolean;
  /** A page change waiting until the user discards those changes. */
  leaving: Page | null;
  /**
   * Shows a page, or the default one for null. While the workflow editor
   * has unsaved changes the change waits for `confirmLeave`, unless
   * `discard` says the changes may go.
   */
  open: (section: CompanionSettingsSection | null, discard?: boolean) => void;
  openPlugin: (id: string) => void;
  openWorkflow: (target: CompanionWorkflowTarget, discard?: boolean) => void;
  confirmLeave: () => void;
  cancelLeave: () => void;
  setDirty: (dirty: boolean) => void;
  setWorkflowMode: (mode: CompanionWorkflowEditorMode) => void;
}

function samePage(a: Page, b: Page) {
  if (a.section !== b.section) return false;
  if (a.section === "plugin") return a.pluginId === b.pluginId;
  if (a.section === "workflow") {
    return (
      a.workflow?.source === b.workflow?.source &&
      a.workflow?.file === b.workflow?.file &&
      a.workflow?.newId === b.workflow?.newId
    );
  }
  return true;
}

/**
 * The page Discovery's Settings tab shows. It is not a route parameter:
 * `KeepAliveOutlet` caches the tab by its route, so the page keeps its
 * state here, where other code can open a page before navigating there.
 * Not persisted: a new start begins on the default page.
 */
export const useCompanionSettingsStore = create<CompanionSettingsState>()(
  (set) => {
    const go = (patch: Partial<Page>, discard = false) =>
      set((state) => {
        const page: Page = {
          section: state.section,
          pluginId: state.pluginId,
          workflow: state.workflow,
          ...patch,
        };
        if (samePage(state, page)) return {};
        if (state.dirty && !discard) return { leaving: page };
        return { ...page, dirty: false, leaving: null };
      });
    return {
      section: null,
      pluginId: null,
      workflow: null,
      workflowMode: "form",
      dirty: false,
      leaving: null,
      open: (section, discard) => go({ section }, discard),
      openPlugin: (id) => go({ section: "plugin", pluginId: id }),
      openWorkflow: (target, discard) =>
        go({ section: "workflow", workflow: target }, discard),
      confirmLeave: () =>
        set((state) =>
          state.leaving
            ? { ...state.leaving, dirty: false, leaving: null }
            : {},
        ),
      cancelLeave: () => set({ leaving: null }),
      setDirty: (dirty) => set({ dirty }),
      setWorkflowMode: (mode) => set({ workflowMode: mode }),
    };
  },
);

/**
 * Prepares a way into the Settings tab from elsewhere (the app settings'
 * entry, the tabs' connection gates): it lands on Connection while the
 * server is missing or cannot be used, otherwise on the default page. A
 * workflow with unsaved changes stays open.
 */
export function landOnCompanionSettings(needsConnection: boolean) {
  const state = useCompanionSettingsStore.getState();
  if (state.dirty) return;
  state.open(needsConnection ? "connection" : null);
}
