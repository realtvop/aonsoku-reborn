import { chmod, mkdir, rename, rm, stat } from "node:fs/promises";
import path from "node:path";
import type { Config } from "../config";
import { ApiError, conflict, errorMessage, invalidInput } from "../http/errors";
import { logger } from "../log";
import { readPluginDir } from "../providers/plugin";
import type { PluginRecord, ProviderRegistry } from "../providers/registry";
import { randomToken } from "../util/ids";
import { isInside } from "../util/paths";

const log = logger("plugins");

export const MAX_ARCHIVE_BYTES = 100 * 1024 * 1024;
const MAX_FILES = 5000;
const MAX_UNPACKED_BYTES = 256 * 1024 * 1024;

/**
 * Archive entry names that are safe to write below the staging folder:
 * relative, no `..`, no backslashes or NUL. Returns the normalized name, or
 * null for a folder entry. Throws on anything else.
 */
export function safeEntryName(raw: string): string | null {
  if (raw.includes("\0") || raw.includes("\\")) {
    throw invalidInput(`Unsafe path in archive: ${JSON.stringify(raw)}`);
  }
  const name = raw.replace(/^(\.\/)+/, "");
  if (name === "" || name.endsWith("/")) return null;
  if (path.posix.isAbsolute(name) || /^[a-zA-Z]:/.test(name)) {
    throw invalidInput(`Absolute path in archive: ${JSON.stringify(raw)}`);
  }
  const parts = name.split("/");
  if (parts.some((part) => part === ".." || part === "")) {
    throw invalidInput(`Unsafe path in archive: ${JSON.stringify(raw)}`);
  }
  return parts.filter((part) => part !== ".").join("/");
}

/**
 * Where `plugin.json` sits: at the archive root, or inside its single
 * top-level folder (`my-plugin/plugin.json`).
 */
export function pluginRoot(names: string[]): string {
  if (names.includes("plugin.json")) return "";
  const tops = new Set(names.map((name) => name.split("/")[0]));
  if (tops.size === 1) {
    const [top] = tops;
    if (names.includes(`${top}/plugin.json`)) return `${top}/`;
  }
  throw invalidInput("The archive has no plugin.json at its root");
}

/** Runs install, update and removal one at a time. */
let queue: Promise<unknown> = Promise.resolve();
function exclusive<T>(task: () => Promise<T>): Promise<T> {
  const next = queue.then(task, task);
  queue = next.catch(() => {});
  return next;
}

/**
 * Installs a plugin from a `.tar.gz` (or `.tar`). The archive is unpacked
 * by Bun (links are not extracted) into a hidden staging folder inside
 * `${DATA_DIR}/plugins`, checked, then renamed into place, so a failed
 * install never leaves half a plugin behind. `replace` updates an installed
 * plugin with the same id; a bundled plugin with that id is overridden.
 */
