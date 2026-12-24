import { mkdir, readdir, readFile, realpath, stat } from "node:fs/promises";
import path from "node:path";
import type { Subprocess } from "bun";
import { parseRepo, repoSlug } from "../admin/github";
import type { SourceRelease } from "../catalog/identity";
import { normalizeIsrc } from "../catalog/matching";
import { ApiError, errorMessage } from "../http/errors";
import { logger } from "../log";
import { randomToken } from "../util/ids";
import { assertInside, isInside } from "../util/paths";
import { baseChildEnv, killProcessGroup } from "../util/process";
import { PLUGIN_PROTOCOL_VERSION, SERVER_VERSION } from "../version";
import { readIcon } from "./icon";
import {
  checkInputs,
  type PluginActionSpec,
  type PluginInputSpec,
  type PluginSettingSpec,
  parseActionSpecs,
  parseInputSpecs,
  parseSettingSpecs,
} from "./plugin-settings";
import { isValidRange, satisfies } from "./semver";
import {
  type DownloadContext,
  type DownloadedFile,
  FEED_ID,
  type FeedPage,
  type FeedSection,
  type ItemType,
  LOOKUP_KINDS,
  type LookupKind,
  type LookupPage,
  type MediaLocation,
  type Provider,
  type ProviderInfo,
  type ProviderStatus,
  SECTION_ROLES,
  type SearchItem,
  type SearchType,
  type SectionLayout,
  type StationFeedback,
  type StationTracks,
} from "./types";

const log = logger("plugins");

/** `plugin.json` inside `${DATA_DIR}/plugins/<dir>/`. */

/** How long a follow-up waits for the app (a two-step code arrives in minutes). */
const STEP_TTL_MS = 10 * 60_000;
const MAX_STEPS = 20;
const MAX_STEP_CONTEXT = 16 * 1024;

/**
 * How long `health` may take. A slow answer only marks the plugin degraded:
 * a busy machine can hold up a plugin that is otherwise fine.
 */
const HEALTH_TIMEOUT_MS = 30_000;

/**
 * After a call times out the server sends `ping`; any answer, the error a
 * plugin gives for a method it does not know included, shows it still
 * reads its input. Only one that stays silent this long is restarted.
 */
const LIVENESS_METHOD = "ping";
const LIVENESS_TIMEOUT_MS = 30_000;

/** What an action answers; `next` asks the app for more fields. */
export interface ActionResult {
  ok: boolean;
  message: string;
  next: { step: string; message: string; inputs: PluginInputSpec[] } | null;
}

export interface PluginManifest {
  id: string;
  name: string;
  version: string | null;
  description: string | null;
  homepage: string | null;
  /** A square PNG inside the plugin's folder, shown on its songs' covers. */
  icon: string | null;
  /** Argument array, run with the plugin directory as cwd. */
  command: string[];
  capabilities: {
    search: boolean;
    instantPreview: boolean;
    download: boolean;
    /** Kinds with a page: `lookup`. */
    lookup: LookupKind[];
    /** Feed ids, standard or `x-<id>`: `feed`. */
    feeds: string[];
    /** `stations` and `stationNext`. */
    stations: boolean;
    /** Songs by recording code: `identify`. */
    identify: boolean;
  };
  requiresServices: string[];
  recommendedWorkflowId: string | null;
  /**
   * Another provider that plays and downloads this one's items, which must
   * use that provider's external ids and source URLs. For plugins that only
   * find music.
   */
  mediaFrom: string | null;
  callTimeoutMs: number | null;
  /** Settings the app shows; values arrive in `initialize`. */
  settings: PluginSettingSpec[];
  /** Buttons the app shows; each calls the plugin's `action` method. */
  actions: PluginActionSpec[];
  /** Host environment variables the plugin asks for (e.g. `YTDLP_BIN`). */
  env: string[];
  /** `owner/name` on GitHub, where releases of this plugin are published. */
  repository: string | null;
  /** Server versions the plugin runs on, e.g. `>=0.2.0`. */
  engines: { companion: string | null };
  /** The stdio protocol the plugin speaks (default 1). */
  protocolVersion: number;
}

/** Variables a plugin can never receive, whatever its manifest says. */
const PRIVATE_ENV =
  /^(COMPANION_TOKEN|NAVIDROME_|ALLOWED_IDENTITY_ORIGINS|GITHUB_TOKEN$|DATA_DIR$|MUSIC_DIR$)/;

const PLUGIN_ID = /^[a-z0-9][a-z0-9-]{0,63}$/;

