import { stat } from "node:fs/promises";
import { ApiError } from "./errors";

export type ByteRange = { start: number; end: number };

/**
 * Parses a single-range `Range` header against a resource of `size` bytes.
 * Returns `null` for no/ignored range and `"unsatisfiable"` for a range that
 * starts past the end. Multi-range requests are served whole.
 */
export function parseRange(
  header: string | null | undefined,
  size: number,
): ByteRange | null | "unsatisfiable" {
  if (!header) return null;
  const match = /^bytes=(\d*)-(\d*)$/.exec(header.trim());
  if (!match) return null;
  const [, startText, endText] = match;
  if (startText === "" && endText === "") return null;

  if (startText === "") {
    const suffix = Number(endText);
    if (suffix === 0) return "unsatisfiable";
    return { start: Math.max(0, size - suffix), end: size - 1 };
  }
  const start = Number(startText);
  if (start >= size) return "unsatisfiable";
  const end = endText === "" ? size - 1 : Math.min(Number(endText), size - 1);
  if (end < start) return null;
  return { start, end };
}

/** Serves a local file with `Accept-Ranges` / `206 Partial Content` support. */
export async function serveFile(
  request: Request,
  filePath: string,
  mimeType: string,
  extraHeaders: Record<string, string> = {},
): Promise<Response> {
  let size: number;
  try {
    size = (await stat(filePath)).size;
  } catch {
    throw new ApiError(404, "NOT_FOUND", "File not found");
  }
  const file = Bun.file(filePath);
  const headers: Record<string, string> = {
    "Accept-Ranges": "bytes",
    "Content-Type": mimeType,
    "Cache-Control": "private, max-age=0, must-revalidate",
    ...extraHeaders,
  };
  const range = parseRange(request.headers.get("range"), size);
  if (range === "unsatisfiable") {
    return new Response(null, {
      status: 416,
      headers: { ...headers, "Content-Range": `bytes */${size}` },
    });
  }
  if (range === null) {
    const body = request.method === "HEAD" ? null : file;
    return new Response(body, {
      status: 200,
      headers: { ...headers, "Content-Length": String(size) },
    });
  }
  const length = range.end - range.start + 1;
  const body =
    request.method === "HEAD" ? null : file.slice(range.start, range.end + 1);
  return new Response(body, {
    status: 206,
    headers: {
      ...headers,
      "Content-Length": String(length),
      "Content-Range": `bytes ${range.start}-${range.end}/${size}`,
    },
  });
}

const RELAYED_HEADERS = [
  "content-type",
  "content-length",
  "content-range",
  "accept-ranges",
  "last-modified",
  "etag",
];

/**
 * Proxies an upstream media URL, forwarding the client's `Range` header and
 * relaying the partial-content headers, so the browser can seek without
 * touching the upstream origin (no CORS).
 */
const UPSTREAM_HEADERS_TIMEOUT_MS = 20_000;

export async function proxyMedia(
  request: Request,
  upstreamUrl: string,
  upstreamHeaders: Record<string, string> = {},
  fallbackMime = "application/octet-stream",
): Promise<Response> {
  const headers = new Headers(upstreamHeaders);
  const range = request.headers.get("range");
  if (range) headers.set("Range", range);
  // The upstream must start answering within 20 s; the body itself may
  // stream for as long as the client listens.
  const controller = new AbortController();
  const onAbort = () => controller.abort();
  request.signal.addEventListener("abort", onAbort, { once: true });
  const timer = setTimeout(
    () => controller.abort(new DOMException("timeout", "TimeoutError")),
    UPSTREAM_HEADERS_TIMEOUT_MS,
  );
  let upstream: Response;
  try {
    upstream = await fetch(upstreamUrl, {
      method: request.method === "HEAD" ? "HEAD" : "GET",
      headers,
      redirect: "follow",
      signal: controller.signal,
    });
  } catch (error) {
    request.signal.removeEventListener("abort", onAbort);
    const timedOut = controller.signal.reason?.name === "TimeoutError";
    throw new ApiError(
      timedOut ? 504 : 502,
      timedOut ? "TIMEOUT" : "UPSTREAM_ERROR",
      timedOut
        ? "The media source did not answer in time"
        : "Upstream media request failed",
      { reason: String(error) },
    );
  } finally {
    clearTimeout(timer);
  }
  if (!upstream.ok && upstream.status !== 206 && upstream.status !== 416) {
    throw new ApiError(502, "UPSTREAM_ERROR", "Upstream media request failed", {
      status: upstream.status,
    });
  }
  const out = new Headers();
  for (const name of RELAYED_HEADERS) {
    const value = upstream.headers.get(name);
    if (value) out.set(name, value);
  }
  if (!out.has("content-type")) out.set("content-type", fallbackMime);
  if (!out.has("accept-ranges")) out.set("accept-ranges", "bytes");
  out.set("cache-control", "private, no-store");
  return new Response(upstream.body, { status: upstream.status, headers: out });
}
