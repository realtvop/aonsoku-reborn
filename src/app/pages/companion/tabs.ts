import { lazyWithPreload } from "@/utils/lazy-with-preload";

/**
 * The Companion tab pages. Each is its own route, so the shell loads the
 * others once one of them shows: switching tabs then renders at once,
 * keeping the header and tabs on screen, instead of blanking the page
 * while a tab's code loads.
 */
export const CompanionDiscover = lazyWithPreload(
  () => import("@/app/pages/companion/discover"),
);
export const CompanionRuns = lazyWithPreload(
  () => import("@/app/pages/companion/runs"),
);
export const CompanionFiles = lazyWithPreload(
  () => import("@/app/pages/companion/files"),
);
export const CompanionSettings = lazyWithPreload(
  () => import("@/app/pages/companion/settings"),
);

export function preloadCompanionTabs() {
  for (const tab of [
    CompanionDiscover,
    CompanionRuns,
    CompanionFiles,
    CompanionSettings,
  ]) {
    tab.preload().catch(() => {
      // A failed preload leaves the tab to load, and report, when opened.
    });
  }
}
