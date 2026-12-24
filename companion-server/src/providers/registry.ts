import {
  existsSync,
  type FSWatcher,
  readFileSync,
  statSync,
  watch,
} from "node:fs";
import { rename, writeFile } from "node:fs/promises";
import path from "node:path";
import type { Config } from "../config";
import { ApiError, errorMessage } from "../http/errors";
import { logger } from "../log";
import type { ServicePool } from "../services/pool";
import { randomToken } from "../util/ids";
import { isInside } from "../util/paths";
import {
  type PluginEntry,
  type PluginManifest,
  PluginProvider,
  scanPlugins,
} from "./plugin";
import { PluginSettingsStore } from "./plugin-settings";
import { type Provenance, ProvenanceStore } from "./sources";
import type { Provider, ProviderInfo } from "./types";

const log = logger("providers");

/** Where a plugin came from, as the app shows it. */
export type PluginSource = "bundled" | "github" | "upload" | "manual";

export interface PluginRecord {
  manifest: PluginManifest;
  dir: string;
  /** The folder as `pluginErrors` names it (`bundled/<name>` or `<name>`). */
  folder: string;
  /** `bundled` ships with the server; `installed` lives in `${DATA_DIR}`. */
  location: "bundled" | "installed";
  source: PluginSource;
  provenance: Provenance | null;
  /** `owner/name` on GitHub, from the install or the manifest. */
  repository: string | null;
  pinned: boolean;
  /** An installed plugin that replaces a bundled one with the same id. */
  overridesBundled: boolean;
  /**
   * An installed plugin whose folder is a link to one outside
   * `${DATA_DIR}/plugins`: it runs from there, and the server never moves
   * or deletes it (no update, rollback or remove).
   */
  linked: boolean;
  enabled: boolean;
  provider: PluginProvider | null;
  fingerprint: string;
  /** The folder on disk (`PluginEntry.identity`). */
  identity: string;
}

export interface PluginError {
  /** Folder name; bundled folders are prefixed with `bundled/`. */
  dir: string;
  error: string;
}

/** A run downloading through a plugin. */
export interface BusyRun {
  id: string;
  workflowName: string;
}

/** What stopping a plugin now would interrupt. */
export interface PluginBusy {
  calls: number;
  runs: BusyRun[];
}

/**
 * A version started next to the running one but not current yet (an
 * install, update or rollback): `failure` says why it did not answer, and
 * `record` is null when its folder could not be loaded at all.
 */
export interface PluginCandidate {
  record: PluginRecord | null;
  failure: string | null;
}

interface Wanted {
  entry: PluginEntry;
  location: "bundled" | "installed";
  overrides: boolean;
  folder: string;
}

const WATCH_DEBOUNCE_MS = 2000;
/** How soon a reload that waits for downloads looks again. */
const WAIT_RETRY_MS = 5000;

/**
 * Every provider is a plugin: the bundled ones in `companion-server/plugins`
 * (yt-dlp, also the reference plugin) and the installed ones in
 * `${DATA_DIR}/plugins`, where an installed plugin replaces a bundled one
 * with the same id. Disabled plugins are listed but never started.
 *
 * `sync()` compares the folders with what runs and only touches plugins
 * whose folder changed. A changed plugin starts next to the running version
 * and only takes over once it answers; until then, and when it does not,
 * the running version keeps serving. Every change (installs, settings,
 * turning a plugin off, rescans) runs under one lock, `exclusive`.
 */