export function parseManifest(raw: unknown): PluginManifest {
  if (!raw || typeof raw !== "object")
    throw new Error("manifest is not an object");
  const value = raw as Record<string, unknown>;
  const id = value.id;
  if (typeof id !== "string" || !PLUGIN_ID.test(id)) {
    throw new Error("manifest.id must match ^[a-z0-9][a-z0-9-]*$");
  }
  const command = value.command;
  if (
    !Array.isArray(command) ||
    command.length === 0 ||
    !command.every((part) => typeof part === "string" && part.length > 0)
  ) {
    throw new Error("manifest.command must be a non-empty string array");
  }
  const env = Array.isArray(value.env)
    ? value.env.filter(
        (name): name is string =>
          typeof name === "string" &&
          /^[A-Z][A-Z0-9_]{0,63}$/.test(name) &&
          !PRIVATE_ENV.test(name),
      )
    : [];
  const text = (key: string) =>
    typeof value[key] === "string" && (value[key] as string).trim() !== ""
      ? (value[key] as string)
      : null;
  const mediaFrom = text("mediaFrom");
  if (mediaFrom !== null && (!PLUGIN_ID.test(mediaFrom) || mediaFrom === id)) {
    throw new Error("manifest.mediaFrom must be the id of another plugin");
  }
  const caps = (value.capabilities ?? {}) as Record<string, unknown>;
  const services = Array.isArray(value.requiresServices)
    ? value.requiresServices.filter((s): s is string => typeof s === "string")
    : [];
  let repository: string | null = null;
  if (value.repository !== undefined && value.repository !== null) {
    const repo =
      typeof value.repository === "string" ? parseRepo(value.repository) : null;
    if (!repo || repo.tag)
      throw new Error('manifest.repository must be "owner/name" on GitHub');
    repository = repoSlug(repo);
  }
  const engines = (value.engines ?? {}) as Record<string, unknown>;
  if (typeof engines !== "object" || Array.isArray(engines))
    throw new Error("manifest.engines must be an object");
  const companion = engines.companion;
  if (
    companion !== undefined &&
    (typeof companion !== "string" || !isValidRange(companion.trim()))
  ) {
    throw new Error(
      'manifest.engines.companion must be a version range such as ">=0.2.0"',
    );
  }
  const protocolVersion = value.protocolVersion ?? 1;
  if (
    typeof protocolVersion !== "number" ||
    !Number.isInteger(protocolVersion) ||
    protocolVersion < 1
  ) {
    throw new Error("manifest.protocolVersion must be a positive integer");
  }
  return {
    id,
    name: typeof value.name === "string" ? value.name : id,
    version: text("version"),
    description: text("description"),
    homepage: text("homepage"),
    icon: text("icon"),
    command: command as string[],
    capabilities: {
      search: caps.search === true,
      instantPreview: caps.instantPreview === true,
      download: caps.download === true,
      lookup: LOOKUP_KINDS.filter(
        (kind) => Array.isArray(caps.lookup) && caps.lookup.includes(kind),
      ),
      feeds: Array.isArray(caps.feeds)
        ? [
            ...new Set(
              caps.feeds.filter(
                (feed): feed is string =>
                  typeof feed === "string" && FEED_ID.test(feed),
              ),
            ),
          ].slice(0, 16)
        : [],
      stations: caps.stations === true,
      identify: caps.identify === true,
    },
    requiresServices: services,
    recommendedWorkflowId:
      typeof value.recommendedWorkflowId === "string"
        ? value.recommendedWorkflowId
        : null,
    mediaFrom,
    callTimeoutMs:
      typeof value.callTimeoutMs === "number" ? value.callTimeoutMs : null,
    settings: parseSettingSpecs(value.settings),
    actions: parseActionSpecs(value.actions),
    env,
    repository,
    engines: {
      companion: typeof companion === "string" ? companion.trim() : null,
    },
    protocolVersion,
  };
}

/**
 * Why this server cannot run the plugin, or null when it can: the plugin
 * needs another server version or speaks another protocol.
 */
export function incompatibility(manifest: PluginManifest): string | null {
  if (manifest.protocolVersion !== PLUGIN_PROTOCOL_VERSION) {
    return `${manifest.name} speaks plugin protocol ${manifest.protocolVersion}; this server speaks ${PLUGIN_PROTOCOL_VERSION}`;
  }
  const range = manifest.engines.companion;
  if (range && !satisfies(SERVER_VERSION, range)) {
    return `${manifest.name} needs Companion Server ${range}; this server is ${SERVER_VERSION}`;
  }
  return null;
}

interface Pending {
  method: string;
  resolve: (value: unknown) => void;
  reject: (error: Error) => void;
  timer: ReturnType<typeof setTimeout>;
  onLog?: (stream: "stdout" | "stderr", line: string) => void;
  onProgress?: (percent: number) => void;
}

export interface PluginHostOptions {
  callTimeoutMs: number;
  downloadTimeoutMs: number;
  serviceUrls: () => Record<string, { url: string }>;
  /** Where the plugin keeps its data; defaults to `<plugin dir>/data`. */
  dataDir?: string;
  /** Current settings, sent in `initialize`. */
  settings?: () => Record<string, unknown>;
  /** Where the manifest's `env` names are read; defaults to process.env. */
  env?: NodeJS.ProcessEnv;
  /** Finds the provider the manifest's `mediaFrom` names. */
  provider?: (id: string) => Provider | null;
  /** `bundled` plugins ship with the server; `installed` ones do not. */
  location?: "bundled" | "installed";
  /** Consecutive failures before the circuit opens. */
  failureThreshold?: number;
  cooldownMs?: number;
  /** How long a plugin has to answer `ping` after a call timed out. */
  livenessTimeoutMs?: number;
}

/**
 * Shared by every host, so a host that replaces another (a new version)
 * never reuses a generation answers were cached under.
 */
let generations = 0;

/**
 * Runs an external provider plugin in its own process and talks to it with
 * newline-delimited JSON-RPC over stdio. A crash, hang or malformed output
 * only affects that plugin: a call that takes too long fails and is
 * cancelled, a process that exits or stops answering altogether is
 * restarted on the next call, and repeated failures open a circuit breaker
 * for a cooldown.
 */
export class PluginProvider implements Provider {
  readonly id: string;
  readonly recommendedWorkflowId: string | null;
  readonly mediaFrom: string | null;
  #child: Subprocess<"pipe", "pipe", "pipe"> | null = null;
  #starting: Promise<void> | null = null;
  #nextId = 1;
  #pending = new Map<number, Pending>();
  #status: ProviderStatus = "degraded";
  #message: string | null = "Not started";
  /**
   * Whether the status comes from a failure the server saw, which the next
   * answer ends, and not from the plugin, which alone takes its word back.
   */
  #failed = true;
  #failures = 0;
  #openUntil = 0;
  #disposed = false;

  constructor(
    readonly manifest: PluginManifest,
    readonly dir: string,
    private readonly options: PluginHostOptions,
  ) {
    this.id = manifest.id;
    this.recommendedWorkflowId = manifest.recommendedWorkflowId;
    this.mediaFrom = manifest.mediaFrom;
  }

