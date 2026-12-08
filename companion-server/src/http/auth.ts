import { timingSafeEqual } from "node:crypto";
import type { MiddlewareHandler } from "hono";
import type { NavidromeIdentityVerifier } from "../navidrome";
import { ApiError } from "./errors";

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
  const token = extractToken(request);
  if (token && tokenMatches(token, tokens)) return true;
  if (verifier.enabled) {
    const identity = navidromeIdentity(request);
    if (identity) return verifier.isAdmin(identity);
  }
  return false;
}

export function requireAuth(
  tokens: string[],
  verifier: NavidromeIdentityVerifier,
): MiddlewareHandler {
  return async (c, next) => {
    if (c.req.method === "OPTIONS") return next();
    if (!(await isAuthenticated(c.req.raw, tokens, verifier))) {
      throw new ApiError(401, "UNAUTHORIZED", "Authentication required");
    }
    return next();
  };
}
