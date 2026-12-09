import { existsSync } from "node:fs";
import {
  chmod,
  mkdir,
  readdir,
  readFile,
  rename,
  rm,
  stat,
  writeFile,
} from "node:fs/promises";
import path from "node:path";
import type { Config } from "../config";
import { ApiError, conflict, errorMessage, invalidInput } from "../http/errors";
import { logger } from "../log";
import type { PluginManifest } from "../providers/plugin";
import { incompatibility, readPluginDir } from "../providers/plugin";
import type { PluginRecord, ProviderRegistry } from "../providers/registry";
import {
  isSemver,
  type UpdateKind,
  updateKind,
  versionFromTag,
} from "../providers/semver";
import type { Provenance } from "../providers/sources";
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

type BusyRuns = (pluginId: string) => { id: string; workflowName: string }[];

const notes = (body: string | null) =>
  body
    ? body.length > MAX_NOTES
      ? `${body.slice(0, MAX_NOTES)}…`
      : body
    : null;

/**
 * Installs, updates, rolls back and removes plugins. Every change runs
 * through the registry's lock; a new version is unpacked and checked in a
 * staging folder first, and the running version is only replaced once
 * everything passed. If the new version then fails to start, the previous
 * one is put back.
 */
export class PluginManager {
  readonly #updates = new Map<string, UpdateState>();
  #lastCheck: string | null = null;
  #timer: ReturnType<typeof setTimeout> | null = null;
  #checking: Promise<void> | null = null;

  constructor(
    private readonly config: Config,
    private readonly registry: ProviderRegistry,
    private readonly github: GitHubClient,
    private readonly busyRuns: BusyRuns,
    private readonly options: { busyWaitMs?: number } = {},
  ) {}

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

  // --- Busy plugins ------------------------------------------------------

  /** What an update would interrupt. */
  busy(id: string) {
    const record = this.registry.find(id);
    return {
      calls: record?.provider?.pendingCalls ?? 0,
      runs: this.busyRuns(id),
    };
  }

