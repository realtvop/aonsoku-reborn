import type {
  CompanionCapabilities,
  CompanionDiscoveryResult,
  CompanionProvider,
  CompanionSection,
} from "./models.ts";

/** The parts of Explore's landing, shown one at a time. */
export type CompanionExploreTab = "for-you" | "new-releases" | "stations";

const TABS: readonly CompanionExploreTab[] = [
  "for-you",
  "new-releases",
  "stations",
];

/** Sections one provider shows on a tab before "See more". */
export const EXPLORE_GROUP_SECTIONS = 6;

/**
 * The tab a feed belongs to: a plugin's own feeds go with For You. Null for
 * the charts, which older servers still send.
 */
function tabOf(feed: string | null): CompanionExploreTab | null {
  if (feed === "charts") return null;
  return feed === "new-releases" ? "new-releases" : "for-you";
}

/** The providers that can fill a tab now, in the server's order. */
export function exploreProviders(
  capabilities: Pick<CompanionCapabilities, "providers">,
  tab: CompanionExploreTab,
): CompanionProvider[] {
  return capabilities.providers.filter(
    (provider) =>
      provider.status !== "unavailable" &&
      (tab === "stations"
        ? provider.stations === true
        : (provider.feeds ?? []).some((feed) => tabOf(feed) === tab)),
  );
}

/** The tabs a provider can fill; none leaves only the search. */
export function exploreTabs(
  capabilities: Pick<CompanionCapabilities, "providers">,
): CompanionExploreTab[] {
  return TABS.filter((tab) => exploreProviders(capabilities, tab).length > 0);
}

/** What one provider has on a tab. */
export interface CompanionExploreGroup {
  provider: string;
  sections: CompanionSection[];
  stations: CompanionDiscoveryResult[];
}

/** A tab's content by provider, in the server's order, or of one only. */
export function exploreGroups(
  content: {
    readonly sections: readonly CompanionSection[];
    readonly stations: readonly CompanionDiscoveryResult[];
  },
  tab: CompanionExploreTab,
  only: string | null,
): CompanionExploreGroup[] {
  const groups = new Map<string, CompanionExploreGroup>();
  const group = (provider: string) => {
    let found = groups.get(provider);
    if (!found) {
      found = { provider, sections: [], stations: [] };
      groups.set(provider, found);
    }
    return found;
  };
  if (tab === "stations") {
    for (const station of content.stations) {
      group(station.provider).stations.push(station);
    }
  } else {
    for (const section of content.sections) {
      if (tabOf(section.feed) === tab) {
        group(section.provider).sections.push(section);
      }
    }
  }
  return [...groups.values()].filter(
    ({ provider }) => only === null || provider === only,
  );
}
