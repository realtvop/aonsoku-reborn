/**
 * The yt-dlp the plugin runs when the operator has not set `YTDLP_BIN`: a
 * standalone build from yt-dlp's GitHub releases for this system and
 * architecture, kept in the plugin's data folder and updated in the
 * background.
 *
 * Builds are the one-folder zips (an executable beside `_internal/`): they
 * start in a fraction of a second, where the one-file builds unpack
 * themselves on every call (about five seconds each on macOS). The release
 * is found through github.com's `releases/latest` redirect, not the REST
 * API, so its rate limit never applies; each archive is checked against the
 * release's `SHA2-256SUMS` before it is unpacked. Every install goes into a
 * new folder and `state.json` then points at it, so a yt-dlp that is still
 * running keeps its files; old folders are removed once nothing runs from
 * them.
 */
import { existsSync, readdirSync } from "node:fs";
import {
  mkdir,
  readdir,
  readFile,
  rename,
  rm,
  writeFile,
} from "node:fs/promises";
import path from "node:path";
import { inflateRawSync } from "node:zlib";

export type Channel = "stable" | "nightly";

const REPOSITORIES: Record<Channel, string> = {
  stable: "yt-dlp/yt-dlp",
  nightly: "yt-dlp/yt-dlp-nightly-builds",
};
const TAG = /^\d{4}\.\d{1,2}\.\d{1,2}(?:\.\d+)?$/;
const CHECK_INTERVAL_MS = 6 * 60 * 60_000;
/**
 * Wait after a failed install or update check before trying again: just
 * under the server's five-minute health checks, so the next one retries.
 */
const RETRY_MS = 4 * 60_000;
const DOWNLOAD_TIMEOUT_MS = 20 * 60_000;
const VERSION_TIMEOUT_MS = 2 * 60_000;
const MAX_ARCHIVE_BYTES = 256 * 1024 * 1024;
const MAX_UNPACKED_BYTES = 1024 * 1024 * 1024;
const MAX_ENTRIES = 20_000;
const DOWNLOAD_HOST = /^(?:github\.com|[a-z0-9-]+\.githubusercontent\.com)$/;
const STATE_FILE = "state.json";

export interface Asset {
  /** Release asset, e.g. `yt-dlp_linux.zip`. */
  name: string;
  /** The executable at the archive's top level. */
  executable: string;
}

/** The release asset for a platform and architecture, or null if none. */
export function assetFor(
  platform: string,
  arch: string,
  musl = false,
): Asset | null {
  if (platform === "darwin") {
    // A universal2 build: Intel and Apple silicon.
    return { name: "yt-dlp_macos.zip", executable: "yt-dlp_macos" };
  }
  if (platform === "linux") {
    const base = musl ? "yt-dlp_musllinux" : "yt-dlp_linux";
    if (arch === "x64") return { name: `${base}.zip`, executable: base };
    if (arch === "arm64") {
      return { name: `${base}_aarch64.zip`, executable: `${base}_aarch64` };
    }
    if (arch === "arm" && !musl) {
      return {
        name: "yt-dlp_linux_armv7l.zip",
        executable: "yt-dlp_linux_armv7l",
      };
    }
    return null;
  }
  if (platform === "win32") {
    if (arch === "x64") {
      return { name: "yt-dlp_win.zip", executable: "yt-dlp.exe" };
    }
    if (arch === "arm64") {
      return { name: "yt-dlp_win_arm64.zip", executable: "yt-dlp_arm64.exe" };
    }
    if (arch === "ia32") {
      return { name: "yt-dlp_win_x86.zip", executable: "yt-dlp_x86.exe" };
    }
  }
  return null;
}

/** Linux with musl (Alpine) rather than glibc; glibc when unsure. */
export function isMusl(): boolean {
  if (process.platform !== "linux") return false;
  const glibc = [
    "/lib64/ld-linux-x86-64.so.2",
    "/lib/ld-linux-aarch64.so.1",
    "/lib/ld-linux-armhf.so.3",
  ];
  if (glibc.some((file) => existsSync(file))) return false;
  try {
    return readdirSync("/lib").some((name) => name.startsWith("ld-musl-"));
  } catch {
    return false;
  }
}

