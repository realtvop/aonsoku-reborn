import { Effect } from "effect";
import type { SubsonicError } from "./models.ts";

const REQUEST_TIMEOUT_MS = 30_000;
const ALTERNATE_AVAILABLE_TIMEOUT_MS = 10_000;

export interface ServerAddresses {
  readonly primaryServerUrl: string;
  readonly fallbackUrl: string | null;
  readonly activeUrl: string;
}

export function isGatewayError(error: SubsonicError): boolean {
  return (
    error.kind === "http" &&
    (error.code === 502 || error.code === 503 || error.code === 504)
  );
}

/** Whether a failed request still shows that the server is there. */
export function isServerAnswer(error: SubsonicError): boolean {
  switch (error.kind) {
    case "connection":
    case "timeout":
    case "network":
    case "transport":
      return false;
    default:
      return !isGatewayError(error);
  }
}

function canTryAlternate(error: SubsonicError, readOnly: boolean): boolean {
  // A connection establishment failure certifies that nothing was sent.
  if (error.kind === "connection") return true;
  if (!readOnly) return false;
  return (
    error.kind === "timeout" ||
    error.kind === "network" ||
    isGatewayError(error)
  );
}

export function serverURLFallback<A>(
  addresses: ServerAddresses,
  readOnly: boolean,
  request: (url: string, timeoutMs: number) => Effect.Effect<A, SubsonicError>,
  stillCurrent: () => boolean = () => true,
): Effect.Effect<{ value: A; activeUrl: string }, SubsonicError> {
  const { primaryServerUrl, fallbackUrl, activeUrl } = addresses;
  const alternate =
    fallbackUrl && fallbackUrl !== primaryServerUrl
      ? activeUrl === primaryServerUrl
        ? fallbackUrl
        : primaryServerUrl
      : null;

  return request(
    activeUrl,
    alternate && readOnly ? ALTERNATE_AVAILABLE_TIMEOUT_MS : REQUEST_TIMEOUT_MS,
  ).pipe(
    Effect.map((value) => ({ value, activeUrl })),
    Effect.catch((error) => {
      if (!alternate || !canTryAlternate(error, readOnly)) {
        return Effect.fail(error);
      }
      return Effect.suspend(() =>
        stillCurrent()
          ? Effect.map(request(alternate, REQUEST_TIMEOUT_MS), (value) => ({
              value,
              activeUrl: alternate,
            }))
          : Effect.interrupt,
      );
    }),
  );
}
