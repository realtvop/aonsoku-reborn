import { existsSync, mkdirSync, readFileSync, realpathSync } from "node:fs";
import os from "node:os";
import path from "node:path";

export interface ServiceConfig {
  id: string;
  name: string;
  type: "external" | "process";
  /** Internal URL injected into workflow steps as `services.<id>.url`. */
  url: string;
  /** Health probe URL; defaults to `url`. */
  healthUrl: string;
  command: string[];
  cwd: string | null;
  env: Record<string, string>;
  startup: "eager" | "lazy";
  maxConcurrentJobs: number;
  idleTtlSeconds: number | null;
  warmupTimeoutSeconds: number;
  healthIntervalSeconds: number;
}

export interface Config {
  host: string;
  port: number;
  dataDir: string;
  runsDir: string;
  /** Plugins installed by the operator or from the app. */
  pluginsDir: string;
  /** Plugins shipped with the server (`companion-server/plugins/`). */
  bundledPluginsDir: string;
  /** Per-plugin data (`AONSOKU_PLUGIN_DATA_DIR`), outside the plugin code. */
  pluginDataDir: string;
  /** Per-plugin settings and setting files, owned by the server. */
  pluginSettingsDir: string;
  /** Replaced plugin versions kept for rollback (`<id>/<version>/`). */
  pluginVersionsDir: string;
  /** Settings changed from the app; they override `config.toml`. */
  settingsFile: string;
  workflowsDir: string;
  presetsDir: string;
  scriptsDir: string;
  musicDir: string | null;
  auth: {
    tokens: string[];
    allowedIdentityOrigins: string[];
  };
  corsOrigins: string[];
  /** Behind a reverse proxy: take the client address from X-Forwarded-For. */
  trustProxy: boolean;
  modules: { discovery: boolean; workflow: boolean; library: boolean };
  workflows: {
    allowShellSteps: boolean;
    maxParallelRuns: number;
    retentionHours: number;
  };
  library: { readOnly: boolean; namingTemplate: string };
  navidrome: {
    url: string;
    username: string;
    password: string;
    scanDebounceMs: number;
  } | null;
  discovery: { searchTimeoutMs: number; previewCacheSeconds: number };
  providers: {
    /** Lets the app upload plugins (`ALLOW_PLUGIN_INSTALL`). */
    allowPluginInstall: boolean;
    pluginCallTimeoutMs: number;
    pluginDownloadTimeoutMs: number;
    /** For GitHub's API (`GITHUB_TOKEN`); never settable from the app. */
    githubToken: string | null;
    /** Which plugin updates install on their own. */
    autoUpdate: AutoUpdateMode;
  };
  tools: { python: string; ffmpeg: string; ffprobe: string };
  services: ServiceConfig[];
  /** The environment the config was read from; plugins pick from it. */
  env: NodeJS.ProcessEnv;
}

export type Table = Record<string, unknown>;

export type AutoUpdateMode = "off" | "patch" | "minor";
export const AUTO_UPDATE_MODES: AutoUpdateMode[] = ["off", "patch", "minor"];

/** `DATA_DIR`, or `~/.aonsoku-companion` outside Docker. */
export function resolveDataDir(env: NodeJS.ProcessEnv = process.env): string {
  const configured = env.DATA_DIR?.trim();
  if (configured) return path.resolve(configured);
  return path.join(os.homedir(), ".aonsoku-companion");
}

const PACKAGE_ROOT = path.resolve(import.meta.dir, "..");

