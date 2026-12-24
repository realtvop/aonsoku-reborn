import {
  acquisitionKey,
  type CompanionAcquisition,
  isActiveAcquisition,
  isPendingAcquisition,
} from "@aonsoku/core/companion-shared";
import { useQuery } from "@tanstack/react-query";
import { useEffect, useMemo, useRef } from "react";
import { useTranslation } from "react-i18next";
import { toast } from "react-toastify";
import { useLibrarySongs } from "@/app/hooks/use-source-songs";
import {
  findAddedSongs,
  isStartedHere,
  previewAddItem,
} from "@/companion/acquisitions";
import { queryClient } from "@/lib/queryClient";
import { useCompanionAcquisitions } from "@/queries/companion";
import { router } from "@/routes/router";
import { ROUTES } from "@/routes/routesList";
import { syncService } from "@/service/cache/sync-worker-adapter";
import { useCacheStore } from "@/store/cache.store";
import { useCompanionConnection } from "@/store/companion.store";
import {
  usePlayHistory,
  usePlayHistoryActions,
} from "@/store/playHistory.store";
import type { ISong } from "@/types/responses/song";
import { queryKeys } from "@/utils/queryKeys";

/** The library changed: read it again, and ask the sources what is new. */
async function refreshLibrary() {
  const stale = () => {
    queryClient.invalidateQueries({ queryKey: queryKeys.search });
    queryClient.invalidateQueries({
      predicate: ({ queryKey }) =>
        queryKey[0] === "companion" &&
        ["search", "explore", "feed", "item", "library-page"].includes(
          String(queryKey[3]),
        ),
    });
    // An open page of the library shows its new song or album.
    queryClient.invalidateQueries({ queryKey: queryKeys.album.single });
    queryClient.invalidateQueries({ queryKey: queryKeys.artist.single });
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

const FIND_AGAIN_MS = 5 * 60_000;

const titlesLeft = (item: CompanionAcquisition) =>
  item.pendingTitles?.length ?? 0;

/** Finds the songs the server cannot, now and again until all are there. */
function useFindAddedSongs(items: readonly CompanionAcquisition[]) {
  const { url, token } = useCompanionConnection();
  const pending = items
    .filter(isPendingAcquisition)
    .map((item) => `${item.id}:${titlesLeft(item)}`);
  useQuery({
    queryKey: ["companion", url, token, "added-songs", pending],
    queryFn: ({ signal }) => findAddedSongs(signal),
    enabled: pending.length > 0,
    refetchInterval: FIND_AGAIN_MS,
    staleTime: FIND_AGAIN_MS,
    retry: false,
  });
}

/**
 * Puts the library's own copy in the place of a source's song in the play
 * history, once the song was added and its copy is known. It is saved there,
 * as the server lists only its latest requests.
 */
function useCopiesInHistory(items: readonly CompanionAcquisition[]) {
  const history = usePlayHistory();
  const { replaceInHistory } = usePlayHistoryActions();
  const added = useMemo(() => {
    const ready = new Map(
      items
        .filter((item) => item.type === "track" && item.state === "ready")
        .map((item) => [acquisitionKey(item), item]),
    );
    if (ready.size === 0) return [];
    return history.flatMap((entry) => {
      const item = previewAddItem(entry);
      const found = item && ready.get(acquisitionKey(item));
      const librarySongId = found?.librarySongIds[0];
      return librarySongId
        ? [{ entryId: entry.id, librarySongId, title: found.title }]
        : [];
    });
  }, [items, history]);
  const songs = useLibrarySongs(added);

  useEffect(() => {
    const copies = new Map<string, ISong>();
    for (const { entryId, librarySongId } of added) {
      const copy = songs?.[librarySongId];
      if (copy) copies.set(entryId, copy);
    }
    if (copies.size > 0) replaceInHistory(copies);
  }, [added, songs, replaceInHistory]);
}

const NO_ITEMS: readonly CompanionAcquisition[] = [];

/**
 * Follows the items being added to the library. When one arrives it syncs
 * the library and corrects the play history; when one started on this device
 * needs a person, it says so.
 */
export function CompanionAcquisitionObserver() {
  const { t } = useTranslation();
  const { url } = useCompanionConnection();
  const { data } = useCompanionAcquisitions();
  const before = useRef<{
    url: string;
    items: Map<string, CompanionAcquisition>;
  } | null>(null);
  const items = data?.acquisitions ?? NO_ITEMS;
  useFindAddedSongs(items);
  useCopiesInHistory(items);

  useEffect(() => {
    if (!data) return;
    const known = before.current?.url === url ? before.current.items : null;
    before.current = {
      url,
      items: new Map(data.acquisitions.map((item) => [item.id, item])),
    };
    if (!known) return;

    let arrived = false;
    for (const item of data.acquisitions) {
      const last = known.get(item.id);
      // One that was never seen working had nothing to wait for, and one
      // with songs to be found arrives with each that is.
      if (item.state === "ready" && last) {
        const left = titlesLeft(item);
        arrived ||=
          last.state === "ready" ? left < titlesLeft(last) : left === 0;
      }
      if (last?.state === item.state || isActiveAcquisition(item.state)) {
        continue;
      }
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

  return null;
}
