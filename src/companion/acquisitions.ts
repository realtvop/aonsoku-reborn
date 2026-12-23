import {
  acquisitionKey,
  type CompanionAcquisition,
  type CompanionAcquisitionList,
  type CompanionAcquisitionRequest,
  type CompanionCapabilities,
  type CompanionRequest,
  canAcquire,
  companionApi,
} from "@aonsoku/core/companion-shared";
import { companionFetch } from "@/companion/client";
import { queryClient } from "@/lib/queryClient";
import { useCompanionStore } from "@/store/companion.store";

/**
 * "Add to library" requests, shared by the Add button and the heart. The
 * list of them is one query (`useCompanionAcquisitions`), which polls while
 * any is active; every answer goes straight into it.
 */

function companionKey(...parts: unknown[]) {
  const { url, token } = useCompanionStore.getState();
  return ["companion", url, token, ...parts];
}

const listKey = () => companionKey("acquisitions");

/** Added or retried on this device, so only it reports their problems. */
const startedHere = new Set<string>();
export const isStartedHere = (id: string) => startedHere.has(id);

/** Whether the connected server is known to add to the library. */
export function canAcquireNow(): boolean {
  return canAcquire(
    queryClient.getQueryData<CompanionCapabilities>(
      companionKey("capabilities"),
    ),
  );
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

/** What the server knows of an item, from a fresh list. */
export async function findAcquisition(item: {
  provider: string;
  externalId: string;
  type: string;
}): Promise<CompanionAcquisition | undefined> {
  const { acquisitions } = await queryClient.fetchQuery({
    queryKey: listKey(),
    queryFn: () => companionFetch(companionApi.acquisitions()),
    staleTime: 0,
  });
  const key = acquisitionKey(item);
  return acquisitions.find((entry) => acquisitionKey(entry) === key);
}

/** Adds an item to the library, or joins the request that exists. */
export async function acquire(request: CompanionAcquisitionRequest) {
  const acquisition = await send(companionApi.acquire(request));
  startedHere.add(acquisition.id);
  return acquisition;
}

export async function retryAcquisition(id: string) {
  startedHere.add(id);
  return send(companionApi.retryAcquisition(id));
}

export async function cancelAcquisition(id: string) {
  startedHere.delete(id);
  return send(companionApi.cancelAcquisition(id));
}
