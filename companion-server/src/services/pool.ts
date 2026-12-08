import type { Subprocess } from "bun";
import type { ServiceConfig } from "../config";
import { ApiError, errorMessage } from "../http/errors";
import { logger } from "../log";
import { nowIso } from "../util/ids";
import { baseChildEnv, killProcessGroup } from "../util/process";

const log = logger("services");

export type ServiceStatus =
  | "stopped"
  | "warming"
  | "ready"
  | "degraded"
  | "failed";

export interface ServiceView {
  id: string;
  name: string;
  type: "external" | "process";
  status: ServiceStatus;
  activeJobs: number;
  maxConcurrentJobs: number;
  lastHealthCheckAt: string | null;
  message: string | null;
}

const MAX_RESTARTS = 5;

class ManagedService {
  status: ServiceStatus = "stopped";
  activeJobs = 0;
  lastHealthCheckAt: string | null = null;
  message: string | null = null;
  #warmup: Promise<void> | null = null;
  #waiters: (() => void)[] = [];
  #process: Subprocess | null = null;
  #restarts = 0;
  #stopping = false;
  #healthTimer: ReturnType<typeof setInterval> | null = null;
  #idleTimer: ReturnType<typeof setTimeout> | null = null;
  #disposed = false;

  constructor(readonly config: ServiceConfig) {}

  view(): ServiceView {
    return {
      id: this.config.id,
      name: this.config.name,
      type: this.config.type,
      status: this.status,
      activeJobs: this.activeJobs,
      maxConcurrentJobs: this.config.maxConcurrentJobs,
      lastHealthCheckAt: this.lastHealthCheckAt,
      message: this.message,
    };
  }

