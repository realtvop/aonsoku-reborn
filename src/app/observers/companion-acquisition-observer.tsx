import {
  type CompanionAcquisition,
  isActiveAcquisition,
} from "@aonsoku/core/companion-shared";
import { useEffect, useRef, useState } from "react";
import { useTranslation } from "react-i18next";
import { toast } from "react-toastify";
import { isStartedHere } from "@/companion/acquisitions";
import { settleCompanionHearts } from "@/companion/hearts";
import { queryClient } from "@/lib/queryClient";
import { useCompanionAcquisitions } from "@/queries/companion";
import { router } from "@/routes/router";
import { ROUTES } from "@/routes/routesList";
import { syncService } from "@/service/cache/sync-worker-adapter";
import { useCacheStore, useIsOnline } from "@/store/cache.store";
import { useCompanionConnection } from "@/store/companion.store";
import { useCompanionHeartsStore } from "@/store/companion-hearts.store";
import { queryKeys } from "@/utils/queryKeys";

const RETRY_MS = 30_000;

/** The library changed: read it again, and ask the sources what is new. */
async function refreshLibrary() {
  const stale = () => {
    queryClient.invalidateQueries({ queryKey: queryKeys.search });
    queryClient.invalidateQueries({
      predicate: ({ queryKey }) =>
        queryKey[0] === "companion" &&
        ["search", "explore", "feed", "item"].includes(String(queryKey[3])),
    });
  };
  // The search asks the server, so it need not wait for the sync.
  stale();
  try {
    await syncService.syncIncremental({
      includeCoverArt: useCacheStore.getState().settings.syncCoverArt,
      includeFullSongs: true,
    });
  } catch (error) {
    console.warn("[companion] library sync failed", error);
  }
}

/**
 * Follows the items being added to the library. When one arrives it syncs
 * the library and favorites the ones that were hearted; when one started on
 * this device needs a person, it says so.
 */
export function CompanionAcquisitionObserver() {
  const { t } = useTranslation();
  const { url } = useCompanionConnection();
  const isOnline = useIsOnline();
  const { data } = useCompanionAcquisitions();
  const hearts = useCompanionHeartsStore((state) => state.hearts);
  const [attempt, setAttempt] = useState(0);
  const before = useRef<{
    url: string;
    states: Map<string, CompanionAcquisition["state"]>;
  } | null>(null);

  useEffect(() => {
    if (!data) return;
    const known = before.current?.url === url ? before.current.states : null;
    const states = new Map(
      data.acquisitions.map((item) => [item.id, item.state]),
    );
    before.current = { url, states };
    if (!known) return;

    let arrived = false;
    for (const item of data.acquisitions) {
      const last = known.get(item.id);
      if (last === item.state || isActiveAcquisition(item.state)) continue;
      // One that was never seen working had nothing to wait for.
      if (item.state === "ready") arrived ||= last !== undefined;
      if (!isStartedHere(item.id)) continue;
      const { runId } = item;
      if (item.state === "needs_attention" && runId) {
        toast.info(t("companion.add.needsAttention", { title: item.title }), {
          onClick: () => router.navigate(ROUTES.COMPANION.RUN.PAGE(runId)),
        });
      } else if (item.state === "failed") {
        toast.error(
          t("companion.add.failed", {
            title: item.title,
            message: item.error?.message ?? "",
          }),
        );
      }
    }
    if (arrived) refreshLibrary();
  }, [data, url, t]);

  // biome-ignore lint/correctness/useExhaustiveDependencies: a changed heart or another attempt looks again.
  useEffect(() => {
    if (!data || !isOnline) return;
    let timer: ReturnType<typeof setTimeout> | undefined;
    let stopped = false;
    settleCompanionHearts(data.acquisitions).then((done) => {
      if (!done && !stopped) {
        timer = setTimeout(() => setAttempt((count) => count + 1), RETRY_MS);
      }
    });
    return () => {
      stopped = true;
      clearTimeout(timer);
    };
  }, [data, hearts, isOnline, attempt]);

  return null;
}