  /** The provider `mediaFrom` names, or null when it is off or missing. */
  #media(): Provider | null {
    const media = this.mediaFrom
      ? (this.options.provider?.(this.mediaFrom) ?? null)
      : null;
    // One step only, so two plugins naming each other cannot loop.
    return media?.mediaFrom ? null : media;
  }

  get dataDir() {
    return this.options.dataDir ?? path.join(this.dir, "data");
  }

  #generation = ++generations;

  /**
   * Grows with every restart and every new host, so answers cached before
   * new settings or a new version drop.
   */
  get generation() {
    return this.#generation;
  }

  /** Calls waiting for a reply; an update waits until this is zero. */
  get pendingCalls() {
    return this.#pending.size;
  }

  /** Downloads in flight, which a change must not cut off unasked. */
  get pendingDownloads() {
    let count = 0;
    for (const pending of this.#pending.values()) {
      if (pending.method === "download") count++;
    }
    return count;
  }

  info(): ProviderInfo {
    const media = this.#media();
    const missing =
      this.mediaFrom && !media
        ? `Playing and downloading need the ${this.mediaFrom} plugin turned on`
        : null;
    const status = Date.now() < this.#openUntil ? "unavailable" : this.#status;
    return {
      id: this.id,
      name: this.manifest.name,
      supportsSearch: this.manifest.capabilities.search,
      supportsInstantPreview: this.mediaFrom
        ? (media?.info().supportsInstantPreview ?? false)
        : this.manifest.capabilities.instantPreview,
      supportsDownload: this.manifest.capabilities.download,
      requiresServices: this.manifest.requiresServices,
      status: missing && status === "healthy" ? "degraded" : status,
      kind: this.options.location === "bundled" ? "bundled" : "plugin",
      message: [missing, this.#message].filter(Boolean).join(" · ") || null,
      lookup: this.manifest.capabilities.lookup,
      feeds: this.manifest.capabilities.feeds,
      stations: this.manifest.capabilities.stations,
      identify: this.manifest.capabilities.identify,
    };
  }

  #iconProblem: string | null = null;

  /** The manifest's icon; null without a usable one, logged once. */
  async icon(): Promise<Uint8Array | null> {
    if (!this.manifest.icon) return null;
    try {
      return await readIcon(this.dir, this.manifest.icon);
    } catch (error) {
      const problem = errorMessage(error);
      if (problem !== this.#iconProblem)
        log.warn(`${this.id}: icon ${this.manifest.icon}: ${problem}`);
      this.#iconProblem = problem;
      return null;
    }
  }

  async refreshHealth() {
    try {
      const result = (await this.call(
        "health",
        {},
        { timeoutMs: HEALTH_TIMEOUT_MS },
      )) as {
        status?: string;
        message?: string;
      } | null;
      const status = result?.status;
      this.#status =
        status === "degraded" || status === "unavailable" ? status : "healthy";
      this.#failed = false;
      this.#message =
        typeof result?.message === "string" ? result.message : null;
    } catch (error) {
      this.#message = errorMessage(error);
    }
  }

  async #start() {
    if (this.#child) return;
    if (this.#starting) return this.#starting;
    this.#starting = (async () => {
      await mkdir(this.dataDir, { recursive: true });
      const child = Bun.spawn({
        cmd: this.manifest.command,
        cwd: this.dir,
        env: baseChildEnv({
          ...this.#requestedEnv(),
          AONSOKU_PLUGIN_ID: this.id,
          AONSOKU_PLUGIN_DATA_DIR: this.dataDir,
        }),
        stdin: "pipe",
        stdout: "pipe",
        stderr: "pipe",
        detached: true,
      });
      this.#child = child;
      this.#readStdout(child);
      this.#readStderr(child);
      child.exited.then((code) => {
        if (this.#child !== child) return;
        this.#child = null;
        this.#message = `Plugin process exited with code ${code}`;
        this.#status = "degraded";
        this.#failed = true;
        if (!this.#disposed) log.warn(`${this.id}: ${this.#message}`);
        // One error for every call the exit cut off, so it counts once.
        const exited = new PluginExitError(this.#message);
        for (const [id, pending] of this.#pending) {
          clearTimeout(pending.timer);
          pending.reject(exited);
          this.#pending.delete(id);
        }
      });
      await this.#send({
        id: 0,
        method: "initialize",
        params: {
          protocolVersion: 1,
          dataDir: this.dataDir,
          settings: this.options.settings?.() ?? {},
        },
      });
    })().finally(() => {
      this.#starting = null;
    });
    return this.#starting;
  }

  #requestedEnv() {
    const env: Record<string, string> = {};
    for (const name of this.manifest.env) {
      const value = (this.options.env ?? process.env)[name];
      if (value !== undefined) env[name] = value;
    }
    return env;
  }

  /**
   * Stops the process and clears the circuit breaker; the next call starts
   * it again with fresh settings. Calls in flight fail.
   */
  restart() {
    this.#generation = ++generations;
    this.#failures = 0;
    this.#openUntil = 0;
    this.#status = "degraded";
    this.#message = "Restarting";
    this.#failed = true;
    const child = this.#child;
    // Detach first, so the exit handler treats this as expected.
    this.#child = null;
    const restarted = new PluginExitError("Plugin restarted");
    this.#countedExit = restarted;
    for (const [id, pending] of this.#pending) {
      clearTimeout(pending.timer);
      pending.reject(restarted);
      this.#pending.delete(id);
    }
    if (child) killProcessGroup(child.pid);
  }

  /**
   * Stops the process once the calls in flight have finished (each has
   * its own timeout): a replaced version is retired this way, so the
   * search or download it is serving is not cut off.
   */
  async retire() {
    while (this.#pending.size > 0 && !this.#disposed) await Bun.sleep(200);
    this.dispose();
  }

  /**
   * Starts the plugin and asks for its health. Returns why the process
   * failed (crash, timeout), or null when it answered, even with an error.
   */
  async probe(): Promise<string | null> {
    try {
      await this.call("health", {}, { timeoutMs: HEALTH_TIMEOUT_MS });
    } catch (error) {
      if (error instanceof ApiError && error.code === "UPSTREAM_ERROR")
        return null;
      return errorMessage(error);
    }
    await this.refreshHealth();
    return null;
  }

  /**
   * Runs one of the manifest's actions, e.g. "check sign-in", with the
   * values of its `inputs`. An action can answer `next` to ask for more (a
   * two-step code): the app then calls again with that `step` and the new
   * fields' values, and the plugin gets back the `context` it gave, which
   * stays on the server.
   */
  async runAction(
    actionId: string,
    request: { inputs?: unknown; step?: unknown } = {},
  ): Promise<ActionResult> {
    const action = this.manifest.actions.find((item) => item.id === actionId);
    if (!action) {
      throw new ApiError(404, "NOT_FOUND", `Unknown action ${actionId}`);
    }
    let specs = action.inputs;
    let context: unknown = null;
    const step =
      request.step !== undefined && request.step !== null
        ? this.#findStep(actionId, request.step)
        : null;
    if (step) {
      specs = step.inputs;
      context = step.context;
    }
    const inputs = checkInputs(specs, request.inputs);
    // One answer per step, once its fields check out: a retry starts over.
    if (step) this.#steps.delete(request.step as string);
    const result = (await this.call(
      "action",
      {
        action: actionId,
        inputs,
        context,
        services: this.options.serviceUrls(),
      },
      { timeoutMs: 120_000 },
    )) as { ok?: unknown; message?: unknown; next?: unknown } | null;
    const answer: ActionResult = {
      ok: result?.ok !== false,
      message: typeof result?.message === "string" ? result.message : "",
      next: null,
    };
    if (result?.next) {
      try {
        answer.next = this.#saveStep(actionId, result.next);
      } catch (error) {
        log.warn(`${this.manifest.id}: ${errorMessage(error)}`);
        answer.ok = false;
        answer.message = `${this.manifest.name} asked for more in a way the app cannot show`;
      }
    }
    // An action can change what health reports (a sign-in, an update), and
    // the apps reload the plugin right after it.
    await this.refreshHealth();
    return answer;
  }

  /** Follow-ups waiting for the app, by step token. */
  #steps = new Map<
    string,
    { action: string; inputs: PluginInputSpec[]; context: unknown; at: number }
  >();

  #saveStep(action: string, raw: unknown): NonNullable<ActionResult["next"]> {
    const next = raw as {
      message?: unknown;
      inputs?: unknown;
      context?: unknown;
    };
    const inputs = parseInputSpecs(next.inputs, "next.inputs");
    if (inputs.length === 0) throw new Error("next.inputs is empty");
    const context = next.context ?? null;
    if (JSON.stringify(context).length > MAX_STEP_CONTEXT) {
      throw new Error("next.context is too large");
    }
    const now = Date.now();
    for (const [key, step] of this.#steps) {
      if (now - step.at > STEP_TTL_MS) this.#steps.delete(key);
    }
    while (this.#steps.size >= MAX_STEPS) {
      this.#steps.delete(this.#steps.keys().next().value as string);
    }
    const step = randomToken(16);
    this.#steps.set(step, { action, inputs, context, at: now });
    return {
      step,
      message: typeof next.message === "string" ? next.message : "",
      inputs,
    };
  }

  #findStep(action: string, raw: unknown) {
    const step = typeof raw === "string" ? this.#steps.get(raw) : undefined;
    if (!step || step.action !== action || Date.now() - step.at > STEP_TTL_MS) {
      throw new ApiError(
        409,
        "CONFLICT",
        "This step has expired; run the action again",
        { reason: "STEP_EXPIRED" },
      );
    }
    return step;
  }

  async #send(message: unknown) {
    const child = this.#child;
    if (!child) throw new Error("Plugin is not running");
    child.stdin.write(`${JSON.stringify(message)}\n`);
    await child.stdin.flush();
  }

  async #readStdout(child: Subprocess<"pipe", "pipe", "pipe">) {
    const decoder = new TextDecoder();
    let buffer = "";
    try {
      for await (const chunk of child.stdout) {
        buffer += decoder.decode(chunk, { stream: true });
        if (buffer.length > 16 * 1024 * 1024) {
          log.warn(`${this.id}: oversized output, restarting plugin`);
          this.#kill();
          return;
        }
        let newline = buffer.indexOf("\n");
        while (newline >= 0) {
          const line = buffer.slice(0, newline).trim();
          buffer = buffer.slice(newline + 1);
          if (line) this.#handleLine(line);
          newline = buffer.indexOf("\n");
        }
      }
    } catch (error) {
      log.debug(`${this.id}: stdout closed (${errorMessage(error)})`);
    }
  }

  async #readStderr(child: Subprocess<"pipe", "pipe", "pipe">) {
    const decoder = new TextDecoder();
    try {
      for await (const chunk of child.stderr) {
        for (const line of decoder
          .decode(chunk, { stream: true })
          .split("\n")) {
          if (line.trim()) log.info(`${this.id}: ${line.slice(0, 1000)}`);
        }
      }
    } catch {
      // Process ended.
    }
  }

  #handleLine(line: string) {
    let message: Record<string, unknown>;
    try {
      message = JSON.parse(line);
    } catch {
      log.warn(`${this.id}: ignoring non-JSON output`);
      return;
    }
    if (typeof message.method === "string") {
      const params = (message.params ?? {}) as Record<string, unknown>;
      if (message.method === "status") {
        // A change of health between the server's checks (an install done).
        const status = params.status;
        if (
          status === "healthy" ||
          status === "degraded" ||
          status === "unavailable"
        ) {
          this.#status = status;
          this.#failed = false;
          this.#message =
            typeof params.message === "string"
              ? params.message.slice(0, 1000)
              : null;
        }
        return;
      }
      const pending = this.#pending.get(Number(params.callId));
      if (!pending) return;
      if (message.method === "log" && typeof params.line === "string") {
        pending.onLog?.(
          params.stream === "stderr" ? "stderr" : "stdout",
          params.line,
        );
      } else if (
        message.method === "progress" &&
        typeof params.progress === "number"
      ) {
        pending.onProgress?.(params.progress);
      }
      return;
    }
    const id = Number(message.id);
    const pending = this.#pending.get(id);
    if (!pending) return;
    this.#pending.delete(id);
    clearTimeout(pending.timer);
    if (message.error) {
      const error = message.error as { code?: string; message?: string };
      pending.reject(
        new PluginCallError(
          error.code ?? "PLUGIN_ERROR",
          error.message ?? "Plugin error",
        ),
      );
    } else {
      pending.resolve(message.result ?? null);
    }
  }

  #kill() {
    const child = this.#child;
    if (child) killProcessGroup(child.pid);
  }

  #checkingAlive = false;

  /**
   * After a call timed out: restarts the process only if it no longer
   * answers at all. A plugin that is merely slow keeps running, and so do
   * its other calls (a download, a preview).
   */
  #checkAlive() {
    const child = this.#child;
    if (!child || this.#checkingAlive) return;
    this.#checkingAlive = true;
    const timeoutMs = this.options.livenessTimeoutMs ?? LIVENESS_TIMEOUT_MS;
    this.#request(LIVENESS_METHOD, {}, { timeoutMs, liveness: true })
      .then(
        () => true,
        (error) => error instanceof PluginCallError,
      )
      .then((answered) => {
        if (answered || this.#child !== child) return;
        log.warn(
          `${this.id}: no answer to ${LIVENESS_METHOD} within ${timeoutMs}ms, restarting plugin`,
        );
        this.#kill();
      })
      .finally(() => {
        this.#checkingAlive = false;
      });
  }

  /** The exit already counted as a failure. */
  #countedExit: PluginExitError | null = null;

  /** Sends one request; enforces the circuit breaker and timeouts. */
  async call(
    method: string,
    params: Record<string, unknown>,
    options: {
      timeoutMs?: number;
      signal?: AbortSignal;
      onLog?: Pending["onLog"];
      onProgress?: Pending["onProgress"];
    } = {},
  ): Promise<unknown> {
    if (this.#disposed) throw new Error("Plugin host disposed");
    if (Date.now() < this.#openUntil) {
      throw new ApiError(
        503,
        "PROVIDER_UNAVAILABLE",
        `${this.manifest.name} is cooling down after repeated failures`,
      );
    }
    try {
      await this.#start();
      const result = await this.#request(method, params, options);
      this.#failures = 0;
      if (this.#failed && method !== "health") {
        this.#status = "healthy";
        this.#failed = false;
      }
      return result;
    } catch (error) {
      if (error instanceof PluginCallError) {
        // A clean error reply means the plugin itself is fine.
        throw new ApiError(502, "UPSTREAM_ERROR", error.message, {
          code: error.code,
        });
      }
      if (options.signal?.aborted) throw error;
      this.#status = "degraded";
      this.#message = errorMessage(error);
      this.#failed = true;
      // An exit fails every call in flight, but it is one failure.
      const counted =
        error instanceof PluginExitError && error === this.#countedExit;
      if (error instanceof PluginExitError) this.#countedExit = error;
      if (!counted) this.#failures += 1;
      if (this.#failures >= (this.options.failureThreshold ?? 3)) {
        // Calls are refused for a while; the process, and any download it
        // is running, is left alone (a silent one was already restarted).
        this.#openUntil = Date.now() + (this.options.cooldownMs ?? 60_000);
        this.#failures = 0;
        log.warn(`${this.id}: circuit open after repeated failures`);
      }
      throw new ApiError(
        503,
        "PROVIDER_UNAVAILABLE",
        `${this.manifest.name}: ${this.#message}`,
      );
    }
  }

  #request(
    method: string,
    params: Record<string, unknown>,
    options: {
      timeoutMs?: number;
      signal?: AbortSignal;
      onLog?: Pending["onLog"];
      onProgress?: Pending["onProgress"];
      /** The liveness check itself, which must not start another. */
      liveness?: boolean;
    },
  ): Promise<unknown> {
    const id = this.#nextId++;
    const timeoutMs =
      options.timeoutMs ??
      this.manifest.callTimeoutMs ??
      this.options.callTimeoutMs;
    return new Promise((resolve, reject) => {
      const timer = setTimeout(() => {
        this.#pending.delete(id);
        options.signal?.removeEventListener("abort", onAbort);
        reject(new Error(`${method} timed out after ${timeoutMs}ms`));
        if (options.liveness) return;
        log.warn(`${this.id}: ${method} timed out after ${timeoutMs}ms`);
        // The plugin stops that call's work; it is restarted only if it no
        // longer answers at all.
        this.#send({
          id: this.#nextId++,
          method: "cancel",
          params: { callId: id },
        }).catch(() => {});
        this.#checkAlive();
      }, timeoutMs);
      const onAbort = () => {
        if (!this.#pending.has(id)) return;
        this.#pending.delete(id);
        clearTimeout(timer);
        this.#send({
          id: this.#nextId++,
          method: "cancel",
          params: { callId: id },
        }).catch(() => {});
        reject(new Error("cancelled"));
      };
      options.signal?.addEventListener("abort", onAbort, { once: true });
      this.#pending.set(id, {
        method,
        resolve: (value) => {
          options.signal?.removeEventListener("abort", onAbort);
          resolve(value);
        },
        reject: (error) => {
          options.signal?.removeEventListener("abort", onAbort);
          reject(error);
        },
        timer,
        onLog: options.onLog,
        onProgress: options.onProgress,
      });
      this.#send({ id, method, params }).catch((error) => {
        this.#pending.delete(id);
        clearTimeout(timer);
        reject(error);
      });
    });
  }

  async search(
    query: string,
    options: { type: SearchType; limit: number; signal: AbortSignal },
  ): Promise<SearchItem[]> {
    const result = await this.call(
      "search",
      {
        query,
        type: options.type,
        limit: options.limit,
        services: this.options.serviceUrls(),
      },
      { signal: options.signal },
    );
    const items = Array.isArray((result as { items?: unknown })?.items)
      ? (result as { items: unknown[] }).items
      : Array.isArray(result)
        ? result
        : [];
    return items.flatMap((item) => {
      const parsed = toSearchItem(item, options.type);
      return parsed ? [parsed] : [];
    });
  }

  async feed(
    feed: string,
    options: { cursor: string | null; limit: number; signal: AbortSignal },
  ): Promise<FeedPage> {
    if (!this.manifest.capabilities.feeds.includes(feed)) {
      throw new ApiError(404, "NOT_FOUND", "This provider has no such feed");
    }
    const result = (await this.call(
      "feed",
      {
        feed,
        cursor: options.cursor,
        limit: options.limit,
        services: this.options.serviceUrls(),
      },
      { signal: options.signal },
    )) as Record<string, unknown> | null;
    return {
      title: typeof result?.title === "string" ? result.title : null,
      sections: toSections(result?.sections),
      nextCursor: cursorOf(result?.nextCursor),
    };
  }

  async stations(signal: AbortSignal): Promise<SearchItem[]> {
    if (!this.manifest.capabilities.stations) {
      throw new ApiError(404, "NOT_FOUND", "This provider has no stations");
    }
    const result = (await this.call(
      "stations",
      { services: this.options.serviceUrls() },
      { signal },
    )) as Record<string, unknown> | null;
    return toItems(result?.stations, "station", MAX_SECTION_ITEMS);
  }

  async stationNext(
    stationId: string,
    options: {
      session: string | null;
      history: string[];
      feedback: StationFeedback[];
      limit: number;
      signal: AbortSignal;
    },
  ): Promise<StationTracks> {
    if (!this.manifest.capabilities.stations) {
      throw new ApiError(404, "NOT_FOUND", "This provider has no stations");
    }
    const result = (await this.call(
      "stationNext",
      {
        stationId,
        session: options.session,
        history: options.history,
        feedback: options.feedback,
        limit: options.limit,
        services: this.options.serviceUrls(),
      },
      { signal: options.signal },
    )) as Record<string, unknown> | null;
    return {
      tracks: toItems(result?.tracks, "track", MAX_SECTION_ITEMS).filter(
        (item) => item.type === "track",
      ),
      session:
        typeof result?.session === "string" && result.session.length <= 8192
          ? result.session
          : null,
    };
  }

  async identify(
    isrcs: string[],
    signal: AbortSignal,
  ): Promise<Map<string, SourceRelease[]>> {
    if (!this.manifest.capabilities.identify) {
      throw new ApiError(404, "NOT_FOUND", "This provider cannot identify");
    }
    const result = (await this.call(
      "identify",
      { isrcs, services: this.options.serviceUrls() },
      { signal },
    )) as Record<string, unknown> | null;
    return toReleases(result?.songs);
  }

  async lookup(
    kind: LookupKind,
    externalId: string,
    signal: AbortSignal,
  ): Promise<LookupPage> {
    if (!this.manifest.capabilities.lookup.includes(kind)) {
      throw new ApiError(
        404,
        "NOT_FOUND",
        `This provider has no ${kind} pages`,
      );
    }
    const result = (await this.call(
      "lookup",
      { kind, externalId, services: this.options.serviceUrls() },
      { signal },
    )) as Record<string, unknown> | null;
    const item = toSearchItem(result?.item, kind);
    if (!item) throw new ApiError(404, "NOT_FOUND", "Nothing has this id");
    return { item, sections: toSections(result?.sections) };
  }

  async preview(
    externalId: string,
    signal: AbortSignal,
  ): Promise<MediaLocation> {
    if (this.mediaFrom) {
      const media = this.#media();
      if (!media) {
        throw new ApiError(
          503,
          "PROVIDER_UNAVAILABLE",
          `Playing needs the ${this.mediaFrom} plugin turned on`,
        );
      }
      return media.preview(externalId, signal);
    }
    const result = await this.call(
      "preview",
      { externalId, services: this.options.serviceUrls() },
      { signal },
    );
    const location = await this.#location(result);
    if (!location) throw new ApiError(404, "NOT_FOUND", "No preview available");
    return location;
  }

  async artwork(
    externalId: string,
    signal: AbortSignal,
  ): Promise<MediaLocation | null> {
    const result = await this.call(
      "artwork",
      { externalId, services: this.options.serviceUrls() },
      { signal },
    );
    return this.#location(result);
  }

  /** Local paths returned by a plugin must stay inside its own directory. */
  async #location(result: unknown): Promise<MediaLocation | null> {
    if (!result || typeof result !== "object") return null;
    const value = result as Record<string, unknown>;
    const mimeType =
      typeof value.mimeType === "string" ? value.mimeType : undefined;
    if (typeof value.url === "string" && /^https?:\/\//i.test(value.url)) {
      const headers: Record<string, string> = {};
      for (const [key, header] of Object.entries(
        (value.headers ?? {}) as Record<string, unknown>,
      )) {
        if (typeof header === "string") headers[key] = header;
      }
      return { url: value.url, headers, mimeType };
    }
    if (typeof value.path === "string") {
      const resolved = path.resolve(this.dir, value.path);
      return { path: await assertInside(this.dir, resolved), mimeType };
    }
    return null;
  }

  async download(context: DownloadContext): Promise<DownloadedFile[]> {
    if (!this.manifest.capabilities.download) {
      throw new ApiError(
        400,
        "INVALID_INPUT",
        `${this.manifest.name} cannot download`,
      );
    }
    const result = await this.call(
      "download",
      {
        params: context.params,
        workDir: context.workDir,
        services: context.services,
      },
      {
        timeoutMs: this.options.downloadTimeoutMs,
        signal: context.signal,
        onLog: context.log,
        onProgress: context.progress,
      },
    );
    const files = Array.isArray((result as { files?: unknown })?.files)
      ? (result as { files: unknown[] }).files
      : [];
    const out: DownloadedFile[] = [];
    const workReal = await realpath(context.workDir);
    for (const file of files) {
      if (!file || typeof file !== "object") continue;
      const entry = file as Record<string, unknown>;
      if (typeof entry.path !== "string") continue;
      const resolved = path.resolve(context.workDir, entry.path);
      const real = await realpath(resolved).catch(() => null);
      if (!real || !isInside(workReal, real)) {
        throw new Error(
          `Plugin returned a file outside its work directory: ${path.basename(entry.path)}`,
        );
      }
      out.push({
        path: real,
        metadata: (entry.metadata ?? undefined) as DownloadedFile["metadata"],
        externalId:
          typeof entry.externalId === "string" ? entry.externalId : undefined,
        sourceUrl:
          typeof entry.sourceUrl === "string" ? entry.sourceUrl : undefined,
        isrc: typeof entry.isrc === "string" ? entry.isrc : undefined,
        artworkUrl:
          typeof entry.artworkUrl === "string" ? entry.artworkUrl : undefined,
      });
    }
    if (out.length === 0) throw new Error("Plugin produced no files");
    return out;
  }

  dispose() {
    this.#disposed = true;
    // Calls in flight fail now rather than waiting forever.
    for (const pending of this.#pending.values()) {
      clearTimeout(pending.timer);
      pending.reject(new Error("Plugin stopped"));
    }
    this.#pending.clear();
    this.#kill();
    this.#child = null;
  }
}