export function loadConfig(env: NodeJS.ProcessEnv = process.env): Config {
  const configuredDataDir = resolveDataDir(env);
  for (const dir of [
    "",
    "runs",
    "plugins",
    "plugin-data",
    "plugin-settings",
    "plugin-versions",
    "workflows",
  ]) {
    mkdirSync(path.join(configuredDataDir, dir), { recursive: true });
  }
  // Canonical paths, so `realpath` checks and relative paths agree.
  const dataDir = realpathSync(configuredDataDir);
  const file = mergeTables(
    readToml(path.join(dataDir, "config.toml")),
    readOverlay(path.join(dataDir, SETTINGS_FILE)),
  );

  const server = table(file.server);
  const auth = table(file.auth);
  const modules = table(file.modules);
  const workflows = table(file.workflows);
  const library = table(file.library);
  const navidrome = table(file.navidrome);
  const discovery = table(file.discovery);
  const providers = table(file.providers);
  const plugins = table(providers.plugins);
  const tools = table(file.tools);

  const musicDirRaw = env.MUSIC_DIR?.trim() || str(library.music_dir) || null;
  const musicDir =
    musicDirRaw && existsSync(musicDirRaw)
      ? realpathSync(path.resolve(musicDirRaw))
      : null;

  const navidromeUrl = env.NAVIDROME_URL?.trim() || str(navidrome.url);
  const navidromeUser =
    env.NAVIDROME_USERNAME?.trim() || str(navidrome.username);
  const navidromePassword =
    env.NAVIDROME_PASSWORD ?? str(navidrome.password) ?? "";

  const tokens = [
    ...csv(env.COMPANION_TOKEN),
    ...list(auth.tokens).filter((v): v is string => typeof v === "string"),
  ];

  return {
    host: env.HOST?.trim() || str(server.host) || "0.0.0.0",
    port: int(env.PORT, int(server.port, 4545)),
    dataDir,
    runsDir: path.join(dataDir, "runs"),
    pluginsDir: path.join(dataDir, "plugins"),
    bundledPluginsDir: path.join(PACKAGE_ROOT, "plugins"),
    pluginDataDir: path.join(dataDir, "plugin-data"),
    pluginSettingsDir: path.join(dataDir, "plugin-settings"),
    pluginVersionsDir: path.join(dataDir, "plugin-versions"),
    settingsFile: path.join(dataDir, SETTINGS_FILE),
    workflowsDir: path.join(dataDir, "workflows"),
    presetsDir: path.join(PACKAGE_ROOT, "presets"),
    scriptsDir: path.join(PACKAGE_ROOT, "scripts"),
    musicDir,
    auth: {
      tokens,
      allowedIdentityOrigins: [
        ...csv(env.ALLOWED_IDENTITY_ORIGINS),
        ...list(auth.allowed_identity_origins).filter(
          (v): v is string => typeof v === "string",
        ),
      ].map(normalizeOrigin),
    },
    corsOrigins: [
      ...csv(env.CORS_ORIGINS),
      ...list(server.cors_origins).filter(
        (v): v is string => typeof v === "string",
      ),
    ],
    trustProxy: bool(env.TRUST_PROXY, bool(server.trust_proxy, false)),
    modules: {
      discovery: bool(env.MODULE_DISCOVERY, bool(modules.discovery, true)),
      workflow: bool(env.MODULE_WORKFLOW, bool(modules.workflow, true)),
      library: bool(env.MODULE_LIBRARY, bool(modules.library, true)),
    },
    workflows: {
      allowShellSteps: bool(
        env.ALLOW_SHELL_STEPS,
        bool(workflows.allow_shell_steps, false),
      ),
      maxParallelRuns: Math.max(1, int(workflows.max_parallel_runs, 2)),
      retentionHours: Math.max(1, int(workflows.retention_hours, 48)),
    },
    library: {
      readOnly: bool(env.LIBRARY_READ_ONLY, bool(library.read_only, false)),
      namingTemplate:
        str(library.naming_template) ??
        "{albumArtist}/{album}/{disc}{track} - {title}",
    },
    navidrome:
      navidromeUrl && navidromeUser
        ? {
            url: navidromeUrl.replace(/\/+$/, ""),
            username: navidromeUser,
            password: navidromePassword,
            scanDebounceMs: int(navidrome.scan_debounce_ms, 10_000),
          }
        : null,
    discovery: {
      searchTimeoutMs: int(discovery.search_timeout_ms, 15_000),
      previewCacheSeconds: int(discovery.preview_cache_seconds, 600),
    },
    providers: {
      allowPluginInstall: bool(
        env.ALLOW_PLUGIN_INSTALL,
        bool(plugins.allow_install, true),
      ),
      pluginCallTimeoutMs: int(plugins.call_timeout_ms, 20_000),
      pluginDownloadTimeoutMs: int(plugins.download_timeout_ms, 30 * 60_000),
      githubToken: env.GITHUB_TOKEN?.trim() || str(plugins.github_token),
      autoUpdate: AUTO_UPDATE_MODES.includes(
        plugins.auto_update as AutoUpdateMode,
      )
        ? (plugins.auto_update as AutoUpdateMode)
        : "off",
    },
    tools: {
      python: env.PYTHON_BIN?.trim() || str(tools.python) || "python3",
      ffmpeg: env.FFMPEG_BIN?.trim() || str(tools.ffmpeg) || "ffmpeg",
      ffprobe: env.FFPROBE_BIN?.trim() || str(tools.ffprobe) || "ffprobe",
    },
    services: list(file.services).map((entry) => parseService(table(entry))),
    env,
  };
}

