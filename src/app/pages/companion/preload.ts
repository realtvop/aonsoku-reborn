import { lazyWithPreload } from "@/utils/lazy-with-preload";

/**
 * The Companion pages a press away from Discovery. Each is its own route, so
 * Discovery loads them once it shows: opening one then renders at once
 * instead of blanking the page while its code loads.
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
export const CompanionFeed = lazyWithPreload(
  () => import("@/app/pages/companion/feed"),
);
export const CompanionItem = lazyWithPreload(
  () => import("@/app/pages/companion/item"),
);

export function preloadCompanionPages() {
  for (const page of [
    CompanionRuns,
    CompanionFiles,
    CompanionSettings,
    CompanionFeed,
    CompanionItem,
  ]) {
    page.preload().catch(() => {
      // A failed preload leaves the page to load, and report, when opened.
    });
  }
}