/** A call cut off because the plugin's process exited. */
class PluginExitError extends Error {}

class PluginCallError extends Error {
  constructor(
    readonly code: string,
    message: string,
  ) {
    super(message);
  }
}

const ITEM_TYPES = new Set<ItemType>([
  "track",
  "album",
  "playlist",
  "artist",
  "station",
]);
const LAYOUTS = new Set<SectionLayout>(["shelf", "grid", "list", "chart"]);
const MAX_SECTIONS = 30;
const MAX_SECTION_ITEMS = 200;

/** A cursor the plugin made; opaque here, but short and plain. */
function cursorOf(value: unknown): string | null {
  return typeof value === "string" && value !== "" && value.length <= 512
    ? value
    : null;
}

function toItems(
  raw: unknown,
  fallbackType: ItemType,
  limit: number,
): SearchItem[] {
  if (!Array.isArray(raw)) return [];
  return raw.slice(0, limit).flatMap((item) => {
    const parsed = toSearchItem(item, fallbackType);
    return parsed ? [parsed] : [];
  });
}

function toSections(raw: unknown): FeedSection[] {
  if (!Array.isArray(raw)) return [];
  const seen = new Set<string>();
  return raw.slice(0, MAX_SECTIONS).flatMap((entry, index) => {
    if (!entry || typeof entry !== "object") return [];
    const value = entry as Record<string, unknown>;
    if (typeof value.title !== "string" || !Array.isArray(value.items))
      return [];
    let id =
      typeof value.id === "string" && value.id ? value.id : `section-${index}`;
    if (seen.has(id)) id = `${id}-${index}`;
    seen.add(id);
    const items = value.items.slice(0, MAX_SECTION_ITEMS).flatMap((item) => {
      const parsed = toSearchItem(item, "track");
      return parsed ? [parsed] : [];
    });
    return [
      {
        id,
        title: value.title,
        subtitle: typeof value.subtitle === "string" ? value.subtitle : null,
        layout: LAYOUTS.has(value.layout as SectionLayout)
          ? (value.layout as SectionLayout)
          : "shelf",
        role: SECTION_ROLES.find((role) => role === value.role) ?? null,
        items,
        more: cursorOf(value.more),
      },
    ];
  });
}

