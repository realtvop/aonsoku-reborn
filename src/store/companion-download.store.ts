import { create } from "zustand";
import type { DiscoveryResult } from "@/companion/types";

/** What the download form needs of an item of a source. */
export type CompanionDownloadTarget = Pick<
  DiscoveryResult,
  "provider" | "externalId" | "type"
> &
  Partial<
    Pick<
      DiscoveryResult,
      "sourceUrl" | "downloadWorkflowIds" | "recommendedWorkflowId"
    >
  >;

/**
 * The item whose download form is open, for menus outside Discovery's
 * pages: the menu closes when it opens, so the form lives in the layout.
 */
export const useCompanionDownload = create<{
  target: CompanionDownloadTarget | null;
}>(() => ({ target: null }));

export function openCompanionDownload(target: CompanionDownloadTarget) {
  useCompanionDownload.setState({ target });
}
