import {
  acquisitionKey,
  acquisitionRequest,
  type CompanionAcquisition,
  type CompanionAcquisitionList,
  type CompanionAcquisitionRequest,
  type CompanionAddState,
  type CompanionCapabilities,
  type CompanionRequest,
  canAcquire,
  companionAddState,
  companionApi,
  companionPreviewItem,
  companionPreviewPath,
  findAddedSongsAsync,
  isPendingAcquisition,
} from "@aonsoku/core/companion-shared";
import { toast } from "react-toastify";
import { companionFetch } from "@/companion/client";
import { companionErrorMessage } from "@/companion/errors";
import type { DiscoveryResult } from "@/companion/types";
import i18n from "@/i18n";
import { queryClient } from "@/lib/queryClient";
import { library } from "@/service/library";
import { search } from "@/service/search";
import { useCompanionStore } from "@/store/companion.store";
import type { ISong } from "@/types/responses/song";

/**
 * "Add to library" requests. The list of them is one query
 * (`useCompanionAcquisitions`), which polls while any is active; every
 * answer goes straight into it.
 */

function companionKey(...parts: unknown[]) {
  const { url, token } = useCompanionStore.getState();
  return ["companion", url, token, ...parts];
}

const listKey = () => companionKey("acquisitions");

/** Added or retried on this device, so only it reports their problems. */
const startedHere = new Set<string>();
export const isStartedHere = (id: string) => startedHere.has(id);

/** What Add to library needs to know of an item. */
export type AddItem = Pick<
  DiscoveryResult,
  | "provider"
  | "externalId"
  | "type"
  | "title"
  | "artist"
  | "album"
  | "durationSec"
  | "inLibrary"
  | "librarySongId"
>;

/** What a preview of a source's song adds; null for any other song. */
export function previewAddItem(
  song: Pick<ISong, "id" | "title" | "artist"> & Partial<ISong>,
): AddItem | null {
  const item = companionPreviewItem(companionPreviewPath(song.id));
  if (!item) return null;
  return {
    ...item,
    type: "track",
    title: song.title,
    artist: song.artist || null,
    album: song.album || null,
    durationSec: song.duration || null,
    inLibrary: false,
  };
}

const cachedAcquisition = (item: AddItem) =>
  queryClient
    .getQueryData<CompanionAcquisitionList>(listKey())
    ?.acquisitions.find(
      (entry) => acquisitionKey(entry) === acquisitionKey(item),
    );

/** An item's state from what is known now, for code outside React. */
export const addStateNow = (item: AddItem): CompanionAddState =>
  companionAddState(item, cachedAcquisition(item));

/** Why the connected server cannot add to the library; null when it can. */
function unavailableReason(): string | null {
  const capabilities = queryClient.getQueryData<CompanionCapabilities>(
    companionKey("capabilities"),
  );
  if (canAcquire(capabilities)) return null;
  if (!capabilities) return i18n.t("companion.unreachable");
  if (capabilities.auth.authenticated === false) {
    return i18n.t("companion.unauthorized");
  }
  const { acquisition } = capabilities.modules;
  return acquisition
    ? i18n.t("companion.add.unavailable", { reason: acquisition.reason ?? "—" })
    : i18n.t("companion.add.unsupported");
}

/**
 * What a press on Add to library does in each state: adds the item, tries a
 * failed one again or opens the run that needs a review. Where the server
 * cannot add, it says why.
 */
export async function pressAdd(
  item: AddItem,
  state: CompanionAddState,
  openRun: (runId: string) => void,
): Promise<void> {
  if (state.kind === "attention" && state.runId) openRun(state.runId);
  if (state.kind !== "add" && state.kind !== "failed") return;
  const reason = unavailableReason();
  if (reason) {
    toast.info(reason);
    return;
  }
  try {
    const failed = state.kind === "failed" && cachedAcquisition(item);
    const request = acquisitionRequest(item);
    if (failed) await retryAcquisition(failed.id);
    else if (request) await acquire(request);
  } catch (error) {
    toast.error(companionErrorMessage(error, i18n.t));
  }
}

/** Adds several items; one that fails is reported and leaves the rest. */
export async function addAll(items: readonly AddItem[]): Promise<void> {
  const reason = unavailableReason();
  if (reason) {
    toast.info(reason);
    return;
  }
  let failure: unknown = null;
  for (const item of items) {
    const state = addStateNow(item);
    if (state.kind !== "add" && state.kind !== "failed") continue;
    try {
      const failed = state.kind === "failed" && cachedAcquisition(item);
      const request = acquisitionRequest(item);
      if (failed) await retryAcquisition(failed.id);
      else if (request) await acquire(request);
    } catch (error) {
      failure ??= error;
    }
  }
  if (failure) toast.error(companionErrorMessage(failure, i18n.t));
}

async function send(request: CompanionRequest<CompanionAcquisition>) {
  const key = listKey();
  const acquisition = await companionFetch(request);
  // A poll that started earlier must not bring the old state back.
  await queryClient.cancelQueries({ queryKey: key });
  queryClient.setQueryData<CompanionAcquisitionList>(key, (list) => ({
    acquisitions: [
      acquisition,
      ...(list?.acquisitions ?? []).filter(({ id }) => id !== acquisition.id),
    ],
  }));
  return acquisition;
}

/** Adds an item to the library, or joins the request that exists. */
async function acquire(request: CompanionAcquisitionRequest) {
  const acquisition = await send(companionApi.acquire(request));
  startedHere.add(acquisition.id);
  return acquisition;
}

async function retryAcquisition(id: string) {
  startedHere.add(id);
  return send(companionApi.retryAcquisition(id));
}

export async function cancelAcquisition(id: string) {
  startedHere.delete(id);
  return send(companionApi.cancelAcquisition(id));
}

/** Acquisitions this device already asked Navidrome to scan for. */
const scanned = new Set<string>();

/**
 * Finds the library songs of added files that the Companion Server cannot
 * look up, with this device's own sign-in; the answers go into the list.
 */
export async function findAddedSongs(signal: AbortSignal) {
  const key = listKey();
  const list = await findAddedSongsAsync(
    {
      list: () => companionFetch(companionApi.acquisitions(), { signal }),
      offer: (id, songs) =>
        companionFetch(companionApi.offerSongs(id, songs), { signal }),
      search: async (title) => {
        const found = await search.get({
          query: title,
          artistCount: 0,
          albumCount: 0,
          songCount: 100,
        });
        return (found?.song ?? []).map((song) => ({
          id: song.id,
          title: song.title,
          artist: song.artist ?? null,
          album: song.album ?? null,
          durationSec: song.duration ?? null,
          sizeBytes: song.size ?? null,
          suffix: song.suffix ?? null,
        }));
      },
      startScan: library.startScan,
      isScanning: async () =>
        String((await library.getScanStatus())?.scanning) === "true",
    },
    scanned,
    signal,
  );
  await queryClient.cancelQueries({ queryKey: key });
  signal.throwIfAborted();
  queryClient.setQueryData<CompanionAcquisitionList>(key, list);
  return list.acquisitions.filter(isPendingAcquisition).length;
}
