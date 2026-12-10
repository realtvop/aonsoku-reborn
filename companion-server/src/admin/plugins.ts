import { existsSync } from "node:fs";
import {
  chmod,
  mkdir,
  open,
  readdir,
  readFile,
  rename,
  rm,
  stat,
} from "node:fs/promises";
import path from "node:path";
import type { Config } from "../config";
import { ApiError, conflict, errorMessage, invalidInput } from "../http/errors";
import { logger } from "../log";
import type { PluginManifest } from "../providers/plugin";
import { incompatibility, readPluginDir } from "../providers/plugin";
import { PluginSettingsStore } from "../providers/plugin-settings";
import type {
  PluginCandidate,
  PluginRecord,
  ProviderRegistry,
} from "../providers/registry";
import {
  isSemver,
  type UpdateKind,
  updateKind,
  versionFromTag,
} from "../providers/semver";
import { type Provenance, ProvenanceStore } from "../providers/sources";
import { nowIso, randomToken } from "../util/ids";
import { isInside } from "../util/paths";
import {
  checksumSource,
  compareReleases,
  expectedFromFile,
  type GitHubClient,
  type GitHubRelease,
  parseRepo,
  type RepoRef,
  repoSlug,
  selectArchive,
  selectRelease,
} from "./github";

const log = logger("plugins");

export const MAX_ARCHIVE_BYTES = 100 * 1024 * 1024;
const MAX_FILES = 5000;
const MAX_UNPACKED_BYTES = 256 * 1024 * 1024;
/** Replaced versions kept per plugin for rollback. */
export const KEEP_VERSIONS = 2;
const MAX_NOTES = 20_000;
const UPDATE_INTERVAL_MS = 6 * 60 * 60_000;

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

/** A relative folder inside an archive (`packages/my-plugin`), or null. */
export function normalizeSubdir(raw: unknown): string | null {
  if (raw === undefined || raw === null || raw === "") return null;
  if (typeof raw !== "string") throw invalidInput("subdir must be a path");
  const trimmed = raw.trim().replace(/^\/+|\/+$/g, "");
  if (!trimmed) return null;
  const name = safeEntryName(`${trimmed}/x`);
  if (!name) throw invalidInput("subdir must be a relative folder");
  return name.slice(0, -2);
}

/**
 * Where `plugin.json` sits: at the archive root, or inside its single
 * top-level folder (`my-plugin/plugin.json`, as GitHub's source tarballs
 * have), optionally below `subdir` for monorepos.
 */
