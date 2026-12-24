import { useMemo } from "react";
import { usePreviews } from "@/app/components/companion/explore";
import { SourceBadge } from "@/app/components/companion/preview-badge";
import { companionMediaUrl } from "@/companion/client";
import { canDownload, resultKey } from "@/companion/results";
import type { DiscoveryResult } from "@/companion/types";
import { cn } from "@/lib/utils";
import {
  useCanAcquire,
  useCompanionReady,
  useDiscoverySearch,
} from "@/queries/companion";
import { useIsOnline } from "@/store/cache.store";
import type { ISong } from "@/types/responses/song";

const LIMIT = 8;
const TRACKS = { providers: [], type: "track" as const, limit: LIMIT };

/**
 * Songs from outside sources for the main search: those the library does not
 * have. It is a query of its own, so library results never wait for it, and
 * it asks nothing without a Companion Server or offline.
 */
export function useOutsideSongs(query: string, enabled: boolean) {
  const { ready, capabilities } = useCompanionReady();
  const isOnline = useIsOnline();
  const canAdd = useCanAcquire();
  const active = Boolean(
    enabled &&
      isOnline &&
      ready &&
      capabilities?.modules.discovery.enabled &&
      capabilities.providers.some(
        (provider) =>
          provider.supportsSearch && provider.status !== "unavailable",
      ),
  );
  const params = useMemo(() => ({ ...TRACKS, query }), [query]);
  const search = useDiscoverySearch(params, active);
  // The words before are not an answer to these.
  const data = search.isPlaceholderData ? undefined : search.data;
  const results = useMemo(
    () => (active ? (data?.results ?? []) : []).filter((r) => !r.librarySongId),
    [active, data],
  );
  const { previews, play } = usePreviews(results, query);
  return {
    results,
    isLoading: active && !data && (search.isFetching || !search.error),
    error: active && !data && !search.isFetching ? search.error : null,
    retry: () => search.refetch(),
    /** The queue song of a result that previews at once. */
    preview: (result: DiscoveryResult): ISong | undefined =>
      previews.get(resultKey(result)),
    play,
    canAdd: (result: DiscoveryResult) =>
      Boolean(canAdd && capabilities && canDownload(result, capabilities)),
  };
}

export type OutsideSongs = ReturnType<typeof useOutsideSongs>;

/** An outside song's cover with its source's icon. */
export function OutsideCover({
  result,
  className,
}: {
  result: DiscoveryResult;
  className?: string;
}) {
  return (
    <div className={cn("relative shrink-0", className)}>
      <div className="size-full overflow-hidden rounded bg-muted shadow">
        {result.artworkUrl && (
          <img
            src={companionMediaUrl(result.artworkUrl)}
            alt=""
            loading="lazy"
            className="size-full object-cover"
          />
        )}
      </div>
      <SourceBadge provider={result.provider} />
    </div>
  );
}