const MAX_RELEASES = 20;

/** `identify`'s songs by their codes; ones without an id are left out. */
function toReleases(raw: unknown): Map<string, SourceRelease[]> {
  const found = new Map<string, SourceRelease[]>();
  if (!Array.isArray(raw)) return found;
  for (const entry of raw) {
    if (!entry || typeof entry !== "object") continue;
    const value = entry as Record<string, unknown>;
    const text = (key: string) =>
      typeof value[key] === "string" && value[key] !== ""
        ? (value[key] as string)
        : null;
    const number = (key: string) =>
      typeof value[key] === "number" && Number.isFinite(value[key])
        ? (value[key] as number)
        : null;
    const isrc = normalizeIsrc(value.isrc);
    const externalId = text("externalId");
    if (!isrc || !externalId) continue;
    const releases = found.get(isrc) ?? [];
    if (releases.length >= MAX_RELEASES) continue;
    releases.push({
      externalId,
      durationSec: number("durationSec"),
      artistIds: Array.isArray(value.artistIds)
        ? value.artistIds
            .filter((id): id is string => typeof id === "string" && id !== "")
            .slice(0, 50)
        : [],
      albumId: text("albumId"),
      albumTitle: text("albumTitle"),
      albumTrackCount: number("albumTrackCount"),
    });
    found.set(isrc, releases);
  }
  return found;
}

