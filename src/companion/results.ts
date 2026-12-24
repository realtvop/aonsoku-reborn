import type { CompanionLookupKind } from "@aonsoku/core/companion-shared";
import type { CompanionCapabilities, DiscoveryResult } from "@/companion/types";
import { ROUTES } from "@/routes/routesList";

/** What a source's result can do and where it leads. */

export function resultKey(result: DiscoveryResult) {
  return `${result.provider}:${result.externalId}`;
}

const LOOKUP_KINDS: readonly string[] = ["album", "artist", "playlist"];

/** The page a result opens, when its provider has one for its kind. */
export function itemRoute(
  result: { provider: string; type: string; externalId: string },
  capabilities: CompanionCapabilities,
): string | null {
  if (!LOOKUP_KINDS.includes(result.type)) return null;
  const provider = capabilities.providers.find((p) => p.id === result.provider);
  if (!provider?.lookup?.includes(result.type)) return null;
  return ROUTES.COMPANION.ITEM.PAGE(
    result.provider,
    result.type as CompanionLookupKind,
    result.externalId,
  );
}

/** The artist page of a result, when there is one. */
export function artistRoute(
  result: DiscoveryResult,
  capabilities: CompanionCapabilities,
): string | null {
  return result.artistId
    ? itemRoute(
        {
          provider: result.provider,
          type: "artist",
          externalId: result.artistId,
        },
        capabilities,
      )
    : null;
}

export function canDownload(
  result: DiscoveryResult,
  capabilities: CompanionCapabilities,
) {
  return (
    result.type !== "artist" &&
    capabilities.modules.workflow.enabled &&
    (result.downloadWorkflowIds
      ? result.downloadWorkflowIds.length > 0
      : Boolean(result.sourceUrl))
  );
}
