import { existsSync, statSync } from "node:fs";
import { chmod, rename, writeFile } from "node:fs/promises";
import path from "node:path";
import {
  AUTO_UPDATE_MODES,
  type Config,
  readOverlay,
  readToml,
  type Table,
} from "../config";
import { invalidInput } from "../http/errors";
import { randomToken } from "../util/ids";

export type SettingType =
  | "boolean"
  | "number"
  | "string"
  | "secret"
  | "path"
  | "select";

export interface SettingField {
  /** Dotted key in `config.toml` / `settings.json`, e.g. `navidrome.url`. */
  key: string;
  type: SettingType;
  group:
    | "modules"
    | "library"
    | "workflows"
    | "navidrome"
    | "discovery"
    | "plugins";
  /** Environment variable that overrides the field and locks it. */
  env?: string;
  default?: boolean | number | string | null;
  min?: number;
  max?: number;
  /** The values a `select` accepts. */
  options?: string[];
}

/**
 * The settings the app may change. Authentication, shell steps, plugin
 * install, CORS, host and port stay in `config.toml` / the environment:
 * whoever can change those could widen their own access.
 */
export const SETTING_FIELDS: SettingField[] = [
  {
    key: "modules.discovery",
    type: "boolean",
    group: "modules",
    env: "MODULE_DISCOVERY",
    default: true,
  },
  {
    key: "modules.workflow",
    type: "boolean",
    group: "modules",
    env: "MODULE_WORKFLOW",
    default: true,
  },
  {
    key: "modules.library",
    type: "boolean",
    group: "modules",
    env: "MODULE_LIBRARY",
    default: true,
  },
  {
    key: "library.music_dir",
    type: "path",
    group: "library",
    env: "MUSIC_DIR",
    default: null,
  },
  {
    key: "library.read_only",
    type: "boolean",
    group: "library",
    env: "LIBRARY_READ_ONLY",
    default: false,
  },
  {
    key: "library.naming_template",
    type: "string",
    group: "library",
    default: "{albumArtist}/{album}/{disc}{track} - {title}",
  },
  {
    key: "workflows.max_parallel_runs",
    type: "number",
    group: "workflows",
    default: 2,
    min: 1,
    max: 16,
  },
  {
    key: "workflows.retention_hours",
    type: "number",
    group: "workflows",
    default: 48,
    min: 1,
    max: 24 * 90,
  },
  {
    key: "navidrome.url",
    type: "string",
    group: "navidrome",
    env: "NAVIDROME_URL",
    default: null,
  },
  {
    key: "navidrome.username",
    type: "string",
    group: "navidrome",
    env: "NAVIDROME_USERNAME",
    default: null,
  },
  {
    key: "navidrome.password",
    type: "secret",
    group: "navidrome",
    env: "NAVIDROME_PASSWORD",
    default: null,
  },
  {
    key: "navidrome.scan_debounce_ms",
    type: "number",
    group: "navidrome",
    default: 10_000,
    min: 0,
    max: 10 * 60_000,
  },
  {
    key: "discovery.search_timeout_ms",
    type: "number",
    group: "discovery",
    default: 15_000,
    min: 1000,
    max: 120_000,
  },
  {
    key: "discovery.preview_cache_seconds",
    type: "number",
    group: "discovery",
    default: 600,
    min: 0,
    max: 86_400,
  },
  {
    key: "providers.plugins.call_timeout_ms",
    type: "number",
    group: "plugins",
    default: 20_000,
    min: 1000,
    max: 10 * 60_000,
  },
  {
    key: "providers.plugins.download_timeout_ms",
    type: "number",
    group: "plugins",
    default: 30 * 60_000,
    min: 60_000,
    max: 6 * 60 * 60_000,
  },
  {
    // Which GitHub plugin updates install on their own: none, patch
    // releases, or patch and minor releases. Pinned plugins never do.
    key: "providers.plugins.auto_update",
    type: "select",
    group: "plugins",
    default: "off",
    options: AUTO_UPDATE_MODES,
  },
];

export type SettingSource = "env" | "app" | "file" | "default";

export interface SettingState {
  key: string;
  type: SettingType;
  group: SettingField["group"];
  /** Secrets are never returned; `isSet` says whether one is stored. */
  value: boolean | number | string | null;
  isSet: boolean;
  source: SettingSource;
  /** Set by an environment variable, so the app cannot change it. */
  locked: boolean;
  env: string | null;
  default: boolean | number | string | null;
  min: number | null;
  max: number | null;
  options: string[] | null;
}

function getPath(source: Table, key: string): unknown {
  let current: unknown = source;
  for (const part of key.split(".")) {
    if (!current || typeof current !== "object" || Array.isArray(current))
      return undefined;
    current = (current as Table)[part];
  }
  return current;
}

function setPath(target: Table, key: string, value: unknown) {
  const parts = key.split(".");
  let current = target;
  for (const part of parts.slice(0, -1)) {
    const next = current[part];
    if (!next || typeof next !== "object" || Array.isArray(next)) {
      current[part] = {};
    }
    current = current[part] as Table;
  }
  const last = parts[parts.length - 1];
  if (value === undefined) delete current[last];
  else current[last] = value;
}

