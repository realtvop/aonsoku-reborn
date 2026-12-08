import { logger } from "../log";
import { ApiError } from "./errors";

const log = logger("auth");

interface Entry {
  failures: number[];
  blockedUntil: number;
  strikes: number;
}

/**
 * Slows down token guessing: after `limit` wrong tokens within a minute
 * from one address, that address is refused for 1 s, then 2 s, 4 s … up
 * to 5 min while the failures continue. A correct token clears it.
 * Requests without credentials are not counted.
 */
export class AuthThrottle {
  readonly #entries = new Map<string, Entry>();

  constructor(
    private readonly limit = 10,
    private readonly windowMs = 60_000,
    private readonly now: () => number = Date.now,
  ) {}

  /** Throws 429 while the address is blocked. */
  check(key: string) {
    const entry = this.#entries.get(key);
    const remaining = entry ? entry.blockedUntil - this.now() : 0;
    if (remaining > 0) {
      const seconds = Math.ceil(remaining / 1000);
      throw new ApiError(
        429,
        "RATE_LIMITED",
        `Too many wrong tokens; try again in ${seconds} s`,
        { retryAfter: seconds },
        { "Retry-After": String(seconds) },
      );
    }
  }

  fail(key: string) {
    const now = this.now();
    const entry = this.#entries.get(key) ?? {
      failures: [],
      blockedUntil: 0,
      strikes: 0,
    };
    entry.failures = entry.failures.filter((at) => now - at < this.windowMs);
    entry.failures.push(now);
    if (entry.failures.length > this.limit) {
      entry.strikes += 1;
      const delay = Math.min(1000 * 2 ** (entry.strikes - 1), 5 * 60_000);
      entry.blockedUntil = now + delay;
      if (entry.strikes === 1 || entry.strikes % 5 === 0) {
        log.warn(
          `refusing ${key} for ${Math.round(delay / 1000)} s after repeated wrong tokens`,
        );
      }
    }
    this.#entries.set(key, entry);
    if (this.#entries.size > 10_000) this.#prune(now);
  }

  succeed(key: string) {
    this.#entries.delete(key);
  }

  #prune(now: number) {
    for (const [key, entry] of this.#entries) {
      const last = entry.failures.at(-1) ?? 0;
      if (entry.blockedUntil < now && now - last > this.windowMs) {
        this.#entries.delete(key);
      }
    }
  }
}

type Server = { requestIP?: (request: Request) => { address: string } | null };

/**
 * The caller's address: the socket's, or behind a trusted reverse proxy
 * the first `X-Forwarded-For` entry.
 */
export function clientAddress(
  request: Request,
  env: unknown,
  trustProxy: boolean,
): string {
  if (trustProxy) {
    const forwarded = request.headers.get("x-forwarded-for")?.split(",")[0];
    if (forwarded?.trim()) return forwarded.trim();
  }
  try {
    return (
      (env as Server | undefined)?.requestIP?.(request)?.address ?? "local"
    );
  } catch {
    return "local";
  }
}
