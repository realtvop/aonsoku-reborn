import {
  type CompanionConnection,
  type CompanionRequest,
  CompanionRequestError,
  fetchCompanion,
  companionMediaUrl as mediaUrl,
} from "@aonsoku/core/companion-shared";
import { useCompanionStore } from "@/store/companion.store";

/**
 * The web side of `@aonsoku/core/companion-shared`: requests, decoding and
 * error mapping live there; this file only adds the saved connection.
 */
export { CompanionRequestError as CompanionError };

function connection(): CompanionConnection {
  const { url, token } = useCompanionStore.getState();
  return { url, token };
}

/**
 * Absolute URL for a media, artwork or SSE path returned by the server.
 * `<audio>`, `<img>` and `EventSource` cannot send headers, so the token
 * rides in `?token=` (the server redacts it from its logs), and only on this
 * server's own paths. Such a URL is built only when an element loads it:
 * the Companion pages, and the player and cover loader for a preview song
 * (`preview-song.ts`), whose queue entry keeps only the token-free path. It
 * never goes into the queue, history, coordination snapshots, logs or
 * system media surfaces.
 */
export function companionMediaUrl(
  path: string,
  conn: CompanionConnection = connection(),
): string {
  return mediaUrl(conn, path);
}

/** Sends a `companionApi` request; throws `CompanionError`. */
export function companionFetch<A>(
  request: CompanionRequest<A>,
  options: {
    conn?: CompanionConnection;
    /** The archive for an upload request. */
    file?: File;
    signal?: AbortSignal;
  } = {},
): Promise<A> {
  const { conn = connection(), ...rest } = options;
  return fetchCompanion(conn, request, rest);
}