function toSearchItem(raw: unknown, fallbackType: ItemType): SearchItem | null {
  if (!raw || typeof raw !== "object") return null;
  const value = raw as Record<string, unknown>;
  if (typeof value.externalId !== "string" || typeof value.title !== "string")
    return null;
  const text = (key: string) =>
    typeof value[key] === "string" ? (value[key] as string) : null;
  const count = (key: string) =>
    typeof value[key] === "number" &&
    Number.isInteger(value[key]) &&
    (value[key] as number) >= 0
      ? (value[key] as number)
      : null;
  const type = ITEM_TYPES.has(value.type as ItemType)
    ? (value.type as ItemType)
    : fallbackType;
  return {
    externalId: value.externalId,
    type,
    title: value.title,
    artist: text("artist"),
    album: text("album"),
    durationSec:
      typeof value.durationSec === "number" ? value.durationSec : null,
    artworkUrl: text("artworkUrl"),
    sourceUrl: text("sourceUrl"),
    qualityHint: text("qualityHint"),
    supportsInstantPreview: value.supportsInstantPreview !== false,
    artistId: text("artistId"),
    albumId: text("albumId"),
    releaseDate: text("releaseDate"),
    trackCount: count("trackCount"),
    trackNumber: count("trackNumber"),
    discNumber: count("discNumber"),
    canonicalId: text("canonicalId"),
    canonicalAlbumId: text("canonicalAlbumId"),
    description: text("description"),
    isrc: text("isrc"),
  };
}

