import { createHash } from "node:crypto";
import type { Config } from "./config";
import { errorMessage } from "./http/errors";
import { logger } from "./log";
import { randomToken } from "./util/ids";

const log = logger("navidrome");
const CLIENT = "aonsoku-companion";
const API_VERSION = "1.16.1";

export function subsonicToken(password: string, salt: string): string {
  return createHash("md5")
    .update(password + salt)
    .digest("hex");
}

/** One Subsonic call with the server's own account; throws unless it is ok. */
export async function subsonicRequest(
  navidrome: { url: string; username: string; password: string },
  method: string,
  params: Record<string, string> = {},
): Promise<Record<string, unknown>> {
  const salt = randomToken(9);
  const url = new URL(`${navidrome.url}/rest/${method}`);
  for (const [key, value] of Object.entries(params)) {
    url.searchParams.set(key, value);
  }
  url.searchParams.set("u", navidrome.username);
  url.searchParams.set("t", subsonicToken(navidrome.password, salt));
  url.searchParams.set("s", salt);
  url.searchParams.set("v", API_VERSION);
  url.searchParams.set("c", CLIENT);
  url.searchParams.set("f", "json");
  const response = await fetch(url, { signal: AbortSignal.timeout(15_000) });
  const body = (await response.json()) as {
    "subsonic-response"?: Record<string, unknown> & {
      status?: string;
      error?: { message?: string };
    };
  };
  const root = body["subsonic-response"];
  if (root?.status !== "ok") {
    throw new Error(
      root?.error?.message ?? `Navidrome answered HTTP ${response.status}`,
    );
  }
  return root;
}

/** Triggers Navidrome library scans, coalescing bursts into one request. */
export class NavidromeScanner {
  #timer: ReturnType<typeof setTimeout> | null = null;
  /** Called after Navidrome accepted a scan. */
  onScan: (() => void) | null = null;

  constructor(private readonly config: Config) {}

  get configured(): boolean {
    return this.config.navidrome !== null;
  }

  /** Schedules a debounced scan; returns whether a scan will be triggered. */
  schedule(): boolean {
    const navidrome = this.config.navidrome;
    if (!navidrome) return false;
    if (this.#timer) clearTimeout(this.#timer);
    this.#timer = setTimeout(() => {
      this.#timer = null;
      this.scanNow().catch((error) =>
        log.warn(`startScan failed: ${errorMessage(error)}`),
      );
    }, navidrome.scanDebounceMs);
    return true;
  }

  async scanNow(): Promise<boolean> {
    const navidrome = this.config.navidrome;
    if (!navidrome) return false;
    await subsonicRequest(navidrome, "startScan");
    log.info("Navidrome scan started");
    this.onScan?.();
    return true;
  }

  dispose() {
    if (this.#timer) clearTimeout(this.#timer);
  }
}

export interface NavidromeIdentity {
  origin: string;
  username: string;
  u: string;
  t: string;
  s: string;
}

/**
 * Verifies a Subsonic token against an allowed Navidrome origin and requires
 * the account's `adminRole`. Results are cached for five minutes.
 */
export class NavidromeIdentityVerifier {
  #cache = new Map<string, { admin: boolean; expires: number }>();

  constructor(private readonly allowedOrigins: string[]) {}

  get enabled() {
    return this.allowedOrigins.length > 0;
  }

  isAllowedOrigin(origin: string) {
    return this.allowedOrigins.includes(origin);
  }

  async isAdmin(identity: NavidromeIdentity): Promise<boolean> {
    if (!this.isAllowedOrigin(identity.origin)) return false;
    const key = createHash("sha256")
      .update(`${identity.origin}\n${identity.u}\n${identity.t}\n${identity.s}`)
      .digest("hex");
    const cached = this.#cache.get(key);
    if (cached && cached.expires > Date.now()) return cached.admin;

    const url = new URL(`${identity.origin}/rest/getUser`);
    url.searchParams.set("u", identity.u);
    url.searchParams.set("t", identity.t);
    url.searchParams.set("s", identity.s);
    url.searchParams.set("username", identity.u);
    url.searchParams.set("v", API_VERSION);
    url.searchParams.set("c", CLIENT);
    url.searchParams.set("f", "json");
    let admin = false;
    try {
      const response = await fetch(url, {
        signal: AbortSignal.timeout(10_000),
        redirect: "error",
      });
      const body = (await response.json()) as {
        "subsonic-response"?: {
          status?: string;
          user?: { adminRole?: boolean };
        };
      };
      const root = body["subsonic-response"];
      admin = root?.status === "ok" && root.user?.adminRole === true;
    } catch (error) {
      log.warn(`identity check failed: ${errorMessage(error)}`);
      return false;
    }
    this.#cache.set(key, { admin, expires: Date.now() + 5 * 60_000 });
    if (this.#cache.size > 500) {
      const oldest = this.#cache.keys().next().value;
      if (oldest) this.#cache.delete(oldest);
    }
    return admin;
  }
}
