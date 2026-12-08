import { timingSafeEqual } from "node:crypto";
import type { MiddlewareHandler } from "hono";
import type { NavidromeIdentityVerifier } from "../navidrome";
import { ApiError } from "./errors";
import { type AuthThrottle, clientAddress } from "./throttle";

export type AuthMode = "bearer" | "navidrome";

/** Reads the token from `Authorization: Bearer` or the `?token=` query. */
export function extractToken(request: Request): string | null {
  const header = request.headers.get("authorization");
  if (header) {
    const match = /^Bearer\s+(.+)$/i.exec(header.trim());
    if (match) return match[1].trim();
  }
  const query = new URL(request.url).searchParams.get("token");
  return query && query.length > 0 ? query : null;
}

export function tokenMatches(candidate: string, tokens: string[]): boolean {
  const given = Buffer.from(candidate);
  let ok = false;
  for (const token of tokens) {
    const expected = Buffer.from(token);
    if (
      expected.length === given.length &&
      timingSafeEqual(expected, given) &&
      expected.length > 0
    ) {
      ok = true;
    }
  }
  return ok;
}

/** Parses `X-Navidrome-Auth: u=…&t=…&s=…` with `X-Navidrome-Origin`. */
function navidromeIdentity(request: Request) {
  const origin = request.headers.get("x-navidrome-origin");
  const auth = request.headers.get("x-navidrome-auth");
  if (!origin || !auth) return null;
  const params = new URLSearchParams(auth);
  const u = params.get("u");
  const t = params.get("t");
  const s = params.get("s");
  if (!u || !t || !s) return null;
  let normalized: string;
  try {
    normalized = new URL(origin).origin;
  } catch {
    return null;
  }
  return { origin: normalized, username: u, u, t, s };
}

export async function isAuthenticated(
  request: Request,
  tokens: string[],
  verifier: NavidromeIdentityVerifier,
): Promise<boolean> {
  return (await authenticate(request, tokens, verifier)) === "ok";
}

/** `none`: no credentials were sent; `wrong`: they were, and failed. */
export async function authenticate(
  request: Request,
  tokens: string[],
  verifier: NavidromeIdentityVerifier,
): Promise<"ok" | "wrong" | "none"> {
  const token = extractToken(request);
  if (token && tokenMatches(token, tokens)) return "ok";
  if (verifier.enabled) {
    const identity = navidromeIdentity(request);
    if (identity) return (await verifier.isAdmin(identity)) ? "ok" : "wrong";
  }
  return token ? "wrong" : "none";
}

export interface AuthGuard {
  tokens: string[];
  verifier: NavidromeIdentityVerifier;
  throttle: AuthThrottle;
  trustProxy: boolean;
}

/**
 * Checks a request's credentials with the throttle applied: a blocked
 * address gets 429 before its token is looked at, so it cannot keep
 * guessing.
 */
export async function guardedAuth(
  request: Request,
  env: unknown,
  guard: AuthGuard,
): Promise<boolean> {
  const address = clientAddress(request, env, guard.trustProxy);
  const presented =
    extractToken(request) !== null || request.headers.has("x-navidrome-auth");
  if (presented) guard.throttle.check(address);
  const result = await authenticate(request, guard.tokens, guard.verifier);
  if (result === "ok") guard.throttle.succeed(address);
  else if (result === "wrong") guard.throttle.fail(address);
  return result === "ok";
}

export function requireAuth(guard: AuthGuard): MiddlewareHandler {
  return async (c, next) => {
    if (c.req.method === "OPTIONS") return next();
    if (!(await guardedAuth(c.req.raw, c.env, guard))) {
      throw new ApiError(401, "UNAUTHORIZED", "Authentication required");
    }
    return next();
  };
}
