import {
  type CompanionConnection,
  useCompanionStore,
} from "@/store/companion.store";

export class CompanionError extends Error {
  constructor(
    readonly status: number,
    readonly code: string,
    message: string,
    readonly details: Record<string, unknown> = {},
  ) {
    super(message);
  }
}

function connection(): CompanionConnection {
  const { url, token } = useCompanionStore.getState();
  if (!url) {
    throw new CompanionError(0, "NOT_CONFIGURED", "Companion is not set up");
  }
  return { url, token };
}

/**
 * Absolute URL for a media, artwork or SSE path returned by the server.
 * `<audio>`, `<img>` and `EventSource` cannot send headers, so the token
 * rides in `?token=` (the server redacts it from its logs). These URLs stay
 * inside the Companion pages and the isolated preview player: never in the
 * main queue, history, coordination snapshots or system media surfaces.
 */
export function companionMediaUrl(
  path: string,
  conn: CompanionConnection = connection(),
): string {
  const url = new URL(path, `${conn.url}/`);
  if (conn.token) url.searchParams.set("token", conn.token);
  return url.toString();
}

export async function companionRequest<T>(
  path: string,
  init: RequestInit & { json?: unknown; conn?: CompanionConnection } = {},
): Promise<T> {
  const { json, conn: given, ...rest } = init;
  const conn = given ?? connection();
  const headers = new Headers(rest.headers);
  if (conn.token) headers.set("Authorization", `Bearer ${conn.token}`);
  if (json !== undefined) headers.set("Content-Type", "application/json");

  let response: Response;
  try {
    response = await fetch(`${conn.url}${path}`, {
      ...rest,
      headers,
      body: json !== undefined ? JSON.stringify(json) : rest.body,
    });
  } catch (error) {
    throw new CompanionError(
      0,
      "NETWORK",
      error instanceof Error ? error.message : String(error),
    );
  }

  if (response.status === 204) return undefined as T;
  const text = await response.text();
  let body: unknown = null;
  if (text) {
    try {
      body = JSON.parse(text);
    } catch {
      body = null;
    }
  }
  if (!response.ok) {
    const error = (body as { error?: Record<string, unknown> } | null)?.error;
    throw new CompanionError(
      response.status,
      typeof error?.code === "string" ? error.code : `HTTP_${response.status}`,
      typeof error?.message === "string"
        ? error.message
        : `HTTP ${response.status}`,
      (error?.details as Record<string, unknown>) ?? {},
    );
  }
  return body as T;
}
