import { protocol } from "electron";
import { subsonicFetch } from "./bridge/http-agent";
import { desktopNativeBridgeService } from "./bridge/ipc";
import { companionPreviewUrl, isCompanionPreviewId } from "./companion-preview";
import { AsyncLimiter } from "./concurrency";
import { getDesktopNativeDataService } from "./data/ipc";

export const DESKTOP_MEDIA_SCHEME = "aonsoku-media";

/**
 * Bounded-concurrency limiter for the `aonsoku-media://` image proxy.
 *
 * A 50-item album grid fires up to 50 `getCoverArt` requests at once; without
 * a cap they saturate the Subsonic origin's connection pool and starve every
 * other IPC handler on the main event loop (metadata reads, stream setup, …).
 * The limiter queues excess requests — the renderer `<img>` retries on its
 * own, so a short queue delay is harmless and far better than a stalled pool.
 *
 * 6 leaves ample headroom for the long-lived `stream` connection and metadata
 * traffic that share the same origin/dispatcher.
 */
const imageProxyLimiter = new AsyncLimiter(6);

/** Abort image-proxy fetches that stall (display path must not hang forever). */
const IMAGE_PROXY_TIMEOUT_MS = 15_000;

/** Cached cover is reused only when at least as large as the request. */
function isCoverSizeAtLeast(
  cachedSize: string | undefined,
  requestedSize: string | undefined,
): boolean {
  if (!requestedSize) return true;
  const requested = Number(requestedSize);
  if (!Number.isFinite(requested) || requested <= 0) return true;
  const cached = Number(cachedSize);
  if (!Number.isFinite(cached) || cached <= 0) return true;
  return cached >= requested;
}

function waitForSharedImage<T>(
  promise: Promise<T>,
  signal: AbortSignal,
): Promise<T> {
  if (signal.aborted) return Promise.reject(signal.reason);
  return new Promise((resolve, reject) => {
    const aborted = () => reject(signal.reason);
    signal.addEventListener("abort", aborted, { once: true });
    promise.then(resolve, reject).finally(() => {
      signal.removeEventListener("abort", aborted);
    });
  });
}

export function registerDesktopMediaScheme(): void {
  protocol.registerSchemesAsPrivileged([
    {
      scheme: DESKTOP_MEDIA_SCHEME,
      privileges: {
        standard: true,
        secure: true,
        supportFetchAPI: true,
        stream: true,
      },
    },
  ]);
}