export function installPlugin(
  config: Config,
  registry: ProviderRegistry,
  bytes: Uint8Array,
  options: { replace: boolean },
): Promise<PluginRecord> {
  return exclusive(async () => {
    if (!config.providers.allowPluginInstall) {
      throw new ApiError(
        403,
        "FORBIDDEN",
        "Installing plugins is turned off on this server (ALLOW_PLUGIN_INSTALL)",
      );
    }
    if (bytes.byteLength === 0) throw invalidInput("The archive is empty");
    if (bytes.byteLength > MAX_ARCHIVE_BYTES) {
      throw invalidInput("The archive is larger than 100 MB");
    }
    let files: Map<string, Blob>;
    try {
      files = await new Bun.Archive(bytes).files();
    } catch (error) {
      throw invalidInput(
        `Not a .tar.gz or .tar archive (${errorMessage(error)})`,
      );
    }
    const entries: { name: string; blob: Blob }[] = [];
    let total = 0;
    for (const [raw, blob] of files) {
      const name = safeEntryName(raw);
      if (name === null) continue;
      total += blob.size;
      entries.push({ name, blob });
    }
    if (entries.length > MAX_FILES)
      throw invalidInput("The archive has too many files");
    if (total > MAX_UNPACKED_BYTES)
      throw invalidInput("The archive unpacks to more than 256 MB");
    const root = pluginRoot(entries.map((entry) => entry.name));

    const staging = path.join(config.pluginsDir, `.install-${randomToken(8)}`);
    await mkdir(staging, { recursive: true });
    try {
      for (const entry of entries) {
        if (!entry.name.startsWith(root)) continue;
        const target = path.join(staging, entry.name.slice(root.length));
        if (!isInside(staging, target)) {
          throw invalidInput(`Unsafe path in archive: ${entry.name}`);
        }
        await mkdir(path.dirname(target), { recursive: true });
        await Bun.write(target, entry.blob);
      }
      const manifest = await readPluginDir(staging).catch((error) => {
        throw invalidInput(`plugin.json: ${errorMessage(error)}`);
      });
      await markExecutable(staging, manifest.command[0]);

      const existing = registry
        .plugins()
        .find((record) => record.manifest.id === manifest.id);
      if (existing?.source === "installed" && !options.replace) {
        throw conflict(`Plugin ${manifest.id} is already installed`, {
          id: manifest.id,
          installedVersion: existing.manifest.version,
        });
      }
      let previous: string | null = null;
      if (existing?.source === "installed") {
        if (!isInside(config.pluginsDir, existing.dir)) {
          throw conflict(
            `Plugin ${manifest.id} lives outside the plugins folder`,
          );
        }
        previous = path.join(config.pluginsDir, `.old-${randomToken(8)}`);
        await rename(existing.dir, previous);
      }
      const destination = path.join(config.pluginsDir, manifest.id);
      if (await stat(destination).catch(() => null)) {
        if (previous) await rename(previous, existing?.dir ?? destination);
        throw conflict(`The folder plugins/${manifest.id} already exists`);
      }
      await rename(staging, destination);
      if (previous) await rm(previous, { recursive: true, force: true });
      log.info(
        `installed plugin ${manifest.id}${manifest.version ? ` ${manifest.version}` : ""}`,
      );
      await registry.reloadPlugins();
      return registry.plugin(manifest.id);
    } finally {
      await rm(staging, { recursive: true, force: true });
    }
  });
}

/** `./run.sh`-style commands lose their mode in transit; restore it. */
async function markExecutable(dir: string, command: string) {
  if (path.isAbsolute(command) || !command.includes("/")) return;
  const file = path.resolve(dir, command);
  if (!isInside(dir, file)) return;
  if ((await stat(file).catch(() => null))?.isFile()) {
    await chmod(file, 0o755);
  }
}

/**
 * Removes an installed plugin with its settings and data. Bundled plugins
 * can only be disabled. When the removed plugin overrode a bundled one,
 * the bundled plugin comes back and keeps the shared settings.
 */
export function removePlugin(
  config: Config,
  registry: ProviderRegistry,
  id: string,
) {
  return exclusive(async () => {
    const record = registry.plugin(id);
    if (record.source !== "installed") {
      throw invalidInput("Bundled plugins can be turned off but not removed");
    }
    if (!isInside(config.pluginsDir, record.dir)) {
      throw conflict(`Plugin ${id} lives outside the plugins folder`);
    }
    record.provider?.dispose();
    const trash = path.join(config.pluginsDir, `.removed-${randomToken(8)}`);
    await rename(record.dir, trash);
    await rm(trash, { recursive: true, force: true });
    if (!record.overridesBundled) {
      await registry.settings.remove(id);
      await rm(path.join(config.pluginDataDir, id), {
        recursive: true,
        force: true,
      });
    }
    log.info(`removed plugin ${id}`);
    await registry.reloadPlugins();
  });
}