export function pluginRoot(names: string[], subdir: string | null = null) {
  const sub = subdir ? `${subdir}/` : "";
  if (names.includes(`${sub}plugin.json`)) return sub;
  const tops = new Set(names.map((name) => name.split("/")[0]));
  if (tops.size === 1) {
    const [top] = tops;
    if (names.includes(`${top}/${sub}plugin.json`)) return `${top}/${sub}`;
  }
  throw invalidInput(
    subdir
      ? `The archive has no plugin.json in ${subdir}/`
      : "The archive has no plugin.json at its root",
  );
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

/** Why a plugin linked in from another folder is not replaced or removed. */
function linkedMessage(id: string) {
  return `Plugin ${id} is linked from a folder outside plugins/; change or remove the link by hand`;
}

function versionDirName(version: string | null) {
  if (!version) return `unversioned-${Date.now()}`;
  return version.replace(/[^0-9A-Za-z._+-]/g, "_").slice(0, 100);
}

/**
 * A folder name in `dir` that nothing uses yet, so keeping a version
 * never deletes another one before the change is done.
 */
function freeName(dir: string, name: string, taken: string | null) {
  let candidate = name;
  while (
    candidate === taken ||
    existsSync(path.join(dir, candidate)) ||
    existsSync(path.join(dir, `${candidate}.json`))
  ) {
    candidate = `${name}~${randomToken(4)}`;
  }
  return candidate;
}

/**
 * Writes a file through a temporary one that is flushed to disk before it
 * takes the name, so a reader finds the old text or the new, never half.
 */
async function writeDurable(file: string, text: string) {
  const temporary = `${file}.${randomToken(6)}.tmp`;
  try {
    const handle = await open(temporary, "w", 0o600);
    try {
      await handle.writeFile(text);
      await handle.sync();
    } finally {
      await handle.close();
    }
    await rename(temporary, file);
  } catch (error) {
    await rm(temporary, { force: true });
    throw error;
  }
}

/** A replaced version kept in `${DATA_DIR}/plugin-versions/<id>/`. */
export interface SavedVersion {
  /** Folder name below `plugin-versions/<id>/`. */
  dir: string;
  version: string | null;
  savedAt: string;
  provenance: Provenance | null;
}

export interface UpdateInfo {
  /** The newest release's version (its tag without a leading `v`). */
  latest: string;
  tag: string;
  name: string | null;
  publishedAt: string | null;
  notes: string | null;
  url: string;
  prerelease: boolean;
  /** How far it is from the installed version, when both are semver. */
  kind: UpdateKind | null;
}

interface UpdateState {
  update: UpdateInfo | null;
  checkedAt: string;
  error: string | null;
}

export interface InstallResult {
  record: PluginRecord;
  warnings: string[];
}

export interface ReleaseView {
  tag: string;
  version: string;
  name: string | null;
  publishedAt: string | null;
  prerelease: boolean;
  notes: string | null;
  url: string;
  installed: boolean;
  /** `asset` for a packaged `.tar.gz`, `source` for GitHub's tarball. */
  archive: "asset" | "source";
}

const notes = (body: string | null) =>
  body
    ? body.length > MAX_NOTES
      ? `${body.slice(0, MAX_NOTES)}…`
      : body
    : null;

// --- Change journal ----------------------------------------------------

/**
 * An install, update or rollback in progress. Undoing it puts back the
 * folder that was active, the versions kept for rollback and the
 * plugin's `plugin-sources.json` entry as they were before it began.
 */
interface SwapJournal {
  version: 1;
  op: "swap";
  id: string;
  startedAt: string;
  /** Hidden folder in `plugins/` holding the new version until it moves in. */
  staging: string;
  /** Its place in `plugins/` (the id). */
  destination: string;
  /** The installed folder it replaces, in `plugins/`. */
  original: string | null;
  /** Where that folder is kept for rollback, in `plugin-versions/<id>/`. */
  saved: SavedVersion | null;
  /** A rollback: the kept version being brought back, returned on undo. */
  restore: SavedVersion | null;
  /** The plugin's `plugin-sources.json` entry before and after. */
  before: Provenance | null;
  after: Provenance;
}

/** A removal in progress; once its folder has moved away it is finished. */
interface RemoveJournal {
  version: 1;
  op: "remove";
  id: string;
  startedAt: string;
  /** The plugin's folder in `plugins/`, and the hidden one it moves to. */
  original: string;
  trash: string;
  /** Settings and data go too (not when a bundled plugin takes over). */
  purge: boolean;
}

type Journal = SwapJournal | RemoveJournal;

const PLUGIN_ID = /^[a-z0-9][a-z0-9-]{0,63}$/;
/** Hidden folders and files the plugin changes leave in `plugins/`. */
const SCRATCH = /^\.(install|download|removed)-/;

const isName = (value: unknown): value is string =>
  typeof value === "string" &&
  value !== "" &&
  value !== "." &&
  value !== ".." &&
  !/[/\\\0]/.test(value);

function isSaved(value: unknown): value is SavedVersion {
  const saved = value as SavedVersion | null;
  return (
    !!saved &&
    typeof saved === "object" &&
    isName(saved.dir) &&
    (saved.version === null || typeof saved.version === "string") &&
    typeof saved.savedAt === "string"
  );
}

/** Checks a journal read back from disk; null when it cannot be trusted. */
function parseJournal(raw: unknown, id: string): Journal | null {
  const value = raw as Record<string, unknown> | null;
  if (!value || typeof value !== "object" || value.id !== id) return null;
  const savedOrNull = (item: unknown) => item === null || isSaved(item);
  if (value.op === "swap") {
    if (
      !isName(value.staging) ||
      value.destination !== id ||
      !(value.original === null || isName(value.original)) ||
      !savedOrNull(value.saved) ||
      !savedOrNull(value.restore) ||
      !value.after ||
      typeof value.after !== "object"
    ) {
      return null;
    }
    return value as unknown as SwapJournal;
  }
  if (value.op === "remove") {
    if (!isName(value.original) || !isName(value.trash)) return null;
    return value as unknown as RemoveJournal;
  }
  return null;
}

/**
 * `${DATA_DIR}/plugin-journal/<id>.json`: written (and flushed) before an
 * install, update, rollback or removal moves anything, and removed once
 * the change is complete. When a step fails, or the server stops half-way,
 * `resolve` brings the plugin back to a consistent state: a swap is undone
 * (the folder that was active, its kept versions and its source record as
 * before), a removal whose folder already moved away is finished.
 */
export class PluginJournal {
  constructor(
    private readonly config: Config,
    private readonly sources: ProvenanceStore,
    private readonly settings: PluginSettingsStore,
  ) {}

  get dir() {
    return path.join(this.config.dataDir, "plugin-journal");
  }

  #file(id: string) {
    return path.join(this.dir, `${id}.json`);
  }

  async write(journal: Journal) {
    await mkdir(this.dir, { recursive: true });
    await writeDurable(
      this.#file(journal.id),
      `${JSON.stringify(journal, null, 2)}\n`,
    );
  }

  async clear(id: string) {
    await rm(this.#file(id), { force: true });
  }

  /**
   * The change to `id` that has not finished, if any. A journal that does
   * not parse is set aside (it cannot say what to undo) and logged.
   */
  async read(id: string): Promise<Journal | null> {
    let text: string;
    try {
      text = await readFile(this.#file(id), "utf8");
    } catch (error) {
      if ((error as NodeJS.ErrnoException).code === "ENOENT") return null;
      throw error;
    }
    let journal: Journal | null = null;
    try {
      journal = parseJournal(JSON.parse(text), id);
    } catch {
      // Handled below.
    }
    if (!journal) {
      const aside = `${this.#file(id)}.damaged-${Date.now()}`;
      await rename(this.#file(id), aside);
      log.error(`${id}: unreadable change journal moved to ${aside}`);
    }
    return journal;
  }

  async ids(): Promise<string[]> {
    const names = await readdir(this.dir).catch(() => [] as string[]);
    return names.flatMap((name) => {
      const id = /^(.+)\.json$/.exec(name)?.[1];
      return id && PLUGIN_ID.test(id) ? [id] : [];
    });
  }

  /** Undoes a swap or finishes a removal, then forgets the journal. */
  async resolve(journal: Journal) {
    if (journal.op === "swap") await this.#undoSwap(journal);
    else await this.#finishRemove(journal);
    await this.clear(journal.id);
  }

  /**
   * Every step checks what is on disk, so running it again after it
   * stopped half-way (or after a step of the swap never ran) is safe.
   */
  async #undoSwap(journal: SwapJournal) {
    const plugins = this.config.pluginsDir;
    const versions = path.join(this.config.pluginVersionsDir, journal.id);
    const staging = path.join(plugins, journal.staging);
    const destination = path.join(plugins, journal.destination);
    const original = journal.original
      ? path.join(plugins, journal.original)
      : null;
    const saved = journal.saved ? path.join(versions, journal.saved.dir) : null;
    const restore = journal.restore
      ? path.join(versions, journal.restore.dir)
      : null;

    // The new version: still staged, or in place once the replaced folder
    // moved away (or when there was none at that path).
    const oldMoved = saved !== null && existsSync(saved);
    const newAt = existsSync(staging)
      ? staging
      : existsSync(destination) && (original !== destination || oldMoved)
        ? destination
        : null;
    if (newAt) {
      if (restore && !existsSync(restore)) {
        await mkdir(versions, { recursive: true });
        await rename(newAt, restore);
      } else {
        await this.#discard(newAt);
      }
    }
    if (restore && journal.restore && existsSync(restore)) {
      await writeDurable(
        `${restore}.json`,
        `${JSON.stringify(journal.restore, null, 2)}\n`,
      );
    }
    // The replaced version back where it was.
    if (saved && original && existsSync(saved)) {
      await rename(saved, original);
    }
    if (saved) await rm(`${saved}.json`, { force: true });
    await this.sources.set(journal.id, journal.before);
  }

  async #finishRemove(journal: RemoveJournal) {
    const original = path.join(this.config.pluginsDir, journal.original);
    const trash = path.join(this.config.pluginsDir, journal.trash);
    // The folder never moved: nothing was removed yet.
    if (existsSync(original) && !existsSync(trash)) return;
    await rm(trash, { recursive: true, force: true });
    await rm(path.join(this.config.pluginVersionsDir, journal.id), {
      recursive: true,
      force: true,
    });
    await this.sources.set(journal.id, null);
    if (journal.purge) {
      await this.settings.remove(journal.id);
      await rm(path.join(this.config.pluginDataDir, journal.id), {
        recursive: true,
        force: true,
      });
    }
  }

  async #discard(dir: string) {
    const trash = path.join(
      this.config.pluginsDir,
      `.removed-${randomToken(8)}`,
    );
    await rename(dir, trash);
    await rm(trash, { recursive: true, force: true });
  }

  /**
   * At startup, once the journals are resolved: staging folders, downloads
   * and removed folders a stopped change left in `plugins/`, except those a
   * journal that could not be resolved yet still needs.
   */
  async sweep(keep: Set<string>) {
    const names = await readdir(this.config.pluginsDir).catch(
      () => [] as string[],
    );
    for (const name of names) {
      if (!SCRATCH.test(name) || keep.has(name)) continue;
      await rm(path.join(this.config.pluginsDir, name), {
        recursive: true,
        force: true,
      }).catch((error) =>
        log.warn(`cannot remove plugins/${name}: ${errorMessage(error)}`),
      );
    }
  }
}