  #busyError(id: string) {
    const { runs } = this.busy(id);
    return new ApiError(
      409,
      "PLUGIN_BUSY",
      runs.length > 0
        ? `${id} is downloading for ${runs.length} run${runs.length === 1 ? "" : "s"}; updating now would stop ${runs.length === 1 ? "it" : "them"}`
        : `${id} is busy; try again in a moment`,
      { runs },
    );
  }

  /** Refuses at once when runs depend on the plugin, unless forced. */
  #precheck(id: string, force: boolean) {
    if (!force && this.busyRuns(id).length > 0) throw this.#busyError(id);
  }

  /** Waits for short calls (search, preview) to finish before a swap. */
  async #waitIdle(id: string, force: boolean) {
    if (force) return;
    const deadline = Date.now() + (this.options.busyWaitMs ?? 15_000);
    while (Date.now() < deadline) {
      const { calls, runs } = this.busy(id);
      if (calls === 0 && runs.length === 0) return;
      if (runs.length > 0) break;
      await Bun.sleep(100);
    }
    const { calls, runs } = this.busy(id);
    if (calls > 0 || runs.length > 0) throw this.#busyError(id);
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

  /** Moves the running version of an installed plugin out of the way. */
  async #save(record: PluginRecord): Promise<string> {
    const id = record.manifest.id;
    const dir = this.#versionsDir(id);
    await mkdir(dir, { recursive: true });
    const name = versionDirName(record.manifest.version);
    const target = path.join(dir, name);
    await rm(target, { recursive: true, force: true });
    await rename(record.dir, target);
    const saved: SavedVersion = {
      dir: name,
      version: record.manifest.version,
      savedAt: nowIso(),
      provenance: record.provenance,
    };
    await writeFile(`${target}.json`, `${JSON.stringify(saved, null, 2)}\n`);
    return target;
  }

  /** Puts a saved version back where it came from (failed swaps). */
  async #unsave(saved: string, original: string) {
    await rename(saved, original);
    await rm(`${saved}.json`, { force: true });
  }

  async #prune(id: string) {
    const versions = await this.savedVersions(id);
    for (const old of versions.slice(KEEP_VERSIONS)) {
      const dir = path.join(this.#versionsDir(id), old.dir);
      await rm(dir, { recursive: true, force: true });
      await rm(`${dir}.json`, { force: true });
    }
  }

  // --- Swapping ----------------------------------------------------------

  /**
   * Replaces (or adds) a plugin with a staged folder. The replaced version
   * is kept for rollback; if the new one does not start, it comes back.
   */
  async #swapIn(
    staging: string,
    manifest: PluginManifest,
    provenance: Provenance,
    options: { force: boolean },
  ): Promise<InstallResult> {
    const id = manifest.id;
    const warnings: string[] = [];
    const existing = this.registry.find(id);
    if (existing?.location === "installed") {
      if (existing.linked || !isInside(this.config.pluginsDir, existing.dir)) {
        throw conflict(linkedMessage(id));
      }
      await this.#waitIdle(id, options.force);
    }
    const destination = path.join(this.config.pluginsDir, id);
    let saved: string | null = null;
    const previousProvenance = existing?.provenance ?? null;
    if (existing?.location === "installed") saved = await this.#save(existing);
    try {
      if (existsSync(destination)) {
        throw conflict(`The folder plugins/${id} already exists`);
      }
      await rename(staging, destination);
    } catch (error) {
      if (saved && existing) await this.#unsave(saved, existing.dir);
      throw error;
    }
    await this.registry.sources.set(id, provenance);
    await this.registry.reloadPlugins({ restart: [id] });
    const record = this.registry.find(id);
    let failure: string | null = null;
    if (record?.dir !== destination) {
      failure =
        this.registry.pluginErrors.find((error) => error.dir === id)?.error ??
        "it was not loaded";
    } else if (record.provider) {
      failure = await record.provider.probe();
    }
    if (failure && saved && existing) {
      // The new version does not start: put the old one back.
      log.warn(`${id} ${manifest.version ?? ""} did not start: ${failure}`);
      await rm(destination, { recursive: true, force: true });
      await this.#unsave(saved, existing.dir);
      await this.registry.sources.set(id, previousProvenance);
      await this.registry.reloadPlugins({ restart: [id] });
      throw new ApiError(
        502,
        "UPSTREAM_ERROR",
        `${manifest.name} ${manifest.version ?? ""} did not start (${failure}); ${existing.manifest.version ?? "the previous version"} is running again`,
        { reason: "START_FAILED" },
      );
    }
    if (failure) warnings.push(`${manifest.name} did not start: ${failure}`);
    if (saved) await this.#prune(id);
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
        const existing = this.registry.find(manifest.id);
        if (existing?.location === "installed" && !options.replace) {
          throw conflict(`Plugin ${manifest.id} is already installed`, {
            id: manifest.id,
            installedVersion: existing.manifest.version,
          });
        }
        this.#precheck(manifest.id, options.force === true);
        return await this.#swapIn(
          staging,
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
    if (options.expectId) this.#precheck(options.expectId, options.force);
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
        this.#precheck(manifest.id, options.force);
        const result = await this.#swapIn(
          staging,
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
      this.#precheck(id, options.force === true);
      // Take it out of the versions folder before the current version is
      // saved there, so pruning can never delete it.
      const staging = path.join(
        this.config.pluginsDir,
        `.install-${randomToken(8)}`,
      );
      await rename(source, staging);
      await rm(`${source}.json`, { force: true });
      try {
        const result = await this.#swapIn(
          staging,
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
      } catch (error) {
        // Keep the saved version if the swap did not happen.
        if (existsSync(staging)) {
          await rename(staging, source).catch(() => {});
          await writeFile(
            `${source}.json`,
            `${JSON.stringify(saved, null, 2)}\n`,
          ).catch(() => {});
        }
        throw error;
      }
    });
  }

  /**
   * `DELETE /v1/admin/plugins/:id`: removes an installed plugin with its
   * saved versions, settings and data. Bundled plugins can only be turned
   * off. When the removed plugin overrode a bundled one, the bundled plugin
   * comes back and keeps the shared settings.
   */
  remove(id: string) {
    return this.registry.exclusive(async () => {
      const record = this.registry.plugin(id);
      if (record.location !== "installed") {
        throw invalidInput("Bundled plugins can be turned off but not removed");
      }
      if (record.linked || !isInside(this.config.pluginsDir, record.dir)) {
        throw conflict(linkedMessage(id));
      }
      record.provider?.dispose();
      const trash = path.join(
        this.config.pluginsDir,
        `.removed-${randomToken(8)}`,
      );
      await rename(record.dir, trash);
      await rm(trash, { recursive: true, force: true });
      await rm(this.#versionsDir(id), { recursive: true, force: true });
      await this.registry.sources.set(id, null);
      this.#updates.delete(id);
      if (!record.overridesBundled) {
        await this.registry.settings.remove(id);
        await rm(path.join(this.config.pluginDataDir, id), {
          recursive: true,
          force: true,
        });
      }
      log.info(`removed plugin ${id}`);
      await this.registry.reloadPlugins();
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

  dispose() {
    if (this.#timer) clearTimeout(this.#timer);
  }
}