export class ProviderRegistry {
  readonly #builtin = new Map<string, Provider>();
  readonly #plugins = new Map<string, PluginRecord>();
  readonly settings: PluginSettingsStore;
  readonly sources: ProvenanceStore;
  pluginErrors: PluginError[] = [];
  /** Runs downloading through a plugin; the run engine answers this. */
  downloadsFor: (id: string) => BusyRun[] = () => [];
  #timer: ReturnType<typeof setInterval> | null = null;
  #queue: Promise<unknown> = Promise.resolve();
  #watchers = new Map<string, { watcher: FSWatcher; ino: number | null }>();
  #scannedDirs = new Set<string>();
  #watchTimer: ReturnType<typeof setTimeout> | null = null;
  #watching = false;
  #disposed = false;
  /**
   * Versions that did not start on a reload, by plugin id: not tried again
   * until their folder changes or a rescan asks, and listed in
   * `pluginErrors` while the previous version keeps running.
   */
  readonly #failedReloads = new Map<
    string,
    { identity: string; folder: string; error: string }
  >();
  /** Plugins whose reload waits for their downloads, logged once. */
  #waiting = new Set<string>();
  /** Replaced versions finishing their calls in flight. */
  readonly #retiring = new Set<PluginProvider>();
  readonly #busyWaitMs: number;
  /** Called after every sync that changed something. */
  onChange: (() => void) | null = null;

  constructor(
    private readonly config: Config,
    private readonly services: ServicePool,
    options: { busyWaitMs?: number } = {},
  ) {
    this.settings = new PluginSettingsStore(config.pluginSettingsDir);
    this.sources = new ProvenanceStore(
      path.join(config.dataDir, "plugin-sources.json"),
    );
    this.#busyWaitMs = options.busyWaitMs ?? 15_000;
  }