/**
 * At startup, before the plugins load: undoes installs, updates and
 * rollbacks the last run did not finish, finishes its removals, and clears
 * what they left in `plugins/`. Never throws: a change that cannot be
 * resolved yet is logged and tried again at the next change or start.
 */
export async function recoverPluginChanges(config: Config) {
  const journal = new PluginJournal(
    config,
    new ProvenanceStore(path.join(config.dataDir, "plugin-sources.json")),
    new PluginSettingsStore(config.pluginSettingsDir),
  );
  const keep = new Set<string>();
  for (const id of await journal.ids()) {
    let pending: Journal | null = null;
    try {
      pending = await journal.read(id);
      if (!pending) continue;
      await journal.resolve(pending);
      log.warn(
        pending.op === "swap"
          ? `${id}: undid an install, update or rollback that did not finish`
          : `${id}: finished a removal that did not finish`,
      );
    } catch (error) {
      if (pending?.op === "swap") keep.add(pending.staging);
      if (pending?.op === "remove") keep.add(pending.trash);
      log.error(
        `${id}: cannot resolve an unfinished plugin change yet (${errorMessage(error)})`,
      );
    }
  }
  await journal.sweep(keep);
}

/**
 * Installs, updates, rolls back and removes plugins. Every change runs
 * through the registry's lock and is written to the change journal before
 * anything moves. A new version is unpacked and checked in a staging
 * folder first, swapped in, and started next to the running version; it
 * only becomes current once it answers. If it does not start, a step
 * fails or the server stops, the journal puts the previous version, its
 * kept versions and its source record back.
 */
export class PluginManager {
  readonly #updates = new Map<string, UpdateState>();
  readonly #journal: PluginJournal;
  #lastCheck: string | null = null;
  #timer: ReturnType<typeof setTimeout> | null = null;
  #checking: Promise<void> | null = null;
  #closing = false;

