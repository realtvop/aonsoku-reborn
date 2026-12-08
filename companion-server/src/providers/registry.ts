import type { Config } from "../config";
import { ApiError, errorMessage } from "../http/errors";
import { logger } from "../log";
import type { ServicePool } from "../services/pool";
import { loadPlugins } from "./plugin";
import type { Provider, ProviderInfo } from "./types";
import { YtDlpProvider } from "./yt-dlp";

const log = logger("providers");

/** yt-dlp is the only built-in; everything else comes from plugins. */
export class ProviderRegistry {
  readonly #providers = new Map<string, Provider>();
  pluginErrors: { dir: string; error: string }[] = [];
  #timer: ReturnType<typeof setInterval> | null = null;

  constructor(
    private readonly config: Config,
    private readonly services: ServicePool,
  ) {}

  async load() {
    if (this.config.providers.ytDlp.enabled) {
      this.#providers.set("yt-dlp", new YtDlpProvider(this.config));
    }
    const { plugins, errors } = await loadPlugins(
      this.config.pluginsDir,
      new Set(["yt-dlp"]),
      {
        callTimeoutMs: this.config.providers.pluginCallTimeoutMs,
        downloadTimeoutMs: this.config.providers.pluginDownloadTimeoutMs,
        serviceUrls: () => this.services.urls(),
      },
    );
    for (const plugin of plugins) this.#providers.set(plugin.id, plugin);
    this.pluginErrors = errors;
  }

  /** Adds a provider directly (used by tests and embedders). */
  register(provider: Provider) {
    this.#providers.set(provider.id, provider);
  }

  async refreshHealth() {
    await Promise.all(
      [...this.#providers.values()].map((provider) =>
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
    return [...this.#providers.values()].map((provider) =>
      this.#withServices(provider.info()),
    );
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
    const provider = this.#providers.get(id);
    if (!provider) {
      throw new ApiError(404, "NOT_FOUND", `Unknown provider ${id}`);
    }
    return provider;
  }

  has(id: string) {
    return this.#providers.has(id);
  }

  ids() {
    return [...this.#providers.keys()];
  }

  dispose() {
    if (this.#timer) clearInterval(this.#timer);
    for (const provider of this.#providers.values()) provider.dispose();
  }
}