function parseService(entry: Table): ServiceConfig {
  const id = str(entry.id);
  if (!id || !/^[a-z0-9][a-z0-9-]*$/.test(id)) {
    throw new Error(`config.toml: invalid service id ${JSON.stringify(id)}`);
  }
  const type = entry.type === "process" ? "process" : "external";
  const url = str(entry.url);
  if (!url) throw new Error(`config.toml: service ${id} needs a url`);
  const command = list(entry.command).filter(
    (v): v is string => typeof v === "string",
  );
  if (type === "process" && command.length === 0) {
    throw new Error(`config.toml: process service ${id} needs a command`);
  }
  const env: Record<string, string> = {};
  for (const [key, value] of Object.entries(table(entry.env))) {
    if (typeof value === "string") env[key] = value;
  }
  return {
    id,
    name: str(entry.name) ?? id,
    type,
    url,
    healthUrl: str(entry.health_url) ?? url,
    command,
    cwd: str(entry.cwd),
    env,
    startup: entry.startup === "eager" ? "eager" : "lazy",
    maxConcurrentJobs: Math.max(1, int(entry.max_concurrent_jobs, 1)),
    idleTtlSeconds:
      entry.idle_ttl_seconds === undefined
        ? null
        : int(entry.idle_ttl_seconds, 0),
    warmupTimeoutSeconds: int(entry.warmup_timeout_seconds, 120),
    healthIntervalSeconds: Math.max(5, int(entry.health_interval_seconds, 30)),
  };
}

export const SETTINGS_FILE = "settings.json";

export function readToml(file: string): Table {
  if (!existsSync(file)) return {};
  return table(Bun.TOML.parse(readFileSync(file, "utf8")));
}

/**
 * `${DATA_DIR}/settings.json`: settings saved from the app, in the same
 * shape as `config.toml`. A broken file is ignored rather than fatal.
 */
export function readOverlay(file: string): Table {
  if (!existsSync(file)) return {};
  try {
    return table(JSON.parse(readFileSync(file, "utf8")));
  } catch {
    return {};
  }
}

/** Deep-merges tables; `overlay` wins, arrays are replaced. */
export function mergeTables(base: Table, overlay: Table): Table {
  const out: Table = { ...base };
  for (const [key, value] of Object.entries(overlay)) {
    const current = out[key];
    out[key] =
      isTable(value) && isTable(current) ? mergeTables(current, value) : value;
  }
  return out;
}

function isTable(value: unknown): value is Table {
  return Boolean(value) && typeof value === "object" && !Array.isArray(value);
}

function normalizeOrigin(value: string): string {
  try {
    return new URL(value).origin;
  } catch {
    return value.replace(/\/+$/, "");
  }
}

function table(value: unknown): Table {
  return value && typeof value === "object" && !Array.isArray(value)
    ? (value as Table)
    : {};
}

function list(value: unknown): unknown[] {
  return Array.isArray(value) ? value : [];
}

function str(value: unknown): string | null {
  return typeof value === "string" && value.trim() !== "" ? value : null;
}

function csv(value: string | undefined): string[] {
  return (value ?? "")
    .split(",")
    .map((part) => part.trim())
    .filter(Boolean);
}

function int(value: unknown, fallback: number): number {
  const parsed =
    typeof value === "number" ? value : Number.parseInt(String(value), 10);
  return Number.isFinite(parsed) ? parsed : fallback;
}

function bool(value: unknown, fallback: boolean): boolean {
  if (typeof value === "boolean") return value;
  if (typeof value === "string") {
    const lower = value.trim().toLowerCase();
    if (["1", "true", "yes", "on"].includes(lower)) return true;
    if (["0", "false", "no", "off"].includes(lower)) return false;
  }
  return fallback;
}