  get #stateFile() {
    return path.join(this.config.dataDir, "plugin-state.json");
  }

  #disabled(): Set<string> {
    if (!existsSync(this.#stateFile)) return new Set();
    try {
      const state = JSON.parse(readFileSync(this.#stateFile, "utf8"));
      return new Set(
        Array.isArray(state?.disabled)
          ? state.disabled.filter((id: unknown) => typeof id === "string")
          : [],
      );
    } catch {
      return new Set();
    }
  }

  /**
   * The one lock for plugin changes: installs, updates, rollbacks,
   * removals, rescans and the folder watcher, settings, turning plugins on
   * or off, pins and restarts all run one at a time, so none of them sees a
   * half-swapped folder or overwrites another's state file. Never call it
   * from a task that holds it.
   */
  exclusive<T>(task: () => Promise<T>): Promise<T> {
    const next = this.#queue.then(task, task);
    this.#queue = next.catch(() => {});
    return next;
  }

  /** Waits (up to `timeoutMs`) for the change in progress to finish. */
  async settle(timeoutMs: number) {
    let timer: ReturnType<typeof setTimeout> | undefined;
    await Promise.race([
      this.#queue,
      new Promise((resolve) => {
        timer = setTimeout(resolve, timeoutMs);
      }),
    ]);
    clearTimeout(timer);
  }

  load() {
    return this.exclusive(() => this.sync());
  }

  // --- Busy plugins ------------------------------------------------------

  busy(id: string): PluginBusy {
    return {
      calls: this.#plugins.get(id)?.provider?.pendingCalls ?? 0,
      runs: this.downloadsFor(id),
    };
  }

  busyError(id: string) {
    const { runs } = this.busy(id);
    const name = this.#plugins.get(id)?.manifest.name ?? id;
    return new ApiError(
      409,
      "PLUGIN_BUSY",
      runs.length > 0
        ? `${name} is downloading for ${runs.length} run${runs.length === 1 ? "" : "s"}; going ahead would stop ${runs.length === 1 ? "it" : "them"}`
        : `${name} is busy; try again in a moment`,
      { runs },
    );
  }

  /** Refuses at once while runs download through the plugin, unless forced. */
  checkDownloads(id: string, force: boolean) {
    if (!force && this.downloadsFor(id).length > 0) throw this.busyError(id);
  }

  /**
   * Before a change that stops the plugin's process (settings, a restart,
   * turning it off, a removal, a new version): refuses while runs download
   * through it, unless forced, and gives calls in flight (a search, a
   * preview, an action) a moment to finish. Callers hold the lock.
   */
  async quiesce(id: string, force: boolean) {
    if (force || !this.#plugins.get(id)?.provider) return;
    const deadline = Date.now() + this.#busyWaitMs;
    for (;;) {
      const { calls, runs } = this.busy(id);
      if (runs.length > 0) throw this.busyError(id);
      if (calls === 0) return;
      if (Date.now() >= deadline) throw this.busyError(id);
      await Bun.sleep(100);
    }
  }

  /** Whether stopping this version now would cut off a download. */
  #downloading(record: PluginRecord) {
    const provider = record.provider;
    if (!provider) return false;
    return (
      provider.pendingDownloads > 0 ||
      this.downloadsFor(record.manifest.id).length > 0
    );
  }

  // --- Folders -----------------------------------------------------------

  async #scan() {
    const bundled = await scanPlugins(this.config.bundledPluginsDir);
    const installed = await scanPlugins(this.config.pluginsDir);
    const errors: PluginError[] = [
      ...bundled.errors.map((e) => ({ ...e, dir: `bundled/${e.dir}` })),
      ...installed.errors,
    ];
    const wanted = new Map<string, Wanted>();
    for (const entry of bundled.entries) {
      wanted.set(entry.manifest.id, {
        entry,
        location: "bundled",
        overrides: false,
        folder: `bundled/${entry.name}`,
      });
    }
    for (const entry of installed.entries) {
      if (this.#builtin.has(entry.manifest.id)) {
        errors.push({
          dir: entry.name,
          error: `duplicate provider id ${entry.manifest.id}`,
        });
        continue;
      }
      wanted.set(entry.manifest.id, {
        entry,
        location: "installed",
        overrides: wanted.has(entry.manifest.id),
        folder: entry.name,
      });
    }
    this.#scannedDirs = new Set(
      installed.entries.map((entry) => entry.dir).filter(existsSync),
    );
    return { wanted, errors };
  }

  /** A record for a folder, not started. */
  #record(
    { entry, location, overrides, folder }: Wanted,
    disabled = this.#disabled(),
    provenance = this.sources.all(),
  ): PluginRecord {
    const id = entry.manifest.id;
    const source = provenance[id] ?? null;
    return {
      manifest: entry.manifest,
      dir: entry.dir,
      folder,
      location,
      source:
        location === "bundled"
          ? ("bundled" as const)
          : (source?.source ?? "manual"),
      provenance: location === "bundled" ? null : source,
      repository:
        (location === "installed" ? source?.repo : null) ??
        entry.manifest.repository,
      pinned: source?.pinned === true,
      overridesBundled: overrides,
      linked:
        location === "installed" &&
        !isInside(this.config.pluginsDir, entry.dir),
      enabled: !disabled.has(id),
      provider: null,
      fingerprint: entry.fingerprint,
      identity: entry.identity,
    };
  }

  /**
   * Makes `record` current. The version it replaces finishes its calls in
   * flight first, unless `force` stops it at once.
   */
  #install(record: PluginRecord, options: { force: boolean }) {
    const id = record.manifest.id;
    const previous = this.#plugins.get(id);
    if (record.enabled && !record.provider)
      record.provider = this.#host(record);
    this.#plugins.set(id, record);
    this.#failedReloads.delete(id);
    const old = previous?.provider;
    if (old && old !== record.provider) {
      if (options.force) old.dispose();
      else this.#retire(old);
    }
    log.info(
      `${record.enabled ? "loaded" : "disabled"} ${record.source} plugin ${id}${record.manifest.version ? ` ${record.manifest.version}` : ""}`,
    );
  }

  /**
   * Reads the plugin folders and brings the running plugins in line (the
   * watcher, a rescan, startup). New folders start and removed ones stop. A
   * changed folder (a new manifest, or the folder or its `plugin.json`
   * replaced) starts next to the running version and only takes over once
   * it answers; a replacement that does not start, or whose manifest no
   * longer loads, leaves the previous version running and is listed in
   * `pluginErrors` as a failed reload. A plugin downloading for runs keeps
   * its version until they finish. `retryFailed` tries failed reloads
   * again. Callers hold the lock. Returns the ids that changed.
   */
  async sync(options: { retryFailed?: boolean } = {}): Promise<string[]> {
    // A rescan queued before the server stopped starts nothing.
    if (this.#disposed) return [];
    const { wanted, errors } = await this.#scan();
    const disabled = this.#disabled();
    const provenance = this.sources.all();
    const changed: string[] = [];
    const waiting = new Set<string>();

    for (const [id, record] of this.#plugins) {
      if (wanted.has(id)) continue;
      // The folder is still there but no longer loads: keep what runs.
      const broken = errors.find((error) => error.dir === record.folder);
      if (broken && record.provider && existsSync(record.dir)) {
        broken.error = this.#reloadFailure(record, broken.error);
        continue;
      }
      if (this.#downloading(record)) {
        waiting.add(id);
        continue;
      }
      this.#plugins.delete(id);
      this.#failedReloads.delete(id);
      if (record.provider) this.#retire(record.provider);
      changed.push(id);
      log.info(`unloaded plugin ${id}`);
    }

    const starting: Promise<void>[] = [];
    for (const [id, item] of wanted) {
      const record = this.#record(item, disabled, provenance);
      const current = this.#plugins.get(id);
      if (
        current &&
        current.dir === record.dir &&
        current.fingerprint === record.fingerprint &&
        current.identity === record.identity &&
        current.enabled === record.enabled
      ) {
        current.folder = record.folder;
        current.source = record.source;
        current.provenance = record.provenance;
        current.repository = record.repository;
        current.pinned = record.pinned;
        current.overridesBundled = record.overridesBundled;
        current.linked = record.linked;
        continue;
      }
      if (current && this.#downloading(current)) {
        waiting.add(id);
        continue;
      }
      if (!current?.provider || !record.enabled) {
        // Nothing runs that could keep serving, or the plugin is now off.
        this.#install(record, { force: false });
        changed.push(id);
        continue;
      }
      const failed = this.#failedReloads.get(id);
      if (failed?.identity === record.identity && !options.retryFailed) {
        errors.push({ dir: record.folder, error: failed.error });
        continue;
      }
      starting.push(
        (async () => {
          const candidate = await this.#candidate(record);
          if (this.#disposed) {
            candidate.record?.provider?.dispose();
            return;
          }
          if (candidate.failure) {
            candidate.record?.provider?.dispose();
            const error = this.#reloadFailure(current, candidate.failure);
            this.#failedReloads.set(id, {
              identity: record.identity,
              folder: record.folder,
              error,
            });
            errors.push({ dir: record.folder, error });
            log.warn(`${id}: ${error}`);
            return;
          }
          this.#install(record, { force: false });
          changed.push(id);
        })(),
      );
    }
    await Promise.all(starting);
    this.pluginErrors = errors;
    if (this.#watching) this.#watchPluginDirs();
    for (const id of waiting) {
      if (!this.#waiting.has(id)) {
        log.info(`${id} is downloading for runs; its reload waits for them`);
      }
    }
    this.#waiting = waiting;
    if (waiting.size > 0) this.#scheduleRescan(WAIT_RETRY_MS);
    if (changed.length > 0) this.onChange?.();
    return changed;
  }

  #retire(provider: PluginProvider) {
    this.#retiring.add(provider);
    provider.retire().finally(() => this.#retiring.delete(provider));
  }

  #reloadFailure(running: PluginRecord, reason: string) {
    const version = running.manifest.version
      ? `${running.manifest.name} ${running.manifest.version}`
      : running.manifest.name;
    return `Reload failed: ${reason}. ${version} is still running`;
  }

  /** Starts a record's plugin and asks for its health. */
  async #candidate(record: PluginRecord): Promise<PluginCandidate> {
    if (!record.enabled) return { record, failure: null };
    record.provider = this.#host(record);
    return { record, failure: await record.provider.probe() };
  }

  /**
   * Loads the plugin `id` from its folder and starts it next to the
   * version that runs, without making it current (installs, updates and
   * rollbacks; callers hold the lock). Follow with `activate` or `discard`.
   */
  async prepare(id: string): Promise<PluginCandidate> {
    const { wanted, errors } = await this.#scan();
    const item = wanted.get(id);
    if (!item) {
      return {
        record: null,
        failure:
          errors.find((error) => error.dir === id)?.error ??
          "it was not loaded",
      };
    }
    return this.#candidate(this.#record(item));
  }

  /**
   * Makes a prepared version current. The version it replaces finishes its
   * calls in flight first, unless `force` stops it (and its downloads) now.
   */
  async activate(candidate: PluginCandidate, options: { force: boolean }) {
    if (candidate.record) this.#install(candidate.record, options);
    await this.sync();
  }

  discard(candidate: PluginCandidate) {
    candidate.record?.provider?.dispose();
    if (candidate.record) candidate.record.provider = null;
  }

  /** Stops a plugin and forgets it until the next sync (a removal). */
  unload(id: string) {
    const record = this.#plugins.get(id);
    if (!record) return;
    record.provider?.dispose();
    this.#plugins.delete(id);
    this.#failedReloads.delete(id);
  }

  #host(record: PluginRecord) {
    if (this.#disposed) {
      throw new ApiError(
        503,
        "SHUTTING_DOWN",
        "The server is shutting down; try again in a moment",
      );
    }
    const { id } = record.manifest;
    return new PluginProvider(record.manifest, record.dir, {
      callTimeoutMs: this.config.providers.pluginCallTimeoutMs,
      downloadTimeoutMs: this.config.providers.pluginDownloadTimeoutMs,
      serviceUrls: () => this.services.urls(),
      dataDir: path.join(this.config.pluginDataDir, id),
      settings: () => this.#settingsFor(record),
      provider: (other) => (this.has(other) ? this.get(other) : null),
      location: record.location,
      env: this.config.env,
    });
  }

  /**
   * Reads the plugin folders again and checks the health of what changed.
   * Callers hold the lock.
   */
  async reloadPlugins(options: { retryFailed?: boolean } = {}) {
    const changed = await this.sync(options);
    await Promise.all(
      changed.map((id) =>
        this.#plugins
          .get(id)
          ?.provider?.refreshHealth()
          .catch(() => {}),
      ),
    );
    return changed;
  }

  /**
   * `POST /v1/admin/plugins/rescan` (which tries failed reloads again) and
   * the folder watcher.
   */
  rescan(options: { retryFailed?: boolean } = {}) {
    return this.exclusive(() => this.reloadPlugins(options));
  }

  /**
   * Watches `${DATA_DIR}/plugins` and each plugin's folder, so a folder
   * dropped in by hand appears within seconds, and a folder replaced at the
   * same path or an edited manifest reloads. Staging folders (`.install-*`,
   * `.removed-*`) are ignored. Where the filesystem cannot be watched,
   * rescan from the app instead.
   */
  watch() {
    if (this.#watching || this.#disposed) return;
    this.#watching = true;
    this.#addWatcher(this.config.pluginsDir, (name) => !name?.startsWith("."));
    this.#watchPluginDirs();
  }

  #addWatcher(dir: string, relevant: (name: string | null) => boolean) {
    if (this.#watchers.has(dir)) return;
    try {
      const watcher = watch(dir, (_event, name) => {
        const file = typeof name === "string" ? name : null;
        if (relevant(file)) this.#scheduleRescan();
      });
      watcher.on("error", () => {
        watcher.close();
        if (this.#watchers.get(dir)?.watcher === watcher) {
          this.#watchers.delete(dir);
        }
      });
      this.#watchers.set(dir, { watcher, ino: folderInode(dir) });
    } catch (error) {
      log.warn(`cannot watch ${dir}: ${errorMessage(error)}`);
    }
  }

  /**
   * One watcher per installed folder, made again when the folder at a path
   * was replaced (a watcher follows the folder it opened, not the path).
   */
  #watchPluginDirs() {
    const dirs = new Set(this.#scannedDirs);
    for (const record of this.#plugins.values()) {
      if (record.location === "installed") dirs.add(record.dir);
    }
    for (const [dir, { watcher, ino }] of this.#watchers) {
      if (dir === this.config.pluginsDir) continue;
      if (!dirs.has(dir) || folderInode(dir) !== ino) {
        watcher.close();
        this.#watchers.delete(dir);
      }
    }
    for (const dir of dirs) {
      if (!existsSync(dir)) continue;
      this.#addWatcher(dir, (name) => name === null || name === "plugin.json");
    }
  }

  #scheduleRescan(delayMs = WATCH_DEBOUNCE_MS) {
    if (this.#disposed) return;
    if (this.#watchTimer) clearTimeout(this.#watchTimer);
    this.#watchTimer = setTimeout(() => {
      this.#watchTimer = null;
      this.rescan().catch((error) =>
        log.warn(`plugin rescan failed: ${errorMessage(error)}`),
      );
    }, delayMs);
  }

  plugins(): PluginRecord[] {
    return [...this.#plugins.values()].sort((a, b) =>
      a.manifest.id.localeCompare(b.manifest.id),
    );
  }

  plugin(id: string): PluginRecord {
    const record = this.#plugins.get(id);
    if (!record) throw new ApiError(404, "NOT_FOUND", `Unknown plugin ${id}`);
    return record;
  }

  find(id: string): PluginRecord | null {
    return this.#plugins.get(id) ?? null;
  }

  // --- Changes from the app ----------------------------------------------

  /**
   * `PATCH /v1/admin/plugins/:id`. Turning a plugin off stops it, so it
   * waits for calls in flight and refuses while runs download through it,
   * unless forced.
   */
  patch(
    id: string,
    changes: { enabled?: boolean; pinned?: boolean },
    options: { force?: boolean } = {},
  ): Promise<PluginRecord> {
    return this.exclusive(async () => {
      const record = this.plugin(id);
      if (
        changes.pinned !== undefined &&
        record.location === "bundled" &&
        !record.repository
      ) {
        throw new ApiError(
          400,
          "INVALID_INPUT",
          "Bundled plugins update with the server",
        );
      }
      if (changes.enabled === false && record.provider) {
        await this.quiesce(id, options.force === true);
      }
      if (changes.pinned !== undefined) {
        await this.sources.patch(id, { pinned: changes.pinned });
        record.pinned = changes.pinned;
      }
      if (changes.enabled !== undefined) {
        await this.#setEnabled(record, changes.enabled);
      }
      return record;
    });
  }

  async #setEnabled(record: PluginRecord, enabled: boolean) {
    const id = record.manifest.id;
    const disabled = this.#disabled();
    if (enabled) disabled.delete(id);
    else disabled.add(id);
    const temporary = `${this.#stateFile}.${randomToken(6)}.tmp`;
    await writeFile(
      temporary,
      `${JSON.stringify({ disabled: [...disabled].sort() }, null, 2)}\n`,
    );
    await rename(temporary, this.#stateFile);
    if (enabled && !record.provider) {
      record.provider = this.#host(record);
      await record.provider.refreshHealth().catch(() => {});
    } else if (!enabled && record.provider) {
      record.provider.dispose();
      record.provider = null;
    }
    record.enabled = enabled;
  }

  /** A plugin's settings, empty ones filled from plugins that share theirs. */
  #settingsFor({ manifest }: PluginRecord): Record<string, unknown> {
    const values = this.settings.resolved(manifest.id, manifest.settings);
    for (const { key, type } of manifest.settings) {
      if (values[key] !== null) continue;
      for (const { manifest: owner } of this.#plugins.values()) {
        const shares = owner.settings.some(
          (spec) =>
            spec.key === key &&
            spec.type === type &&
            spec.sharedWith.includes(manifest.id),
        );
        if (!shares || owner.id === manifest.id) continue;
        values[key] = this.settings.resolved(owner.id, owner.settings)[key];
        if (values[key] !== null) break;
      }
    }
    return values;
  }

  /**
   * `PUT /v1/admin/plugins/:id/settings`: settings arrive in `initialize`,
   * so the plugin restarts to read them (see `quiesce`).
   */
  saveSettings(
    id: string,
    values: Record<string, unknown>,
    options: { force?: boolean } = {},
  ): Promise<PluginRecord> {
    return this.exclusive(async () => {
      const record = this.plugin(id);
      await this.quiesce(id, options.force === true);
      await this.settings.update(id, record.manifest.settings, values);
      await this.#restart(record);
      // Plugins it shares a changed value with read theirs again.
      const sharing = new Set(
        record.manifest.settings.flatMap(({ key, sharedWith }) =>
          key in values ? sharedWith : [],
        ),
      );
      for (const other of sharing) {
        const user = this.#plugins.get(other);
        if (user && other !== id) await this.#restart(user);
      }
      return record;
    });
  }

  /** `POST /v1/admin/plugins/:id/restart` (see `quiesce`). */
  restart(id: string, options: { force?: boolean } = {}) {
    return this.exclusive(async () => {
      const record = this.plugin(id);
      await this.quiesce(id, options.force === true);
      await this.#restart(record);
      return record;
    });
  }

  async #restart(record: PluginRecord) {
    if (!record.provider) return;
    record.provider.restart();
    await record.provider.refreshHealth().catch(() => {});
  }

  /** Adds a provider directly (used by tests and embedders). */
  register(provider: Provider) {
    this.#builtin.set(provider.id, provider);
  }

  #all(): Provider[] {
    const out: Provider[] = [...this.#builtin.values()];
    for (const record of this.#plugins.values()) {
      if (record.provider && !this.#builtin.has(record.manifest.id)) {
        out.push(record.provider);
      }
    }
    return out;
  }

  async refreshHealth() {
    await Promise.all(
      this.#all().map((provider) =>
        provider
          .refreshHealth()
          .catch((error) =>
            log.warn(`${provider.id} health: ${errorMessage(error)}`),
          ),
      ),
    );
  }

  startHealthLoop(intervalMs = 5 * 60_000) {
    this.#timer = setInterval(() => this.refreshHealth(), intervalMs);
  }

  list(): ProviderInfo[] {
    return this.#all().map((provider) => this.#withServices(provider.info()));
  }

  /** Marks a provider degraded while a service it needs is not ready. */
  #withServices(info: ProviderInfo): ProviderInfo {
    if (info.status !== "healthy") return info;
    const missing = info.requiresServices.filter((id) => {
      const status = this.services.status(id);
      return status === null || status === "failed";
    });
    if (missing.length === 0) return info;
    return {
      ...info,
      status: "degraded",
      message: `Service unavailable: ${missing.join(", ")}`,
    };
  }

  get(id: string): Provider {
    const provider =
      this.#builtin.get(id) ?? this.#plugins.get(id)?.provider ?? null;
    if (!provider) {
      throw new ApiError(404, "NOT_FOUND", `Unknown provider ${id}`);
    }
    return provider;
  }

  has(id: string) {
    return this.#builtin.has(id) || Boolean(this.#plugins.get(id)?.provider);
  }

  ids() {
    return this.#all().map((provider) => provider.id);
  }

  dispose() {
    this.#disposed = true;
    if (this.#timer) clearInterval(this.#timer);
    if (this.#watchTimer) clearTimeout(this.#watchTimer);
    for (const { watcher } of this.#watchers.values()) watcher.close();
    this.#watchers.clear();
    for (const provider of this.#all()) provider.dispose();
    for (const provider of this.#retiring) provider.dispose();
    this.#retiring.clear();
  }
}

function folderInode(dir: string): number | null {
  try {
    return statSync(dir).ino;
  } catch {
    return null;
  }
}
