import { existsSync, readFileSync } from "node:fs";
import { chmod, mkdir, rename, rm, stat, writeFile } from "node:fs/promises";
import path from "node:path";
import { invalidInput } from "../http/errors";
import { randomToken } from "../util/ids";

export type PluginSettingType =
  | "string"
  | "secret"
  | "text"
  | "boolean"
  | "number"
  | "select"
  | "file";

/** One entry of `plugin.json` → `settings`. */
export interface PluginSettingSpec {
  key: string;
  type: PluginSettingType;
  label: string;
  description: string | null;
  default: string | number | boolean | null;
  options: string[];
  placeholder: string | null;
  /** For `file`: the largest accepted file, in bytes (default 1 MiB). */
  maxBytes: number;
  /**
   * Other plugins that get this value for their own setting of the same key
   * and type while that one is empty. Only the owner can offer it.
   */
  sharedWith: string[];
}

/**
 * A field the app asks for before it runs an action (a sign-in's username
 * and password, a two-step code). Like a setting, but never stored, and
 * never a file.
 */
export interface PluginInputSpec {
  key: string;
  type: Exclude<PluginSettingType, "file">;
  label: string;
  description: string | null;
  default: string | number | boolean | null;
  options: string[];
  placeholder: string | null;
  /** The app must not send it empty. */
  required: boolean;
}

/** One entry of `plugin.json` → `actions`: a button in the app. */
export interface PluginActionSpec {
  id: string;
  label: string;
  description: string | null;
  /** Fields the app asks for first; empty for a plain button. */
  inputs: PluginInputSpec[];
}

const KEY = /^[a-z][a-z0-9_]{0,63}$/;
const TYPES: PluginSettingType[] = [
  "string",
  "secret",
  "text",
  "boolean",
  "number",
  "select",
  "file",
];

export function parseSettingSpecs(raw: unknown): PluginSettingSpec[] {
  if (raw === undefined) return [];
  if (!Array.isArray(raw))
    throw new Error("manifest.settings must be an array");
  const seen = new Set<string>();
  return raw.map((entry, index) => {
    const value = (entry ?? {}) as Record<string, unknown>;
    const key = value.key;
    if (typeof key !== "string" || !KEY.test(key) || seen.has(key)) {
      throw new Error(`manifest.settings[${index}].key is invalid or repeated`);
    }
    seen.add(key);
    const type = value.type as PluginSettingType;
    if (!TYPES.includes(type)) {
      throw new Error(`manifest.settings[${index}].type is not supported`);
    }
    const options = Array.isArray(value.options)
      ? value.options.filter((o): o is string => typeof o === "string")
      : [];
    if (type === "select" && options.length === 0) {
      throw new Error(`manifest.settings[${index}] needs options`);
    }
    const def = value.default;
    return {
      key,
      type,
      label: typeof value.label === "string" ? value.label : key,
      description:
        typeof value.description === "string" ? value.description : null,
      default:
        typeof def === "string" ||
        typeof def === "number" ||
        typeof def === "boolean"
          ? def
          : null,
      options,
      placeholder:
        typeof value.placeholder === "string" ? value.placeholder : null,
      maxBytes:
        typeof value.maxBytes === "number" && value.maxBytes > 0
          ? Math.min(value.maxBytes, 8 * 1024 * 1024)
          : 1024 * 1024,
      sharedWith: Array.isArray(value.sharedWith)
        ? value.sharedWith.filter((id): id is string => typeof id === "string")
        : [],
    };
  });
}

const MAX_INPUTS = 16;

/**
 * Input fields, from a manifest action or from a plugin's follow-up (`where`
 * names them in errors). Throws on anything the apps could not draw.
 */
