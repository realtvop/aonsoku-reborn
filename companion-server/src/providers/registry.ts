import { existsSync, type FSWatcher, readFileSync, watch } from "node:fs";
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
}

export interface PluginError {
  /** Folder name; bundled folders are prefixed with `bundled/`. */
  dir: string;
  error: string;
}

const WATCH_DEBOUNCE_MS = 2000;

/**
 * Every provider is a plugin: the bundled ones in `companion-server/plugins`
 * (yt-dlp, also the reference plugin) and the installed ones in
 * `${DATA_DIR}/plugins`, where an installed plugin replaces a bundled one
 * with the same id. Disabled plugins are listed but never started.
 *
 * `sync()` compares the folders with what runs and only restarts plugins
 * whose folder or manifest changed, so a rescan, an install or a dropped-in
 * folder never interrupts the other plugins' calls.
 */
export class ProviderRegistry {
  readonly #builtin = new Map<string, Provider>();
  readonly #plugins = new Map<string, PluginRecord>();
  readonly settings: PluginSettingsStore;
  readonly sources: ProvenanceStore;
  pluginErrors: PluginError[] = [];
  #timer: ReturnType<typeof setInterval> | null = null;
  #queue: Promise<unknown> = Promise.resolve();
  #watchers = new Map<string, FSWatcher>();
  #watchTimer: ReturnType<typeof setTimeout> | null = null;
  #watching = false;
  #disposed = false;
  /** Called after every sync that changed something. */
  onChange: (() => void) | null = null;

  constructor(
    private readonly config: Config,
    private readonly services: ServicePool,
  ) {
    this.settings = new PluginSettingsStore(config.pluginSettingsDir);
    this.sources = new ProvenanceStore(
      path.join(config.dataDir, "plugin-sources.json"),
    );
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
   * Runs plugin installs, updates, removals and rescans one at a time, so
   * a rescan never sees a half-swapped folder.
   */
  exclusive<T>(task: () => Promise<T>): Promise<T> {
    const next = this.#queue.then(task, task);
    this.#queue = next.catch(() => {});
    return next;
  }

  async load() {
    await this.sync();
  }

  /**
   * Reads the plugin folders and brings the running plugins in line: new
   * folders start, removed ones stop, changed manifests restart. `restart`
   * names plugins to restart even if their manifest is unchanged (their
   * code was replaced). Returns the ids that changed.
   */
  async sync(options: { restart?: string[] } = {}): Promise<string[]> {
    const bundled = await scanPlugins(this.config.bundledPluginsDir);
    const installed = await scanPlugins(this.config.pluginsDir);
    const disabled = this.#disabled();
    const provenance = this.sources.all();
    const errors: PluginError[] = [
      ...bundled.errors.map((e) => ({ ...e, dir: `bundled/${e.dir}` })),
      ...installed.errors,
    ];
    const wanted = new Map<
      string,
      {
        entry: PluginEntry;
        location: "bundled" | "installed";
        overrides: boolean;
      }
    >();
    for (const entry of bundled.entries) {
      wanted.set(entry.manifest.id, {
        entry,
        location: "bundled",
        overrides: false,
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
      });
    }

    const changed: string[] = [];
    for (const [id, record] of this.#plugins) {
      if (wanted.has(id)) continue;
      record.provider?.dispose();
      this.#plugins.delete(id);
      changed.push(id);
      log.info(`unloaded plugin ${id}`);
    }
    const restart = new Set(options.restart ?? []);
    for (const [id, { entry, location, overrides }] of wanted) {
      const source = provenance[id] ?? null;
      const current = this.#plugins.get(id);
      const enabled = !disabled.has(id);
      const details = {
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
      };
      if (
        current &&
        current.dir === entry.dir &&
        current.fingerprint === entry.fingerprint &&
        current.enabled === enabled &&
        !restart.has(id)
      ) {
        Object.assign(current, details);
        continue;
      }
      current?.provider?.dispose();
      const record: PluginRecord = {
        manifest: entry.manifest,
        dir: entry.dir,
        ...details,
        enabled,
        provider: null,
        fingerprint: entry.fingerprint,
      };
      if (enabled) record.provider = this.#host(record);
      this.#plugins.set(id, record);
      changed.push(id);
      log.info(
        `${enabled ? "loaded" : "disabled"} ${record.source} plugin ${id}${entry.manifest.version ? ` ${entry.manifest.version}` : ""}`,
      );
    }
    this.pluginErrors = errors;
    if (this.#watching) this.#watchPluginDirs();
    if (changed.length > 0) this.onChange?.();
    return changed;
  }

  #host(record: PluginRecord) {
    const { id } = record.manifest;
    return new PluginProvider(record.manifest, record.dir, {
      callTimeoutMs: this.config.providers.pluginCallTimeoutMs,
      downloadTimeoutMs: this.config.providers.pluginDownloadTimeoutMs,
      serviceUrls: () => this.services.urls(),
      dataDir: path.join(this.config.pluginDataDir, id),
      settings: () => this.settings.resolved(id, record.manifest.settings),
      location: record.location,
      env: this.config.env,
    });
  }

  /** Reads the plugin folders again and checks the health of what changed. */
  async reloadPlugins(options: { restart?: string[] } = {}) {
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

  /** `POST /v1/admin/plugins/rescan` and the folder watcher. */
  rescan() {
    return this.exclusive(() => this.reloadPlugins());
  }

  /**
   * Watches `${DATA_DIR}/plugins` and each plugin's `plugin.json`, so a
   * folder dropped in by hand appears within seconds and an edited manifest
   * reloads. Staging folders (`.install-*`, `.old-*`) are ignored. Where
   * the filesystem cannot be watched, rescan from the app instead.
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
        this.#watchers.delete(dir);
      });
      this.#watchers.set(dir, watcher);
    } catch (error) {
      log.warn(`cannot watch ${dir}: ${errorMessage(error)}`);
    }
  }

  #watchPluginDirs() {
    const dirs = new Set(
      [...this.#plugins.values()]
        .filter((record) => record.location === "installed")
        .map((record) => record.dir),
    );
    for (const [dir, watcher] of this.#watchers) {
      if (dir !== this.config.pluginsDir && !dirs.has(dir)) {
        watcher.close();
        this.#watchers.delete(dir);
      }
    }
    for (const dir of dirs) {
      this.#addWatcher(dir, (name) => name === null || name === "plugin.json");
    }
  }

  #scheduleRescan() {
    if (this.#disposed) return;
    if (this.#watchTimer) clearTimeout(this.#watchTimer);
    this.#watchTimer = setTimeout(() => {
      this.#watchTimer = null;
      this.rescan().catch((error) =>
        log.warn(`plugin rescan failed: ${errorMessage(error)}`),
      );
    }, WATCH_DEBOUNCE_MS);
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

  async setEnabled(id: string, enabled: boolean) {
    const record = this.plugin(id);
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

  async setPinned(id: string, pinned: boolean) {
    const record = this.plugin(id);
    if (record.location === "bundled" && !record.repository) {
      throw new ApiError(
        400,
        "INVALID_INPUT",
        "Bundled plugins update with the server",
      );
    }
    await this.sources.patch(id, { pinned });
    record.pinned = pinned;
  }

  /** Restarts a running plugin so it reads its settings again. */
  async restart(id: string) {
    const record = this.plugin(id);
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
    for (const watcher of this.#watchers.values()) watcher.close();
    this.#watchers.clear();
    for (const provider of this.#all()) provider.dispose();
  }
}