  constructor(
    private readonly config: Config,
    private readonly registry: ProviderRegistry,
    private readonly github: GitHubClient,
    private readonly options: {
      /** Called between the steps of a swap (tests fail or stop one). */
      onStep?: (step: string) => void | Promise<void>;
    } = {},
  ) {
    this.#journal = new PluginJournal(
      config,
      registry.sources,
      registry.settings,
    );
  }

  get installAllowed() {
    return this.config.providers.allowPluginInstall;
  }

  #assertInstallAllowed() {
    if (!this.installAllowed) {
      throw new ApiError(
        403,
        "INSTALL_DISABLED",
        "Installing plugins is turned off on this server (ALLOW_PLUGIN_INSTALL)",
      );
    }
  }

  // --- Busy plugins and unfinished changes --------------------------------

  /** What an update would interrupt. */
  busy(id: string) {
    return this.registry.busy(id);
  }

  async #step(name: string) {
    if (this.#closing) {
      throw new ApiError(
        503,
        "SHUTTING_DOWN",
        "The server is shutting down; try again in a moment",
      );
    }
    await this.options.onStep?.(name);
  }

  /**
   * Resolves an earlier change to `id` that did not finish (a failed undo)
   * before the next one starts. Callers hold the lock.
   */
  async #recover(id: string) {
    const journal = await this.#journal.read(id);
    if (!journal) return;
    try {
      await this.#journal.resolve(journal);
    } catch (error) {
      throw new ApiError(
        500,
        "INTERNAL",
        `An earlier change to ${id} did not finish and cannot be undone yet (${errorMessage(error)})`,
      );
    }
    log.warn(`${id}: resolved an earlier change that did not finish`);
    await this.registry.sync();
  }

  /** Undoes a swap; a failed undo stays in the journal for the next try. */
  async #undo(journal: SwapJournal) {
    try {
      await this.#journal.resolve(journal);
    } catch (error) {
      log.error(
        `could not undo the change to ${journal.id} (${errorMessage(error)}); it is undone before the next change or at the next start`,
      );
    }
  }

  // --- Staging -----------------------------------------------------------

  /**
   * Unpacks an archive (Bun does not extract links) into a hidden staging
   * folder in `${DATA_DIR}/plugins` and checks its manifest. The caller
   * removes the folder.
   */
  async #stage(
    bytes: Uint8Array,
    subdir: string | null,
  ): Promise<{ staging: string; manifest: PluginManifest }> {
    if (bytes.byteLength === 0) throw invalidInput("The archive is empty");
    if (bytes.byteLength > MAX_ARCHIVE_BYTES) {
      throw new ApiError(
        413,
        "PAYLOAD_TOO_LARGE",
        "The archive is larger than 100 MB",
      );
    }
    let files: Map<string, Blob>;
    try {
      files = await new Bun.Archive(bytes).files();
    } catch (error) {
      throw invalidInput(
        `Not a .tar.gz or .tar archive (${errorMessage(error)})`,
      );
    }
    const all: { name: string; blob: Blob }[] = [];
    for (const [raw, blob] of files) {
      const name = safeEntryName(raw);
      if (name !== null) all.push({ name, blob });
    }
    const root = pluginRoot(
      all.map((entry) => entry.name),
      subdir,
    );
    const entries = all.filter((entry) => entry.name.startsWith(root));
    if (entries.length > MAX_FILES)
      throw invalidInput("The plugin has more than 5000 files");
    const total = entries.reduce((sum, entry) => sum + entry.blob.size, 0);
    if (total > MAX_UNPACKED_BYTES)
      throw invalidInput("The plugin unpacks to more than 256 MB");

    const staging = path.join(
      this.config.pluginsDir,
      `.install-${randomToken(8)}`,
    );
    await mkdir(staging, { recursive: true });
    try {
      for (const entry of entries) {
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
      const reason = incompatibility(manifest);
      if (reason) {
        throw new ApiError(422, "INCOMPATIBLE_PLUGIN", reason, {
          engines: manifest.engines,
          protocolVersion: manifest.protocolVersion,
        });
      }
      await markExecutable(staging, manifest.command[0]);
      return { staging, manifest };
    } catch (error) {
      await rm(staging, { recursive: true, force: true });
      throw error;
    }
  }

  // --- Saved versions ----------------------------------------------------

  #versionsDir(id: string) {
    return path.join(this.config.pluginVersionsDir, id);
  }

  async savedVersions(id: string): Promise<SavedVersion[]> {
    const dir = this.#versionsDir(id);
    const names = await readdir(dir, { withFileTypes: true }).catch(() => []);
    const out: SavedVersion[] = [];
    for (const entry of names) {
      if (!entry.isDirectory()) continue;
      let meta: Partial<SavedVersion> = {};
      try {
        meta = JSON.parse(
          await readFile(path.join(dir, `${entry.name}.json`), "utf8"),
        );
      } catch {
        // A folder without its note still rolls back.
      }
      const savedAt =
        typeof meta.savedAt === "string"
          ? meta.savedAt
          : (await stat(path.join(dir, entry.name))).mtime.toISOString();
      out.push({
        dir: entry.name,
        version: typeof meta.version === "string" ? meta.version : null,
        savedAt,
        provenance: meta.provenance ?? null,
      });
    }
    return out.sort((a, b) => b.savedAt.localeCompare(a.savedAt));
  }

  /**
   * Keeps the newest `KEEP_VERSIONS` versions, one per version number (a
   * rollback by version only ever reaches the newest copy).
   */
  async #prune(id: string) {
    const kept = new Set<string>();
    for (const saved of await this.savedVersions(id)) {
      const key = saved.version ?? `\0${saved.dir}`;
      if (kept.size < KEEP_VERSIONS && !kept.has(key)) {
        kept.add(key);
        continue;
      }
      const dir = path.join(this.#versionsDir(id), saved.dir);
      await rm(dir, { recursive: true, force: true });
      await rm(`${dir}.json`, { force: true });
    }
  }

  // --- Swapping ----------------------------------------------------------

  /**
   * Replaces (or adds) a plugin with a new version: a staged folder, or a
   * kept version for a rollback. The change is journaled first; the
   * replaced folder is kept for rollback, the new one moves in and starts
   * next to the running version, and only becomes current once it answers.
   * If it does not start while a previous version runs, if a step fails or
   * the server stops, everything is put back. Callers hold the lock.
   */
  async #swapIn(
    from: { staging: string } | { restore: SavedVersion },
    manifest: PluginManifest,
    provenance: Provenance,
    options: { force: boolean },
  ): Promise<InstallResult> {
    const id = manifest.id;
    await this.#recover(id);
    const existing = this.registry.find(id);
    const replaced = existing?.location === "installed" ? existing : null;
    if (
      replaced &&
      (replaced.linked || !isInside(this.config.pluginsDir, replaced.dir))
    ) {
      throw conflict(linkedMessage(id));
    }
    const destination = path.join(this.config.pluginsDir, id);
    if (existsSync(destination) && replaced?.dir !== destination) {
      throw conflict(`The folder plugins/${id} already exists`);
    }
    if (existing?.provider) await this.registry.quiesce(id, options.force);

    const versions = this.#versionsDir(id);
    const restore = "restore" in from ? from.restore : null;
    const staging =
      "staging" in from
        ? from.staging
        : path.join(this.config.pluginsDir, `.install-${randomToken(8)}`);
    const saved: SavedVersion | null = replaced
      ? {
          dir: freeName(
            versions,
            versionDirName(replaced.manifest.version),
            restore?.dir ?? null,
          ),
          version: replaced.manifest.version,
          savedAt: nowIso(),
          provenance: replaced.provenance,
        }
      : null;
    const journal: SwapJournal = {
      version: 1,
      op: "swap",
      id,
      startedAt: nowIso(),
      staging: path.basename(staging),
      destination: id,
      original: replaced ? path.basename(replaced.dir) : null,
      saved,
      restore,
      before: this.registry.sources.get(id),
      after: provenance,
    };
    await this.#journal.write(journal);

    let candidate: PluginCandidate | null = null;
    try {
      if (restore) {
        const kept = path.join(versions, restore.dir);
        await rename(kept, staging);
        await rm(`${kept}.json`, { force: true });
      }
      await this.#step("staged");
      if (replaced && saved) {
        const target = path.join(versions, saved.dir);
        await mkdir(versions, { recursive: true });
        await rename(replaced.dir, target);
        await writeDurable(
          `${target}.json`,
          `${JSON.stringify(saved, null, 2)}\n`,
        );
      }
      await this.#step("saved");
      await rename(staging, destination);
      await this.#step("moved");
      await this.registry.sources.set(id, provenance);
      await this.#step("recorded");
      candidate = await this.registry.prepare(id);
      await this.#step("started");
      if (candidate.failure && existing?.provider) {
        // The new version does not start: the one that runs stays.
        throw new ApiError(
          502,
          "UPSTREAM_ERROR",
          `${manifest.name} ${manifest.version ?? ""} did not start (${candidate.failure}); ${existing.manifest.version ?? "the previous version"} is still running`,
          { reason: "START_FAILED" },
        );
      }
      await this.#journal.clear(id);
    } catch (error) {
      if (candidate) this.registry.discard(candidate);
      if (candidate?.failure) {
        log.warn(
          `${id} ${manifest.version ?? ""} did not start: ${candidate.failure}`,
        );
      }
      await this.#undo(journal);
      throw error;
    }

    const warnings: string[] = [];
    if (candidate.failure) {
      warnings.push(`${manifest.name} did not start: ${candidate.failure}`);
    }
    await this.registry.activate(candidate, { force: options.force });
    if (saved) {
      await this.#prune(id).catch((error) =>
        log.warn(`${id}: cannot prune kept versions: ${errorMessage(error)}`),
      );
    }
    log.info(
      `installed plugin ${id}${manifest.version ? ` ${manifest.version}` : ""} (${provenance.source})`,
    );
    return { record: this.registry.plugin(id), warnings };
  }

  // --- Install -----------------------------------------------------------

  /** `POST /v1/admin/plugins`: a `.tar.gz` (or `.tar`) upload. */
  installArchive(
    bytes: Uint8Array,
    options: { replace: boolean; force?: boolean },
  ): Promise<InstallResult> {
    return this.registry.exclusive(async () => {
      this.#assertInstallAllowed();
      const sha256 = new Bun.CryptoHasher("sha256").update(bytes).digest("hex");
      const { staging, manifest } = await this.#stage(bytes, null);
      try {
        await this.#recover(manifest.id);
        const existing = this.registry.find(manifest.id);
        if (existing?.location === "installed" && !options.replace) {
          throw conflict(`Plugin ${manifest.id} is already installed`, {
            id: manifest.id,
            installedVersion: existing.manifest.version,
          });
        }
        this.registry.checkDownloads(manifest.id, options.force === true);
        return await this.#swapIn(
          { staging },
          manifest,
          {
            source: "upload",
            version: manifest.version,
            sha256,
            installedAt: nowIso(),
            pinned: existing?.pinned === true,
          },
          { force: options.force === true },
        );
      } finally {
        await rm(staging, { recursive: true, force: true });
      }
    });
  }

  /** `POST /v1/admin/plugins/github`. */
  installFromGitHub(request: {
    repo: string;
    version?: string | null;
    prerelease?: boolean;
    subdir?: string | null;
    replace?: boolean;
    force?: boolean;
  }): Promise<InstallResult> {
    const repo = parseRepo(request.repo);
    if (!repo) {
      throw invalidInput(
        "Enter a GitHub repository as owner/name or https://github.com/owner/name",
      );
    }
    return this.registry.exclusive(() =>
      this.#installRelease(repo, {
        version: request.version ?? repo.tag,
        prerelease: request.prerelease === true,
        subdir: normalizeSubdir(request.subdir),
        replace: request.replace === true,
        force: request.force === true,
        expectId: null,
        pinned: null,
      }),
    );
  }

  async #installRelease(
    repo: RepoRef,
    options: {
      version: string | null | undefined;
      prerelease: boolean;
      subdir: string | null;
      replace: boolean;
      force: boolean;
      /** For updates: the plugin the archive must contain. */
      expectId: string | null;
      pinned: boolean | null;
    },
  ): Promise<InstallResult> {
    this.#assertInstallAllowed();
    if (options.expectId) {
      this.registry.checkDownloads(options.expectId, options.force);
    }
    const slug = repoSlug(repo);
    const pick = async (refresh: boolean) =>
      selectRelease(
        await this.github.releases(repo, { refresh }),
        { version: options.version, prerelease: options.prerelease },
        slug,
      );
    // A release published since the list was cached is not "missing".
    const release = await pick(false).catch((error) => {
      if (error instanceof ApiError && error.status === 404) return pick(true);
      throw error;
    });
    const archive = selectArchive(release, options.expectId ?? repo.name);
    const download = path.join(
      this.config.pluginsDir,
      `.download-${randomToken(8)}.tar.gz`,
    );
    const warnings: string[] = [];
    try {
      let sha256: string;
      if (archive.kind === "asset") {
        const { asset } = archive;
        const url =
          this.github.hasToken && asset.url
            ? asset.url
            : asset.browser_download_url;
        ({ sha256 } = await this.github.download(url, download, {
          maxBytes: MAX_ARCHIVE_BYTES,
          slug,
        }));
        const source = checksumSource(release, asset);
        let expected: string | null = null;
        if (source?.kind === "digest") expected = source.sha256;
        else if (source?.kind === "file") {
          const text = await this.github.text(
            this.github.hasToken && source.asset.url
              ? source.asset.url
              : source.asset.browser_download_url,
            slug,
          );
          expected = expectedFromFile(text, source.name, source.single);
          if (!expected) {
            throw new ApiError(
              422,
              "INTEGRITY_MISMATCH",
              `${source.asset.name} has no checksum for ${asset.name}`,
            );
          }
        } else {
          warnings.push(
            `${asset.name} has no published checksum; recorded sha256 ${sha256}`,
          );
        }
        if (expected && expected !== sha256) {
          throw new ApiError(
            422,
            "INTEGRITY_MISMATCH",
            `The download of ${asset.name} does not match its published sha256`,
            { expected, actual: sha256 },
          );
        }
      } else {
        ({ sha256 } = await this.github.download(archive.url, download, {
          maxBytes: MAX_ARCHIVE_BYTES,
          slug,
          accept: "application/vnd.github+json",
        }));
      }

      const bytes = await Bun.file(download).bytes();
      const { staging, manifest } = await this.#stage(bytes, options.subdir);
      try {
        if (options.expectId && manifest.id !== options.expectId) {
          throw invalidInput(
            `The release contains plugin ${manifest.id}, not ${options.expectId}`,
          );
        }
        if (!manifest.version || !isSemver(manifest.version)) {
          throw invalidInput(
            "plugin.json needs a semantic version (such as 1.2.0) to install from GitHub",
          );
        }
        const tagVersion = versionFromTag(release.tag_name);
        if (tagVersion !== manifest.version) {
          warnings.push(
            `plugin.json says version ${manifest.version}, but the release is tagged ${release.tag_name}`,
          );
        }
        await this.#recover(manifest.id);
        const existing = this.registry.find(manifest.id);
        if (
          existing?.location === "installed" &&
          !options.replace &&
          !options.expectId
        ) {
          throw conflict(`Plugin ${manifest.id} is already installed`, {
            id: manifest.id,
            installedVersion: existing.manifest.version,
          });
        }
        this.registry.checkDownloads(manifest.id, options.force);
        const result = await this.#swapIn(
          { staging },
          manifest,
          {
            source: "github",
            repo: slug,
            tag: release.tag_name,
            asset: archive.kind === "asset" ? archive.asset.name : null,
            subdir: options.subdir,
            prerelease: options.prerelease || release.prerelease,
            sha256,
            version: manifest.version,
            installedAt: nowIso(),
            pinned: options.pinned ?? existing?.pinned === true,
          },
          { force: options.force },
        );
        this.#updates.delete(manifest.id);
        return { ...result, warnings: [...warnings, ...result.warnings] };
      } finally {
        await rm(staging, { recursive: true, force: true });
      }
    } finally {
      await rm(download, { force: true });
    }
  }

  // --- Versions, updates and rollback --------------------------------------

  #linked(record: PluginRecord): RepoRef {
    const repo = record.repository ? parseRepo(record.repository) : null;
    if (!repo) {
      throw invalidInput(
        `${record.manifest.name} is not linked to a GitHub repository`,
      );
    }
    return repo;
  }

  /** `GET /v1/admin/plugins/:id/versions`. */
  async versions(id: string, refresh: boolean) {
    const record = this.registry.plugin(id);
    const installedTag = record.provenance?.tag ?? null;
    let releases: ReleaseView[] = [];
    if (record.repository) {
      const repo = this.#linked(record);
      const list = await this.github.releases(repo, { refresh });
      releases = list
        .filter((release) => !release.draft)
        .sort(compareReleases)
        .map((release) => this.#releaseView(release, record, installedTag));
    }
    const saved = await this.savedVersions(id);
    return {
      id,
      repository: record.repository,
      installed: { version: record.manifest.version, tag: installedTag },
      releases,
      previous: saved.map((version) => ({
        version: version.version,
        savedAt: version.savedAt,
        tag: version.provenance?.tag ?? null,
        source: version.provenance?.source ?? "manual",
      })),
      installAllowed: this.installAllowed,
    };
  }

  /**
   * `GET /v1/admin/plugins/github/releases?repo=`: a repository's releases,
   * newest first, so a person can pick one before installing. A plugin
   * already linked to the repository marks the release it runs.
   */
  async githubReleases(input: string, refresh: boolean) {
    const repo = parseRepo(input);
    if (!repo) {
      throw invalidInput(
        "Enter a GitHub repository as owner/name or https://github.com/owner/name",
      );
    }
    const slug = repoSlug(repo);
    const linked =
      this.registry.plugins().find((record) => {
        const other = record.repository ? parseRepo(record.repository) : null;
        return other && repoSlug(other).toLowerCase() === slug.toLowerCase();
      }) ?? null;
    const list = await this.github.releases(repo, { refresh });
    const releases = list
      .filter((release) => !release.draft)
      .sort(compareReleases)
      .map((release) =>
        linked
          ? this.#releaseView(release, linked, linked.provenance?.tag ?? null)
          : {
              tag: release.tag_name,
              version: versionFromTag(release.tag_name),
              name: release.name,
              publishedAt: release.published_at,
              prerelease: release.prerelease,
              notes: notes(release.body),
              url: release.html_url,
              installed: false,
              archive: selectArchive(release, repo.name).kind,
            },
      );
    return {
      repository: slug,
      tag: repo.tag,
      pluginId: linked?.manifest.id ?? null,
      releases,
      installAllowed: this.installAllowed,
    };
  }

  #releaseView(
    release: GitHubRelease,
    record: PluginRecord,
    installedTag: string | null,
  ): ReleaseView {
    const version = versionFromTag(release.tag_name);
    return {
      tag: release.tag_name,
      version,
      name: release.name,
      publishedAt: release.published_at,
      prerelease: release.prerelease,
      notes: notes(release.body),
      url: release.html_url,
      installed: installedTag
        ? installedTag === release.tag_name
        : version === record.manifest.version,
      archive: selectArchive(release, record.manifest.id).kind,
    };
  }

  /** `POST /v1/admin/plugins/:id/update`: the latest or a chosen release. */
  update(
    id: string,
    options: { version?: string | null; force?: boolean } = {},
  ): Promise<InstallResult> {
    return this.registry.exclusive(async () => {
      await this.#recover(id);
      const record = this.registry.plugin(id);
      const repo = this.#linked(record);
      return this.#installRelease(repo, {
        version: options.version ?? null,
        prerelease: record.provenance?.prerelease === true,
        subdir: record.provenance?.subdir ?? null,
        replace: true,
        force: options.force === true,
        expectId: id,
        pinned: null,
      });
    });
  }

  /**
   * `POST /v1/admin/plugins/:id/rollback`: swaps a saved version back in.
   * The plugin is pinned afterwards, so auto-update does not reinstall the
   * version that was rolled back.
   */
  rollback(
    id: string,
    version: string,
    options: { force?: boolean } = {},
  ): Promise<InstallResult> {
    return this.registry.exclusive(async () => {
      this.#assertInstallAllowed();
      await this.#recover(id);
      this.registry.plugin(id);
      const saved = (await this.savedVersions(id)).find(
        (entry) => entry.version === version || entry.dir === version,
      );
      if (!saved) {
        throw new ApiError(
          404,
          "NOT_FOUND",
          `No saved version ${version} of ${id}`,
        );
      }
      const source = path.join(this.#versionsDir(id), saved.dir);
      const manifest = await readPluginDir(source).catch((error) => {
        throw invalidInput(`Saved version is broken: ${errorMessage(error)}`);
      });
      if (manifest.id !== id) {
        throw invalidInput(`Saved version contains plugin ${manifest.id}`);
      }
      const reason = incompatibility(manifest);
      if (reason) throw new ApiError(422, "INCOMPATIBLE_PLUGIN", reason);
      this.registry.checkDownloads(id, options.force === true);
      // The kept version leaves the versions folder before the running one
      // is kept there, so pruning can never delete it; an undo returns it.
      const result = await this.#swapIn(
        { restore: saved },
        manifest,
        {
          ...(saved.provenance ?? { source: "manual" }),
          version: manifest.version,
          installedAt: nowIso(),
          pinned: true,
        },
        { force: options.force === true },
      );
      log.info(`rolled ${id} back to ${manifest.version ?? saved.dir}`);
      return result;
    });
  }

  /**
   * `DELETE /v1/admin/plugins/:id`: removes an installed plugin with its
   * saved versions, settings and data. Bundled plugins can only be turned
   * off. When the removed plugin overrode a bundled one, the bundled plugin
   * comes back and keeps the shared settings. Removing stops the plugin, so
   * it waits for calls in flight and refuses while runs download through
   * it, unless forced. Once its folder has moved away the removal is
   * journaled to finish, even after a restart.
   */
  remove(id: string, options: { force?: boolean } = {}) {
    return this.registry.exclusive(async () => {
      await this.#recover(id);
      const record = this.registry.plugin(id);
      if (record.location !== "installed") {
        throw invalidInput("Bundled plugins can be turned off but not removed");
      }
      if (record.linked || !isInside(this.config.pluginsDir, record.dir)) {
        throw conflict(linkedMessage(id));
      }
      await this.registry.quiesce(id, options.force === true);
      const journal: RemoveJournal = {
        version: 1,
        op: "remove",
        id,
        startedAt: nowIso(),
        original: path.basename(record.dir),
        trash: `.removed-${randomToken(8)}`,
        purge: !record.overridesBundled,
      };
      await this.#journal.write(journal);
      this.registry.unload(id);
      try {
        await rename(
          record.dir,
          path.join(this.config.pluginsDir, journal.trash),
        );
      } catch (error) {
        // Nothing was removed: it runs again.
        await this.#journal.clear(id).catch(() => {});
        await this.registry.reloadPlugins();
        throw error;
      }
      this.#updates.delete(id);
      try {
        await this.#step("removed");
        await this.#journal.resolve(journal);
        log.info(`removed plugin ${id}`);
      } catch (error) {
        log.error(
          `removing ${id} did not finish (${errorMessage(error)}); it finishes before the next change or at the next start`,
        );
        throw error;
      } finally {
        await this.registry.reloadPlugins();
      }
    });
  }

  // --- Update checks -------------------------------------------------------

  /** The update available for a plugin, if the last check found one. */
  updateFor(id: string): UpdateInfo | null {
    return this.#updates.get(id)?.update ?? null;
  }

  updateError(id: string): string | null {
    return this.#updates.get(id)?.error ?? null;
  }

  /** Plugins with an update; pinned ones count too, as the app shows them. */
  get updateCount() {
    let count = 0;
    for (const record of this.registry.plugins()) {
      if (this.#updates.get(record.manifest.id)?.update) count++;
    }
    return count;
  }

  get lastCheck() {
    return this.#lastCheck;
  }

  /**
   * Checks every GitHub-linked plugin against its releases. Concurrent
   * callers share one check.
   */
  checkUpdates(refresh = false): Promise<void> {
    if (this.#checking) return this.#checking;
    this.#checking = (async () => {
      const linked = this.registry
        .plugins()
        .filter((record) => record.repository);
      await Promise.all(
        linked.map(async (record) => {
          const id = record.manifest.id;
          try {
            const repo = this.#linked(record);
            const releases = await this.github.releases(repo, { refresh });
            const prerelease = record.provenance?.prerelease === true;
            const candidates = releases.filter(
              (release) =>
                !release.draft && (prerelease || !release.prerelease),
            );
            const latest = [...candidates].sort(compareReleases)[0] ?? null;
            this.#updates.set(id, {
              update: latest ? this.#updateInfo(record, latest) : null,
              checkedAt: nowIso(),
              error: null,
            });
          } catch (error) {
            this.#updates.set(id, {
              update: this.#updates.get(id)?.update ?? null,
              checkedAt: nowIso(),
              error: errorMessage(error),
            });
          }
        }),
      );
      for (const id of this.#updates.keys()) {
        if (!this.registry.find(id)?.repository) this.#updates.delete(id);
      }
      this.#lastCheck = nowIso();
    })().finally(() => {
      this.#checking = null;
    });
    return this.#checking;
  }

  #updateInfo(record: PluginRecord, release: GitHubRelease): UpdateInfo | null {
    const latest = versionFromTag(release.tag_name);
    const installed = record.manifest.version;
    const installedTag = record.provenance?.tag ?? null;
    if (installedTag === release.tag_name) return null;
    const kind = installed ? updateKind(installed, latest) : null;
    if (installed && isSemver(installed) && isSemver(latest) && !kind)
      return null;
    if (!installedTag && installed === latest) return null;
    return {
      latest,
      tag: release.tag_name,
      name: release.name,
      publishedAt: release.published_at,
      notes: notes(release.body),
      url: release.html_url,
      prerelease: release.prerelease,
      kind,
    };
  }

  /** `GET /v1/admin/plugins/updates`. */
  updatesView() {
    const updates = this.registry.plugins().flatMap((record) => {
      const state = this.#updates.get(record.manifest.id);
      if (!state?.update) return [];
      return [
        {
          id: record.manifest.id,
          name: record.manifest.name,
          current: record.manifest.version,
          pinned: record.pinned,
          update: state.update,
        },
      ];
    });
    const errors = [...this.#updates.entries()].flatMap(([id, state]) =>
      state.error ? [{ id, message: state.error }] : [],
    );
    return { updates, errors, checkedAt: this.#lastCheck };
  }

  /**
   * "Update all": every plugin with an update that is not pinned. Busy
   * plugins are skipped unless forced. Each result says what happened.
   */
  async updateAll(options: { force?: boolean } = {}) {
    const results: {
      id: string;
      ok: boolean;
      version: string | null;
      error: { code: string; message: string } | null;
    }[] = [];
    for (const record of this.registry.plugins()) {
      const update = this.#updates.get(record.manifest.id)?.update;
      if (!update || record.pinned) continue;
      try {
        const result = await this.update(record.manifest.id, {
          version: update.tag,
          force: options.force,
        });
        results.push({
          id: record.manifest.id,
          ok: true,
          version: result.record.manifest.version,
          error: null,
        });
      } catch (error) {
        results.push({
          id: record.manifest.id,
          ok: false,
          version: null,
          error:
            error instanceof ApiError
              ? { code: error.code, message: error.message }
              : { code: "INTERNAL", message: errorMessage(error) },
        });
      }
    }
    return results;
  }

  /**
   * Installs the updates the `auto_update` setting allows (patch, or patch
   * and minor). Pinned and busy plugins wait for the next check.
   */
  async autoUpdate() {
    const mode = this.config.providers.autoUpdate;
    if (mode === "off" || !this.installAllowed) return [];
    const done: string[] = [];
    for (const record of this.registry.plugins()) {
      const id = record.manifest.id;
      const update = this.#updates.get(id)?.update;
      if (!update || record.pinned || !update.kind) continue;
      const allowed =
        update.kind === "patch" ||
        (mode === "minor" && update.kind === "minor");
      if (!allowed || update.prerelease) continue;
      const busy = this.busy(id);
      if (busy.calls > 0 || busy.runs.length > 0) continue;
      try {
        await this.update(id, { version: update.tag });
        done.push(id);
        log.info(`auto-updated ${id} to ${update.latest}`);
      } catch (error) {
        log.warn(`auto-update of ${id} failed: ${errorMessage(error)}`);
      }
    }
    return done;
  }

  /** Checks for updates a minute after start, then every six hours. */
  startBackground(
    options: { firstDelayMs?: number; intervalMs?: number } = {},
  ) {
    const run = async () => {
      try {
        await this.checkUpdates(true);
        await this.autoUpdate();
      } catch (error) {
        log.warn(`plugin update check failed: ${errorMessage(error)}`);
      }
      this.#timer = setTimeout(run, options.intervalMs ?? UPDATE_INTERVAL_MS);
    };
    this.#timer = setTimeout(run, options.firstDelayMs ?? 60_000);
  }

  /** Stops update checks; a change in progress stops at its next step. */
  dispose() {
    this.#closing = true;
    if (this.#timer) clearTimeout(this.#timer);
  }
}