/** Compares yt-dlp versions (`2026.12.06`, nightly `2026.12.07.232651`). */
export function compareVersions(a: string, b: string): number {
  const left = a.split(".").map((part) => Number.parseInt(part, 10) || 0);
  const right = b.split(".").map((part) => Number.parseInt(part, 10) || 0);
  for (let i = 0; i < Math.max(left.length, right.length); i++) {
    const difference = (left[i] ?? 0) - (right[i] ?? 0);
    if (difference !== 0) return Math.sign(difference);
  }
  return 0;
}

/** The tag a `releases/latest` redirect points at, or null. */
export function tagFromLocation(location: string | null): string | null {
  const match = /\/releases\/tag\/([^/?#]+)\/?$/.exec(location ?? "");
  if (!match) return null;
  const tag = decodeURIComponent(match[1]);
  return TAG.test(tag) ? tag : null;
}

/** An asset's sha256 from a `SHA2-256SUMS` file, or null. */
export function checksumFor(sums: string, asset: string): string | null {
  for (const line of sums.split("\n")) {
    const match = /^([0-9a-f]{64})\s+\*?(.+)$/i.exec(line.trim());
    if (match && match[2] === asset) return match[1].toLowerCase();
  }
  return null;
}

/**
 * Unpacks a zip archive (stored or deflated entries, no ZIP64) into
 * `destination` and returns the names at its top level. Absolute names,
 * `..`, backslashes, links and encrypted entries are refused.
 */
export async function unzip(
  archive: Uint8Array,
  destination: string,
): Promise<string[]> {
  const view = new DataView(
    archive.buffer,
    archive.byteOffset,
    archive.byteLength,
  );
  let end = -1;
  for (
    let i = archive.length - 22;
    i >= Math.max(0, archive.length - 65_557);
    i--
  ) {
    if (view.getUint32(i, true) === 0x06054b50) {
      end = i;
      break;
    }
  }
  if (end < 0) throw new Error("Not a zip archive");
  const count = view.getUint16(end + 10, true);
  const directory = view.getUint32(end + 16, true);
  if (count === 0xffff || directory === 0xffffffff) {
    throw new Error("ZIP64 archives are not supported");
  }
  if (count > MAX_ENTRIES) throw new Error("The archive has too many files");
  const decoder = new TextDecoder();
  const top = new Set<string>();
  let unpacked = 0;
  let offset = directory;
  for (let i = 0; i < count; i++) {
    if (view.getUint32(offset, true) !== 0x02014b50) {
      throw new Error("Broken zip directory");
    }
    const madeBy = view.getUint16(offset + 4, true) >> 8;
    const flags = view.getUint16(offset + 8, true);
    const method = view.getUint16(offset + 10, true);
    const compressedSize = view.getUint32(offset + 20, true);
    const size = view.getUint32(offset + 24, true);
    const nameLength = view.getUint16(offset + 28, true);
    const extraLength = view.getUint16(offset + 30, true);
    const commentLength = view.getUint16(offset + 32, true);
    const attributes = view.getUint32(offset + 38, true);
    const local = view.getUint32(offset + 42, true);
    const name = decoder.decode(
      archive.subarray(offset + 46, offset + 46 + nameLength),
    );
    offset += 46 + nameLength + extraLength + commentLength;

    const parts = name.split("/").filter(Boolean);
    if (
      parts.length === 0 ||
      name.startsWith("/") ||
      name.includes("\\") ||
      name.includes("\0") ||
      /^[A-Za-z]:/.test(name) ||
      parts.some((part) => part === "." || part === "..")
    ) {
      throw new Error(`Unsafe name in archive: ${name}`);
    }
    // Unix permissions sit in the high half of the external attributes.
    const mode = madeBy === 3 ? attributes >>> 16 : 0;
    const type = mode & 0o170000;
    if (type === 0o120000) throw new Error(`Link in archive: ${name}`);
    if (flags & 1) throw new Error(`Encrypted entry in archive: ${name}`);
    top.add(parts[0]);
    const target = path.join(destination, ...parts);
    if (name.endsWith("/") || type === 0o040000) {
      await mkdir(target, { recursive: true });
      continue;
    }
    unpacked += size;
    if (unpacked > MAX_UNPACKED_BYTES) {
      throw new Error("The archive unpacks to too much data");
    }
    if (view.getUint32(local, true) !== 0x04034b50) {
      throw new Error(`Broken zip entry: ${name}`);
    }
    const start =
      local +
      30 +
      view.getUint16(local + 26, true) +
      view.getUint16(local + 28, true);
    const raw = archive.subarray(start, start + compressedSize);
    let data: Uint8Array;
    if (method === 0) data = raw;
    else if (method === 8) data = inflateRawSync(raw);
    else throw new Error(`Unsupported compression in archive: ${name}`);
    if (data.length !== size) throw new Error(`Broken zip entry: ${name}`);
    await mkdir(path.dirname(target), { recursive: true });
    await writeFile(target, data, { mode: mode & 0o777 || 0o644 });
  }
  return [...top];
}

export interface ManagerOptions {
  channel: Channel;
  autoUpdate: boolean;
  /** An http(s) proxy for GitHub; others are not supported by fetch. */
  proxy: string | null;
}

interface Installed {
  version: string;
  channel: Channel;
  asset: string;
  /** Folder under the root, one per install. */
  dir: string;
  executable: string;
  sha256: string;
  installedAt: string;
}

interface State {
  installed: Installed | null;
  /** The newest release seen on `installed.channel`'s repository. */
  latest: { channel: Channel; version: string } | null;
  checkedAt: string | null;
  checkError: string | null;
}

const EMPTY: State = {
  installed: null,
  latest: null,
  checkedAt: null,
  checkError: null,
};

export interface UpdateResult {
  /** The version installed before, or null. */
  from: string | null;
  version: string;
  changed: boolean;
}

function errorMessage(error: unknown): string {
  return error instanceof Error ? error.message : String(error);
}

export class ManagedYtDlp {
  readonly asset: Asset | null;
  #root: string | null = null;
  #options: ManagerOptions = {
    channel: "stable",
    autoUpdate: true,
    proxy: null,
  };
  #state: State = EMPTY;
  #job: Promise<UpdateResult> | null = null;
  #download: {
    version: string | null;
    received: number;
    total: number;
  } | null = null;
  #staging: string | null = null;
  #failure: { message: string; at: number } | null = null;
  #inUse = new Map<string, number>();
  /** Called when an install or update check starts and when it ends. */
  onChange: (() => void) | null = null;

  constructor(asset = assetFor(process.platform, process.arch, isMusl())) {
    this.asset = asset;
  }

  /** Points the manager at `${dataDir}/yt-dlp` and clears leftovers. */
  async configure(dataDir: string, options: ManagerOptions) {
    this.#root = path.join(dataDir, "yt-dlp");
    this.#options = options;
    await mkdir(this.#root, { recursive: true });
    try {
      const saved = JSON.parse(
        await readFile(path.join(this.#root, STATE_FILE), "utf8"),
      ) as Partial<State>;
      this.#state = { ...EMPTY, ...saved };
    } catch {
      this.#state = EMPTY;
    }
    await this.#prune();
  }

  get configured() {
    return this.#root !== null;
  }

  /** The installed executable, if it is still there. */
  executable(): {
    path: string;
    dir: string;
    version: string;
    channel: Channel;
  } | null {
    const installed = this.#state.installed;
    if (!this.#root || !installed) return null;
    const file = path.join(this.#root, installed.dir, installed.executable);
    return existsSync(file)
      ? {
          path: file,
          dir: installed.dir,
          version: installed.version,
          channel: installed.channel,
        }
      : null;
  }

  /**
   * Starts what is due in the background: the first install (or a switch
   * of channel), else an update check every six hours (`soon`: every five
   * minutes, after YouTube refused this version), which installs the new
   * version when automatic updates are on.
   */
  maintain(soon = false) {
    if (!this.#root || !this.asset || this.#job) return;
    const now = Date.now();
    const installed = this.#state.installed;
    if (
      !this.executable() ||
      !installed ||
      installed.channel !== this.#options.channel
    ) {
      if (this.#failure && now - this.#failure.at < RETRY_MS) return;
      this.#start(false, true).catch(() => {});
      return;
    }
    const checkedAt = Date.parse(this.#state.checkedAt ?? "") || 0;
    const wait = soon || this.#state.checkError ? RETRY_MS : CHECK_INTERVAL_MS;
    if (now - checkedAt < wait) return;
    this.#start(false, this.#options.autoUpdate).catch(() => {});
  }

  /**
   * Checks for the newest release and installs it if it is newer (always
   * with `force`). Waits for a job already running first.
   */
  async update(force: boolean): Promise<UpdateResult> {
    if (!this.#root) throw new Error("yt-dlp is managed by the server");
    if (!this.asset) throw new Error(this.unsupportedMessage());
    await this.#job?.catch(() => {});
    return this.#start(force, true);
  }

  /** Waits until an executable is installed, installing it if needed. */
  async ready(signal?: AbortSignal) {
    if (!this.#root) throw new Error("yt-dlp is managed by the server");
    if (!this.asset) throw new Error(this.unsupportedMessage());
    for (let attempt = 0; attempt < 2 && !this.executable(); attempt++) {
      const job = this.#job ?? this.#start(false, true);
      await new Promise<void>((resolve, reject) => {
        const abort = () => reject(new Error("Cancelled"));
        if (signal?.aborted) return abort();
        signal?.addEventListener("abort", abort, { once: true });
        job
          .catch(() => {})
          .finally(() => {
            signal?.removeEventListener("abort", abort);
            resolve();
          });
      });
    }
    if (!this.executable()) {
      throw new Error(
        this.#failure?.message ?? "yt-dlp could not be installed",
      );
    }
  }

  /** Counts a process running from `dir`; call the result when it ends. */
  use(dir: string): () => void {
    this.#inUse.set(dir, (this.#inUse.get(dir) ?? 0) + 1);
    let released = false;
    return () => {
      if (released) return;
      released = true;
      const left = (this.#inUse.get(dir) ?? 1) - 1;
      if (left > 0) {
        this.#inUse.set(dir, left);
        return;
      }
      this.#inUse.delete(dir);
      if (dir !== this.#state.installed?.dir) this.#prune().catch(() => {});
    };
  }

  unsupportedMessage() {
    return `yt-dlp has no build for ${process.platform}/${process.arch}; install it and set YTDLP_BIN`;
  }

  /** A download in progress, e.g. `Downloading yt-dlp 2026.12.06 (45%)`. */
  progress(): string | null {
    const download = this.#download;
    if (!download) return this.#job ? "Checking for yt-dlp updates" : null;
    const name = download.version ? `yt-dlp ${download.version}` : "yt-dlp";
    if (download.total > 0 && download.received >= download.total) {
      return `Installing ${name}`;
    }
    const percent =
      download.total > 0
        ? ` (${Math.floor((download.received / download.total) * 100)}%)`
        : "";
    return `Downloading ${name}${percent}`;
  }

  /** Why the last install failed, while nothing is installed. */
  failure(): string | null {
    return this.#failure
      ? `Could not install yt-dlp: ${this.#failure.message}`
      : null;
  }

  /** A newer release than the installed one, or a failed update check. */
  notice(): string | null {
    const installed = this.#state.installed;
    const latest = this.#state.latest;
    if (this.#job) return this.progress();
    if (this.#failure) {
      return this.executable()
        ? `yt-dlp update failed: ${this.#failure.message}`
        : this.failure();
    }
    if (this.#state.checkError) {
      return `Update check failed: ${this.#state.checkError}`;
    }
    if (
      installed &&
      latest &&
      latest.channel === installed.channel &&
      compareVersions(latest.version, installed.version) > 0
    ) {
      return `yt-dlp ${latest.version} available`;
    }
    return null;
  }

  #start(force: boolean, install: boolean): Promise<UpdateResult> {
    if (this.#job) return this.#job;
    const job = this.#run(force, install).finally(() => {
      if (this.#job === job) this.#job = null;
      this.onChange?.();
    });
    this.#job = job;
    this.onChange?.();
    return job;
  }

  async #run(force: boolean, install: boolean): Promise<UpdateResult> {
    const channel = this.#options.channel;
    const installed = this.executable() ? this.#state.installed : null;
    const from = installed?.version ?? null;
    let tag: string;
    try {
      tag = await this.#latestTag(channel);
      this.#state = {
        ...this.#state,
        latest: { channel, version: tag },
        checkedAt: new Date().toISOString(),
        checkError: null,
      };
    } catch (error) {
      this.#state = {
        ...this.#state,
        checkedAt: new Date().toISOString(),
        checkError: errorMessage(error),
      };
      await this.#save().catch(() => {});
      if (!installed)
        this.#failure = { message: errorMessage(error), at: Date.now() };
      throw error;
    }
    const current =
      installed !== null &&
      installed.channel === channel &&
      compareVersions(tag, installed.version) <= 0;
    if (!install || (current && !force)) {
      if (current) this.#failure = null;
      await this.#save().catch(() => {});
      return { from, version: installed?.version ?? tag, changed: false };
    }
    try {
      const version = await this.#install(channel, tag);
      this.#failure = null;
      console.error(`yt-dlp ${version} (${channel}) installed`);
      return { from, version, changed: true };
    } catch (error) {
      this.#failure = { message: errorMessage(error), at: Date.now() };
      console.error(
        `yt-dlp ${tag} could not be installed: ${errorMessage(error)}`,
      );
      throw error;
    }
  }

  async #latestTag(channel: Channel): Promise<string> {
    const response = await this.#fetch(
      `https://github.com/${REPOSITORIES[channel]}/releases/latest`,
      "manual",
    );
    await response.body?.cancel();
    const tag = tagFromLocation(response.headers.get("location"));
    if (!tag) {
      throw new Error(`GitHub answered ${response.status} without a release`);
    }
    return tag;
  }

  async #install(channel: Channel, tag: string): Promise<string> {
    const root = this.#root;
    const asset = this.asset;
    if (!root || !asset) throw new Error("yt-dlp cannot be installed here");
    const base = `https://github.com/${REPOSITORIES[channel]}/releases/download/${encodeURIComponent(tag)}`;
    this.#download = { version: tag, received: 0, total: 0 };
    const staging = path.join(
      root,
      `.staging-${Date.now().toString(36)}-${process.pid}`,
    );
    try {
      const sums = await (await this.#get(`${base}/SHA2-256SUMS`)).text();
      const expected = checksumFor(sums, asset.name);
      if (!expected) throw new Error(`yt-dlp ${tag} has no ${asset.name}`);
      const archive = await this.#bytes(`${base}/${asset.name}`);
      const sha256 = new Bun.CryptoHasher("sha256")
        .update(archive)
        .digest("hex");
      if (sha256 !== expected) {
        throw new Error(`${asset.name} does not match its SHA2-256SUMS entry`);
      }
      this.#staging = staging;
      const top = await unzip(archive, staging);
      const executable = top.includes(asset.executable)
        ? asset.executable
        : top.find(
            (name) =>
              name.startsWith("yt-dlp") &&
              (process.platform !== "win32" || name.endsWith(".exe")),
          );
      if (!executable) throw new Error(`${asset.name} has no yt-dlp in it`);
      const version = await versionOf(path.join(staging, executable));
      const dir = `${channel}-${tag}-${Date.now().toString(36)}`;
      await rename(staging, path.join(root, dir));
      this.#staging = null;
      this.#state = {
        installed: {
          version,
          channel,
          asset: asset.name,
          dir,
          executable,
          sha256,
          installedAt: new Date().toISOString(),
        },
        latest: { channel, version: tag },
        checkedAt: new Date().toISOString(),
        checkError: null,
      };
      await this.#save();
      await this.#prune();
      return version;
    } finally {
      this.#download = null;
      if (this.#staging === staging) {
        this.#staging = null;
        await rm(staging, { recursive: true, force: true }).catch(() => {});
      }
    }
  }

  /** Requests to GitHub, through the plugin's proxy when it is http(s). */
  #fetch(url: string, redirect: "follow" | "manual" = "follow") {
    const proxy = this.#options.proxy;
    return fetch(url, {
      redirect,
      signal: AbortSignal.timeout(DOWNLOAD_TIMEOUT_MS),
      headers: { "User-Agent": "aonsoku-companion-yt-dlp" },
      ...(proxy && /^https?:/i.test(proxy) ? { proxy } : {}),
    });
  }

  async #get(url: string) {
    const response = await this.#fetch(url);
    if (!DOWNLOAD_HOST.test(new URL(response.url).hostname)) {
      await response.body?.cancel();
      throw new Error(`GitHub redirected to ${new URL(response.url).host}`);
    }
    if (!response.ok) {
      await response.body?.cancel();
      throw new Error(`GitHub answered ${response.status} for ${url}`);
    }
    return response;
  }

  async #bytes(url: string): Promise<Uint8Array> {
    const response = await this.#get(url);
    const total = Number(response.headers.get("content-length")) || 0;
    if (total > MAX_ARCHIVE_BYTES) {
      await response.body?.cancel();
      throw new Error("The yt-dlp archive is too large");
    }
    if (this.#download) this.#download.total = total;
    const chunks: Uint8Array[] = [];
    let received = 0;
    if (response.body) {
      for await (const chunk of response.body) {
        received += chunk.length;
        if (received > MAX_ARCHIVE_BYTES) {
          throw new Error("The yt-dlp archive is too large");
        }
        chunks.push(chunk);
        if (this.#download) this.#download.received = received;
      }
    }
    return new Uint8Array(Bun.concatArrayBuffers(chunks));
  }

  async #save() {
    const root = this.#root;
    if (!root) return;
    const file = path.join(root, STATE_FILE);
    const temporary = `${file}.${process.pid}.tmp`;
    await writeFile(temporary, `${JSON.stringify(this.#state, null, 2)}\n`);
    await rename(temporary, file);
  }

  /** Removes old installs nothing runs from, and unfinished downloads. */
  async #prune() {
    const root = this.#root;
    if (!root) return;
    const keep = this.#state.installed?.dir;
    for (const name of await readdir(root).catch(() => [] as string[])) {
      const full = path.join(root, name);
      if (
        name.startsWith(STATE_FILE) ||
        name === keep ||
        full === this.#staging ||
        (this.#inUse.get(name) ?? 0) > 0
      ) {
        continue;
      }
      await rm(full, { recursive: true, force: true }).catch(() => {});
    }
  }
}

/** Runs `--version`; the first start of a new build can take seconds. */
async function versionOf(executable: string): Promise<string> {
  let child: ReturnType<typeof Bun.spawn<"ignore", "pipe", "pipe">>;
  try {
    child = Bun.spawn([executable, "--version"], {
      stdin: "ignore",
      stdout: "pipe",
      stderr: "pipe",
    });
  } catch (error) {
    // EACCES here usually means a data folder mounted noexec.
    throw new Error(`Cannot run ${executable}: ${errorMessage(error)}`);
  }
  const timer = setTimeout(() => child.kill(), VERSION_TIMEOUT_MS);
  const [stdout, stderr, code] = await Promise.all([
    new Response(child.stdout).text(),
    new Response(child.stderr).text(),
    child.exited,
  ]);
  clearTimeout(timer);
  const version = stdout.trim();
  if (code !== 0 || !TAG.test(version)) {
    throw new Error(
      `The downloaded yt-dlp does not run: ${stderr.trim().split("\n").pop() || `exit code ${code}`}`,
    );
  }
  return version;
}
