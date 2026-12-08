import { existsSync, readFileSync } from "node:fs";
import { rename, writeFile } from "node:fs/promises";
import path from "node:path";
import type { Config } from "../config";
import { ApiError, errorMessage } from "../http/errors";
import { logger } from "../log";
import type { ServicePool } from "../services/pool";
import { randomToken } from "../util/ids";
import { type PluginManifest, PluginProvider, scanPlugins } from "./plugin";
import { PluginSettingsStore } from "./plugin-settings";
import type { Provider, ProviderInfo } from "./types";

const log = logger("providers");

export interface PluginRecord {
  manifest: PluginManifest;
  dir: string;
  /** `bundled` ships with the server; `installed` lives in `${DATA_DIR}`. */
  source: "bundled" | "installed";
  /** An installed plugin that replaces a bundled one with the same id. */
  overridesBundled: boolean;
  enabled: boolean;
  provider: PluginProvider | null;
}

/**
 * Every provider is a plugin: the bundled ones in `companion-server/plugins`
 * (yt-dlp, also the reference plugin) and the installed ones in
 * `${DATA_DIR}/plugins`, where an installed plugin replaces a bundled one
 * with the same id. Disabled plugins are listed but never started.
 */
export class ProviderRegistry {
  readonly #builtin = new Map<string, Provider>();
  readonly #plugins = new Map<string, PluginRecord>();
  readonly settings: PluginSettingsStore;
  pluginErrors: { dir: string; error: string }[] = [];
  #timer: ReturnType<typeof setInterval> | null = null;

  constructor(
    private readonly config: Config,
    private readonly services: ServicePool,
  ) {
    this.settings = new PluginSettingsStore(config.pluginSettingsDir);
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

  async load() {
    const bundled = await scanPlugins(this.config.bundledPluginsDir);
    const installed = await scanPlugins(this.config.pluginsDir);
    const disabled = this.#disabled();
    const errors = [
      ...bundled.errors.map((e) => ({ ...e, dir: `bundled/${e.dir}` })),
      ...installed.errors,
    ];
    const records = new Map<string, PluginRecord>();
    for (const entry of bundled.entries) {
      records.set(entry.manifest.id, {
        manifest: entry.manifest,
        dir: entry.dir,
        source: "bundled",
        overridesBundled: false,
        enabled: !disabled.has(entry.manifest.id),
        provider: null,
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
      records.set(entry.manifest.id, {
        manifest: entry.manifest,
        dir: entry.dir,
        source: "installed",
        overridesBundled: records.has(entry.manifest.id),
        enabled: !disabled.has(entry.manifest.id),
        provider: null,
      });
    }
    for (const record of records.values()) {
      if (record.enabled) record.provider = this.#host(record);
      this.#plugins.set(record.manifest.id, record);
      log.info(
        `${record.enabled ? "loaded" : "disabled"} ${record.source} plugin ${record.manifest.id}`,
      );
    }
    this.pluginErrors = errors;
  }

  #host(record: PluginRecord) {
    const { id } = record.manifest;
    return new PluginProvider(record.manifest, record.dir, {
      callTimeoutMs: this.config.providers.pluginCallTimeoutMs,
      downloadTimeoutMs: this.config.providers.pluginDownloadTimeoutMs,
      serviceUrls: () => this.services.urls(),
      dataDir: path.join(this.config.pluginDataDir, id),
      settings: () => this.settings.resolved(id, record.manifest.settings),
      source: record.source,
      env: this.config.env,
    });
  }

  /** Stops every plugin and reads the plugin folders again. */
  async reloadPlugins() {
    for (const record of this.#plugins.values()) record.provider?.dispose();
    this.#plugins.clear();
    await this.load();
    await this.refreshHealth();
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
    if (this.#timer) clearInterval(this.#timer);
    for (const provider of this.#all()) provider.dispose();
  }
}