export function setupDesktopMediaProtocol(): void {
  protocol.handle(DESKTOP_MEDIA_SCHEME, async (request) => {
    const incoming = new URL(request.url);
    // Chromium lowercases hosts for this standard scheme, including getCoverArt.
    const operation = (
      incoming.hostname || incoming.pathname.replace(/^\//, "")
    ).toLowerCase();
    const query = Object.fromEntries(incoming.searchParams.entries());
    if (operation === "cached") {
      const cached = await getDesktopNativeDataService()?.readCover(
        query.id ?? "",
      );
      return cached
        ? new Response(Uint8Array.from(cached.data), {
            headers: { "Content-Type": cached.contentType },
          })
        : new Response("Cached media not found", { status: 404 });
    }
    const path =
      operation === "getcoverart"
        ? "/getCoverArt.view"
        : operation === "getavatar"
          ? "/getAvatar.view"
          : operation === "stream"
            ? "/stream.view"
            : null;
    if (!path)
      return new Response("Unsupported media operation", { status: 404 });

    // A Companion preview (song or artwork) loads from this device's
    // Companion connection, never from the disk cache; the URL with its
    // token stays in this process.
    if (
      (operation === "stream" || operation === "getcoverart") &&
      isCompanionPreviewId(query.id)
    ) {
      return operation === "stream"
        ? proxyCompanionPreview(query.id, request, request.signal)
        : imageProxyLimiter.run(() =>
            proxyCompanionPreview(
              query.id,
              request,
              AbortSignal.any([
                request.signal,
                AbortSignal.timeout(IMAGE_PROXY_TIMEOUT_MS),
              ]),
            ),
          );
    }

    // Image operations: prefer disk cache, then bounded-concurrency fetch
    // with a stall timeout. Stream stays unthrottled (long-lived, streaming).
    if (operation === "getcoverart" || operation === "getavatar") {
      const cacheKey =
        operation === "getcoverart" ? (query.id ?? "") : (query.username ?? "");
      const requestedSize =
        typeof query.size === "string" ? query.size : undefined;
      try {
        return await imageProxyLimiter.run(() =>
          proxyImage(operation, cacheKey, requestedSize, query, request),
        );
      } catch (error) {
        return new Response(
          error instanceof Error ? error.message : String(error),
          { status: 502 },
        );
      }
    }

    // stream.view — long-lived streaming response. It stays on Node's default
    // global `fetch` (no body timeout) so backpressure during buffered playback
    // never aborts the connection. Pool separation is still achieved: images
    // and metadata were moved off the default agent onto `subsonicDispatcher`,
    // so the stream no longer competes with an unbounded image flood for the
    // default pool's connections.
    try {
      return await fetch(desktopNativeBridgeService.getMediaUrl(path, query), {
        headers: request.headers,
        signal: request.signal,
      });
    } catch (error) {
      return new Response(
        error instanceof Error ? error.message : String(error),
        { status: 502 },
      );
    }
  });
}

/**
 * Serve a Companion preview's media or artwork. Only the Range header is
 * forwarded, and failures carry no URL.
 */
async function proxyCompanionPreview(
  id: string,
  request: Request,
  signal: AbortSignal,
): Promise<Response> {
  const url = companionPreviewUrl(id);
  if (!url) {
    return new Response("No Companion Server is connected", { status: 404 });
  }
  const headers = new Headers();
  const range = request.headers.get("range");
  if (range) headers.set("range", range);
  try {
    const response = await fetch(url, { headers, signal });
    const forwarded = new Headers();
    for (const name of [
      "accept-ranges",
      "content-length",
      "content-range",
      "content-type",
    ]) {
      const value = response.headers.get(name);
      if (value) forwarded.set(name, value);
    }
    return new Response(response.body, {
      status: response.status,
      headers: forwarded,
    });
  } catch {
    return new Response("Companion media is unavailable", { status: 502 });
  }
}

/**
 * Serve a single `getCoverArt`/`getAvatar` request.
 *
 * 1. Try the disk cache (`readCoverWithMeta`). If present and large enough,
 *    return it directly — no network, no connection-pool slot consumed.
 * 2. Otherwise ask `DesktopNativeDataService` for the image. The service owns
 *    cross-caller dedupe, size upgrades and atomic cache publication, so the
 *    display request shares work with renderer auto-cache and native sync.
 * 3. Only the display wait observes `request.signal` and the stall timeout.
 *    Cancelling one `<img>` request must not abort shared cache population.
 */
async function proxyImage(
  operation: "getcoverart" | "getavatar",
  cacheKey: string,
  requestedSize: string | undefined,
  query: Record<string, string>,
  request: Request,
): Promise<Response> {
  const dataService = getDesktopNativeDataService();
  if (cacheKey && dataService) {
    try {
      const cached = await dataService.readCoverWithMeta(cacheKey);
      if (cached && isCoverSizeAtLeast(cached.coverSize, requestedSize)) {
        return new Response(new Uint8Array(cached.data), {
          status: 200,
          headers: { "Content-Type": cached.contentType },
        });
      }
    } catch {
      // Cache read failure — fall through to the network path.
    }

    const timeoutSignal = AbortSignal.any([
      request.signal,
      AbortSignal.timeout(IMAGE_PROXY_TIMEOUT_MS),
    ]);
    const download =
      operation === "getcoverart"
        ? dataService.downloadCoverImage({
            coverArtId: cacheKey,
            size: requestedSize ?? "",
          })
        : dataService.downloadAvatar({
            username: cacheKey,
            size: requestedSize ?? "",
          });
    await waitForSharedImage(download, timeoutSignal);
    const cached = await dataService.readCoverWithMeta(cacheKey);
    if (!cached) throw new Error("Downloaded media was not published");
    return new Response(new Uint8Array(cached.data), {
      status: 200,
      headers: { "Content-Type": cached.contentType },
    });
  }

  // Startup can briefly precede native-data IPC setup. Keep the direct proxy
  // as a no-cache fallback for that window only.
  const path =
    operation === "getcoverart" ? "/getCoverArt.view" : "/getAvatar.view";
  const timeoutSignal = AbortSignal.any([
    request.signal,
    AbortSignal.timeout(IMAGE_PROXY_TIMEOUT_MS),
  ]);
  return subsonicFetch(desktopNativeBridgeService.getMediaUrl(path, query), {
    headers: request.headers,
    signal: timeoutSignal,
  });
}