export interface PluginEntry {
  /** Folder name inside the plugins directory. */
  name: string;
  /** Canonical plugin directory. */
  dir: string;
  manifest: PluginManifest;
  /** The parsed manifest as JSON, to notice changes on a rescan. */
  fingerprint: string;
  /**
   * The folder and its `plugin.json` on disk: differs when the folder is
   * replaced at the same path or `plugin.json` is written again, even with
   * the same text, so a new version with an unchanged manifest reloads.
   */
  identity: string;
}

/** See `PluginEntry.identity`; follows a link to the folder it points at. */
export async function folderIdentity(dir: string): Promise<string> {
  const [folder, manifest] = await Promise.all([
    stat(dir),
    stat(path.join(dir, "plugin.json")),
  ]);
  // ctime as well: unpacking an archive keeps the files' mtimes.
  return `${folder.dev}:${folder.ino}|${manifest.ino}:${manifest.mtimeMs}:${manifest.ctimeMs}:${manifest.size}`;
}

/** Reads `<dir>/plugin.json`. */
export async function readPluginDir(dir: string): Promise<PluginManifest> {
  let text: string;
  try {
    text = await readFile(path.join(dir, "plugin.json"), "utf8");
  } catch (error) {
    if ((error as NodeJS.ErrnoException).code === "ENOENT")
      throw new Error("the folder has no plugin.json");
    throw error;
  }
  let raw: unknown;
  try {
    raw = JSON.parse(text);
  } catch (error) {
    throw new Error(`plugin.json is not valid JSON (${errorMessage(error)})`);
  }
  return parseManifest(raw);
}