  /** Single-flight: concurrent callers share one warm-up. */
  warmup(): Promise<void> {
    if (this.status === "ready") return Promise.resolve();
    if (this.#warmup) return this.#warmup;
    this.#warmup = this.#doWarmup().finally(() => {
      this.#warmup = null;
    });
    return this.#warmup;
  }

  async #doWarmup() {
    this.status = "warming";
    this.message = null;
    if (this.config.type === "process" && !this.#process) this.#spawn();
    const deadline = Date.now() + this.config.warmupTimeoutSeconds * 1000;
    let delay = 500;
    while (Date.now() < deadline && !this.#disposed) {
      if (await this.#probe()) {
        this.status = "ready";
        this.message = null;
        this.#restarts = 0;
        this.#startHealthLoop();
        log.info(`${this.config.id} is ready`);
        return;
      }
      if ((this.status as ServiceStatus) === "failed") break;
      await Bun.sleep(delay);
      delay = Math.min(delay * 2, 5000);
    }
    if ((this.status as ServiceStatus) !== "failed") {
      this.status = "failed";
      this.message = this.message ?? "Warm-up timed out";
    }
    throw new ApiError(
      503,
      "SERVICE_UNAVAILABLE",
      `${this.config.name}: ${this.message}`,
    );
  }

  async #probe(): Promise<boolean> {
    this.lastHealthCheckAt = nowIso();
    try {
      const response = await fetch(this.config.healthUrl, {
        signal: AbortSignal.timeout(5000),
      });
      if (response.ok) return true;
      this.message = `Health check returned HTTP ${response.status}`;
    } catch (error) {
      this.message = `Health check failed: ${errorMessage(error)}`;
    }
    return false;
  }

  #startHealthLoop() {
    if (this.#healthTimer) return;
    this.#healthTimer = setInterval(async () => {
      if (this.status !== "ready" && this.status !== "degraded") return;
      const ok = await this.#probe();
      if (ok && this.status === "degraded") {
        this.status = "ready";
        this.message = null;
      } else if (!ok && this.status === "ready") {
        this.status = "degraded";
      }
    }, this.config.healthIntervalSeconds * 1000);
  }

  #spawn() {
    const config = this.config;
    this.#stopping = false;
    log.info(`starting ${config.id}: ${config.command[0]}`);
    const child = Bun.spawn({
      cmd: config.command,
      cwd: config.cwd ?? undefined,
      env: baseChildEnv(config.env),
      stdout: "inherit",
      stderr: "inherit",
      detached: true,
    });
    this.#process = child;
    child.exited.then((code) => {
      if (this.#process !== child) return;
      this.#process = null;
      if (this.#stopping || this.#disposed) {
        this.status = "stopped";
        return;
      }
      this.#restarts += 1;
      this.message = `Process exited with code ${code}`;
      if (this.#restarts > MAX_RESTARTS) {
        this.status = "failed";
        log.error(`${config.id} keeps exiting; giving up`);
        return;
      }
      const backoff = Math.min(1000 * 2 ** (this.#restarts - 1), 60_000);
      this.status = "degraded";
      log.warn(`${config.id} exited (${code}); restarting in ${backoff}ms`);
      setTimeout(() => {
        if (this.#disposed || this.#stopping) return;
        this.#spawn();
        this.warmup().catch(() => {});
      }, backoff);
    });
  }

  async acquire(signal?: AbortSignal): Promise<() => void> {
    if (this.status === "failed") {
      // A failed service may be retried by a new job.
      this.status = "stopped";
      this.#restarts = 0;
    }
    await this.warmup();
    while (this.activeJobs >= this.config.maxConcurrentJobs) {
      await new Promise<void>((resolve, reject) => {
        const onAbort = () => reject(new Error("cancelled"));
        signal?.addEventListener("abort", onAbort, { once: true });
        this.#waiters.push(() => {
          signal?.removeEventListener("abort", onAbort);
          resolve();
        });
      });
      if (signal?.aborted) throw new Error("cancelled");
    }
    this.activeJobs += 1;
    if (this.#idleTimer) clearTimeout(this.#idleTimer);
    let released = false;
    return () => {
      if (released) return;
      released = true;
      this.activeJobs -= 1;
      this.#waiters.shift()?.();
      this.#scheduleIdleStop();
    };
  }

  #scheduleIdleStop() {
    const ttl = this.config.idleTtlSeconds;
    if (this.config.type !== "process" || !ttl || this.activeJobs > 0) return;
    this.#idleTimer = setTimeout(() => {
      if (this.activeJobs === 0) this.stop();
    }, ttl * 1000);
  }

  stop() {
    this.#stopping = true;
    if (this.#healthTimer) clearInterval(this.#healthTimer);
    this.#healthTimer = null;
    if (this.#process) killProcessGroup(this.#process.pid);
    this.#process = null;
    this.status = "stopped";
  }

  dispose() {
    this.#disposed = true;
    if (this.#idleTimer) clearTimeout(this.#idleTimer);
    this.stop();
  }
}

/** Shared warm services (external containers or supervised processes). */
export class ServicePool {
  readonly #services = new Map<string, ManagedService>();

  constructor(configs: ServiceConfig[]) {
    for (const config of configs) {
      this.#services.set(config.id, new ManagedService(config));
    }
  }

  startEager() {
    for (const service of this.#services.values()) {
      if (service.config.startup === "eager") {
        service
          .warmup()
          .catch((error) =>
            log.warn(`${service.config.id}: ${errorMessage(error)}`),
          );
      }
    }
  }

  has(id: string) {
    return this.#services.has(id);
  }

  list(): ServiceView[] {
    return [...this.#services.values()].map((service) => service.view());
  }

  get(id: string): ServiceView {
    return this.#require(id).view();
  }

  status(id: string): ServiceStatus | null {
    return this.#services.get(id)?.status ?? null;
  }

  url(id: string): string | null {
    return this.#services.get(id)?.config.url ?? null;
  }

  urls(): Record<string, { url: string }> {
    const out: Record<string, { url: string }> = {};
    for (const [id, service] of this.#services) {
      out[id] = { url: service.config.url };
    }
    return out;
  }

  /** Starts warm-up in the background (idempotent). */
  triggerWarmup(id: string) {
    const service = this.#require(id);
    service.warmup().catch(() => {});
    return service.view();
  }

  /** Warms every service and takes one concurrency slot on each. */
  async acquireAll(ids: string[], signal?: AbortSignal) {
    const releases: (() => void)[] = [];
    try {
      for (const id of ids) {
        releases.push(await this.#require(id).acquire(signal));
      }
    } catch (error) {
      for (const release of releases) release();
      throw error;
    }
    return () => {
      for (const release of releases) release();
    };
  }

  dispose() {
    for (const service of this.#services.values()) service.dispose();
  }

  #require(id: string): ManagedService {
    const service = this.#services.get(id);
    if (!service) {
      throw new ApiError(404, "NOT_FOUND", `Unknown service ${id}`);
    }
    return service;
  }
}