export function parseInputSpecs(
  raw: unknown,
  where: string,
): PluginInputSpec[] {
  if (raw === undefined || raw === null) return [];
  if (!Array.isArray(raw)) throw new Error(`${where} must be an array`);
  if (raw.length > MAX_INPUTS) {
    throw new Error(`${where} has more than ${MAX_INPUTS} fields`);
  }
  const seen = new Set<string>();
  return raw.map((entry, index) => {
    const value = (entry ?? {}) as Record<string, unknown>;
    const key = value.key;
    if (typeof key !== "string" || !KEY.test(key) || seen.has(key)) {
      throw new Error(`${where}[${index}].key is invalid or repeated`);
    }
    seen.add(key);
    const type = value.type as PluginSettingType;
    if (!TYPES.includes(type) || type === "file") {
      throw new Error(`${where}[${index}].type is not supported`);
    }
    const options = Array.isArray(value.options)
      ? value.options.filter((o): o is string => typeof o === "string")
      : [];
    if (type === "select" && options.length === 0) {
      throw new Error(`${where}[${index}] needs options`);
    }
    const def = value.default;
    return {
      key,
      type,
      label: typeof value.label === "string" ? value.label : key,
      description:
        typeof value.description === "string" ? value.description : null,
      // A secret's default would be sent back to every app.
      default:
        type !== "secret" &&
        (typeof def === "string" ||
          typeof def === "number" ||
          typeof def === "boolean")
          ? def
          : null,
      options,
      placeholder:
        typeof value.placeholder === "string" ? value.placeholder : null,
      required: value.required === true,
    };
  });
}

export function parseActionSpecs(raw: unknown): PluginActionSpec[] {
  if (raw === undefined) return [];
  if (!Array.isArray(raw)) throw new Error("manifest.actions must be an array");
  return raw.map((entry, index) => {
    const value = (entry ?? {}) as Record<string, unknown>;
    if (typeof value.id !== "string" || !KEY.test(value.id)) {
      throw new Error(`manifest.actions[${index}].id is invalid`);
    }
    return {
      id: value.id,
      label: typeof value.label === "string" ? value.label : value.id,
      description:
        typeof value.description === "string" ? value.description : null,
      inputs: parseInputSpecs(
        value.inputs,
        `manifest.actions[${index}].inputs`,
      ),
    };
  });
}

/**
 * The values an app sent for `specs`: every key known, required ones
 * present and not empty, each of its type. Missing optional fields take
 * their default.
 */
export function checkInputs(
  specs: PluginInputSpec[],
  raw: unknown,
): Record<string, string | number | boolean | null> {
  if (
    raw !== undefined &&
    raw !== null &&
    (typeof raw !== "object" || Array.isArray(raw))
  ) {
    throw invalidInput("inputs must be an object");
  }
  const given = (raw ?? {}) as Record<string, unknown>;
  for (const key of Object.keys(given)) {
    if (!specs.some((spec) => spec.key === key)) {
      throw invalidInput(`Unknown input ${key}`);
    }
  }
  const out: Record<string, string | number | boolean | null> = {};
  for (const spec of specs) {
    const value = given[spec.key];
    const empty = value === undefined || value === null || value === "";
    if (empty) {
      if (spec.required) throw invalidInput(`${spec.label} is required`);
      out[spec.key] = spec.default;
      continue;
    }
    out[spec.key] = checkValue(
      { ...spec, maxBytes: 0, sharedWith: [] },
      value,
    ) as string | number | boolean;
  }
  return out;
}

/** What the app sees for a stored value; secrets and files stay hidden. */
export type PluginSettingView =
  | string
  | number
  | boolean
  | null
  | { isSet: boolean; sizeBytes?: number; updatedAt?: string };

/**
 * Plugin settings, owned by the server: `${pluginSettingsDir}/<id>.json`
 * (mode 0600) for values and `${pluginSettingsDir}/<id>/<key>` for `file`
 * settings. The plugin receives them in `initialize`, with each file
 * setting replaced by its absolute path.
 */
export class PluginSettingsStore {
  constructor(private readonly root: string) {}