/**
 * Reads every `${pluginsDir}/<dir>/plugin.json`. A broken or incompatible
 * manifest skips that folder only; a repeated id keeps the first folder
 * (sorted by name). Hidden folders (staging) and folders starting with `_`
 * (such as `_template`) are not plugins. A link to a folder loads as that
 * folder (the entry's `dir` is the folder it points at); a broken link is
 * reported, a link to a file ignored.
 */
export async function scanPlugins(pluginsDir: string): Promise<{
  entries: PluginEntry[];
  errors: { dir: string; error: string }[];
}> {
  const entries: PluginEntry[] = [];
  const errors: { dir: string; error: string }[] = [];
  let names: string[] = [];
  const links = new Set<string>();
  try {
    names = (await readdir(pluginsDir, { withFileTypes: true }))
      .filter((entry) => {
        if (entry.name.startsWith(".") || entry.name.startsWith("_")) {
          return false;
        }
        // A link to a folder (a plugin being developed elsewhere) loads
        // like a folder; whether it points at one is checked below.
        if (entry.isSymbolicLink()) links.add(entry.name);
        return entry.isDirectory() || entry.isSymbolicLink();
      })
      .map((entry) => entry.name)
      .sort();
  } catch {
    return { entries, errors };
  }
  const seen = new Set<string>();
  for (const name of names) {
    const dir = path.join(pluginsDir, name);
    try {
      if (links.has(name)) {
        const target = await stat(dir).catch(() => null);
        if (!target) throw new Error("the link points at nothing");
        if (!target.isDirectory()) continue;
      }
      const manifest = await readPluginDir(dir);
      if (seen.has(manifest.id))
        throw new Error(`duplicate provider id ${manifest.id}`);
      const reason = incompatibility(manifest);
      if (reason) throw new Error(reason);
      seen.add(manifest.id);
      entries.push({
        name,
        dir: await realpath(dir),
        manifest,
        fingerprint: JSON.stringify(manifest),
        identity: await folderIdentity(dir),
      });
    } catch (error) {
      errors.push({ dir: name, error: errorMessage(error) });
      log.warn(`skipping plugin ${name}/: ${errorMessage(error)}`);
    }
  }
  return { entries, errors };
}

/**
 * Loads every plugin in `pluginsDir`, rejecting ids in `reservedIds`. Used
 * by tests and embedders; the server goes through `ProviderRegistry`.
 */
export async function loadPlugins(
  pluginsDir: string,
  reservedIds: Set<string>,
  options: PluginHostOptions,
): Promise<{
  plugins: PluginProvider[];
  errors: { dir: string; error: string }[];
}> {
  const { entries, errors } = await scanPlugins(pluginsDir);
  const plugins: PluginProvider[] = [];
  for (const entry of entries) {
    if (reservedIds.has(entry.manifest.id)) {
      errors.push({
        dir: entry.name,
        error: `duplicate provider id ${entry.manifest.id}`,
      });
      continue;
    }
    plugins.push(new PluginProvider(entry.manifest, entry.dir, options));
  }
  return { plugins, errors };
}