/** Removes tables left empty after a key was cleared. */
function prune(value: Table): Table {
  for (const [key, child] of Object.entries(value)) {
    if (child && typeof child === "object" && !Array.isArray(child)) {
      prune(child as Table);
      if (Object.keys(child as Table).length === 0) delete value[key];
    }
  }
  return value;
}

function present(value: unknown) {
  return value !== undefined && value !== null && value !== "";
}

/** Current value, origin and lock of every editable setting. */
export function describeSettings(
  config: Config,
  env: NodeJS.ProcessEnv = config.env,
): SettingState[] {
  const file = readToml(path.join(config.dataDir, "config.toml"));
  const overlay = readOverlay(config.settingsFile);
  return SETTING_FIELDS.map((field) => {
    const envValue = field.env ? env[field.env] : undefined;
    let source: SettingSource = "default";
    let raw: unknown = field.default ?? null;
    if (field.env && envValue !== undefined && envValue.trim() !== "") {
      source = "env";
      raw = envValue;
    } else if (present(getPath(overlay, field.key))) {
      source = "app";
      raw = getPath(overlay, field.key);
    } else if (present(getPath(file, field.key))) {
      source = "file";
      raw = getPath(file, field.key);
    }
    const isSet = present(raw);
    return {
      key: field.key,
      type: field.type,
      group: field.group,
      value: field.type === "secret" ? null : coerce(field, raw),
      isSet,
      source,
      locked: source === "env",
      env: field.env ?? null,
      default: field.type === "secret" ? null : (field.default ?? null),
      min: field.min ?? null,
      max: field.max ?? null,
      options: field.options ?? null,
    };
  });
}

function coerce(field: SettingField, raw: unknown) {
  if (raw === null || raw === undefined) return null;
  if (field.type === "boolean") {
    if (typeof raw === "boolean") return raw;
    return ["1", "true", "yes", "on"].includes(String(raw).toLowerCase());
  }
  if (field.type === "number") {
    const parsed = typeof raw === "number" ? raw : Number(raw);
    return Number.isFinite(parsed) ? parsed : null;
  }
  return String(raw);
}

/** Checks one submitted value; `null` clears the app's value. */
function validate(field: SettingField, value: unknown): unknown {
  if (value === null) return undefined;
  switch (field.type) {
    case "boolean":
      if (typeof value !== "boolean")
        throw invalidInput(`${field.key} must be true or false`);
      return value;
    case "number": {
      if (typeof value !== "number" || !Number.isFinite(value))
        throw invalidInput(`${field.key} must be a number`);
      const rounded = Math.round(value);
      if (field.min !== undefined && rounded < field.min)
        throw invalidInput(`${field.key} must be at least ${field.min}`);
      if (field.max !== undefined && rounded > field.max)
        throw invalidInput(`${field.key} must be at most ${field.max}`);
      return rounded;
    }
    case "select":
      if (typeof value !== "string" || !field.options?.includes(value))
        throw invalidInput(
          `${field.key} must be one of ${field.options?.join(", ")}`,
        );
      return value;
    case "path": {
      if (typeof value !== "string")
        throw invalidInput(`${field.key} must be a path`);
      const trimmed = value.trim();
      if (trimmed === "") return undefined;
      if (!path.isAbsolute(trimmed))
        throw invalidInput(`${field.key} must be an absolute path`);
      if (!existsSync(trimmed) || !statSync(trimmed).isDirectory())
        throw invalidInput(`${field.key}: ${trimmed} is not a directory`);
      return trimmed;
    }
    default: {
      if (typeof value !== "string")
        throw invalidInput(`${field.key} must be text`);
      if (value.length > 2000) throw invalidInput(`${field.key} is too long`);
      const trimmed = field.type === "secret" ? value : value.trim();
      if (trimmed === "") return undefined;
      if (field.key === "navidrome.url" && !/^https?:\/\//i.test(trimmed))
        throw invalidInput("navidrome.url must start with http:// or https://");
      if (
        field.key === "library.naming_template" &&
        !trimmed.includes("{title}")
      )
        throw invalidInput("library.naming_template must contain {title}");
      return trimmed;
    }
  }
}

/**
 * Saves changed settings to `settings.json` (mode 0600: it may hold the
 * Navidrome password). Locked and unknown keys are rejected. They take
 * effect after a reload.
 */
export async function updateSettings(
  config: Config,
  changes: Record<string, unknown>,
  env: NodeJS.ProcessEnv = config.env,
) {
  const overlay = readOverlay(config.settingsFile);
  for (const [key, value] of Object.entries(changes)) {
    const field = SETTING_FIELDS.find((item) => item.key === key);
    if (!field) throw invalidInput(`Unknown setting ${key}`);
    if (field.env && env[field.env]?.trim()) {
      throw invalidInput(
        `${key} is set by ${field.env} and cannot be changed here`,
      );
    }
    setPath(overlay, key, validate(field, value));
  }
  const temporary = `${config.settingsFile}.${randomToken(6)}.tmp`;
  await writeFile(temporary, `${JSON.stringify(prune(overlay), null, 2)}\n`, {
    mode: 0o600,
  });
  await chmod(temporary, 0o600).catch(() => {});
  await rename(temporary, config.settingsFile);
}