  #valuesFile(id: string) {
    return path.join(this.root, `${id}.json`);
  }

  #filesDir(id: string) {
    return path.join(this.root, id);
  }

  read(id: string): Record<string, unknown> {
    const file = this.#valuesFile(id);
    if (!existsSync(file)) return {};
    try {
      const parsed = JSON.parse(readFileSync(file, "utf8"));
      return parsed && typeof parsed === "object" ? parsed : {};
    } catch {
      return {};
    }
  }

  /** Values as the plugin receives them, defaults applied. */
  resolved(id: string, specs: PluginSettingSpec[]): Record<string, unknown> {
    const stored = this.read(id);
    const out: Record<string, unknown> = {};
    for (const spec of specs) {
      if (spec.type === "file") {
        const file = path.join(this.#filesDir(id), spec.key);
        out[spec.key] = existsSync(file) ? file : null;
      } else {
        out[spec.key] = stored[spec.key] ?? spec.default ?? null;
      }
    }
    return out;
  }

  async view(
    id: string,
    specs: PluginSettingSpec[],
  ): Promise<Record<string, PluginSettingView>> {
    const stored = this.read(id);
    const out: Record<string, PluginSettingView> = {};
    for (const spec of specs) {
      if (spec.type === "file") {
        const info = await stat(path.join(this.#filesDir(id), spec.key)).catch(
          () => null,
        );
        out[spec.key] = info
          ? {
              isSet: true,
              sizeBytes: info.size,
              updatedAt: info.mtime.toISOString(),
            }
          : { isSet: false };
      } else if (spec.type === "secret") {
        out[spec.key] = { isSet: typeof stored[spec.key] === "string" };
      } else {
        out[spec.key] = (stored[spec.key] ?? spec.default ?? null) as
          | string
          | number
          | boolean
          | null;
      }
    }
    return out;
  }

  /**
   * Applies changes: `null` clears a value, a missing key keeps it. A file
   * setting takes `{ content: string }` (text such as `cookies.txt`).
   */
  async update(
    id: string,
    specs: PluginSettingSpec[],
    changes: Record<string, unknown>,
  ) {
    const stored = this.read(id);
    const writes: { key: string; content: string | null }[] = [];
    for (const [key, value] of Object.entries(changes)) {
      const spec = specs.find((item) => item.key === key);
      if (!spec) throw invalidInput(`Unknown setting ${key}`);
      if (spec.type === "file") {
        if (value === null) {
          writes.push({ key, content: null });
          continue;
        }
        const content = (value as { content?: unknown })?.content;
        if (typeof content !== "string")
          throw invalidInput(`${key} needs { content }`);
        if (Buffer.byteLength(content) > spec.maxBytes)
          throw invalidInput(`${key} is larger than ${spec.maxBytes} bytes`);
        writes.push({ key, content });
        continue;
      }
      if (value === null) {
        delete stored[key];
        continue;
      }
      stored[key] = checkValue(spec, value);
    }

    await mkdir(this.root, { recursive: true });
    await writeAtomic(
      this.#valuesFile(id),
      `${JSON.stringify(stored, null, 2)}\n`,
    );
    if (writes.length > 0) {
      await mkdir(this.#filesDir(id), { recursive: true, mode: 0o700 });
      for (const { key, content } of writes) {
        const file = path.join(this.#filesDir(id), key);
        if (content === null) await rm(file, { force: true });
        else await writeAtomic(file, content);
      }
    }
  }

  async remove(id: string) {
    await rm(this.#valuesFile(id), { force: true });
    await rm(this.#filesDir(id), { recursive: true, force: true });
  }
}

function checkValue(spec: PluginSettingSpec, value: unknown) {
  switch (spec.type) {
    case "boolean":
      if (typeof value !== "boolean")
        throw invalidInput(`${spec.key} must be true or false`);
      return value;
    case "number":
      if (typeof value !== "number" || !Number.isFinite(value))
        throw invalidInput(`${spec.key} must be a number`);
      return value;
    case "select":
      if (typeof value !== "string" || !spec.options.includes(value))
        throw invalidInput(
          `${spec.key} must be one of ${spec.options.join(", ")}`,
        );
      return value;
    default:
      if (typeof value !== "string")
        throw invalidInput(`${spec.key} must be text`);
      if (value.length > 64 * 1024)
        throw invalidInput(`${spec.key} is too long`);
      return value;
  }
}

async function writeAtomic(file: string, content: string) {
  const temporary = `${file}.${randomToken(6)}.tmp`;
  await writeFile(temporary, content, { mode: 0o600 });
  await chmod(temporary, 0o600).catch(() => {});
  await rename(temporary, file);
}
