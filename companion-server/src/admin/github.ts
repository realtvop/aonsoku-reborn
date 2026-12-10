import { rm } from "node:fs/promises";
import { ApiError, errorMessage, invalidInput, notFound } from "../http/errors";
import { logger } from "../log";
import { compareVersions, isSemver, versionFromTag } from "../providers/semver";
import { USER_AGENT } from "../version";

const log = logger("github");

/** `owner/name` of a GitHub repository, with an optional release tag. */
export interface RepoRef {
  owner: string;
  name: string;
  /** From a `/releases/tag/<tag>` URL. */
  tag: string | null;
}

const OWNER = /^[A-Za-z0-9](?:[A-Za-z0-9-]{0,38})$/;
const NAME = /^[A-Za-z0-9._-]{1,100}$/;

export const repoSlug = (repo: Pick<RepoRef, "owner" | "name">) =>
  `${repo.owner}/${repo.name}`;

/**
 * Accepts `owner/name`, `https://github.com/owner/name` (with or without
 * `.git`, `www.` or a trailing slash) and release URLs ending in
 * `/releases/tag/<tag>`. Returns null for anything else.
 */
export function parseRepo(input: string): RepoRef | null {
  const raw = input.trim();
  if (!raw) return null;
  let parts: string[];
  let tag: string | null = null;
  if (/^[A-Za-z0-9-]+\/[A-Za-z0-9._-]+$/.test(raw)) {
    parts = raw.split("/");
  } else {
    let url: URL;
    try {
      url = new URL(/^[a-z]+:\/\//i.test(raw) ? raw : `https://${raw}`);
    } catch {
      return null;
    }
    if (url.protocol !== "https:" && url.protocol !== "http:") return null;
    const host = url.hostname.toLowerCase();
    if (host !== "github.com" && host !== "www.github.com") return null;
    const segments = url.pathname.split("/").filter(Boolean);
    if (segments.length < 2) return null;
    parts = segments.slice(0, 2);
    const rest = segments.slice(2);
    if (rest.length > 0) {
      if (rest[0] === "releases" && rest[1] === "tag" && rest.length >= 3) {
        tag = decodeURIComponent(rest.slice(2).join("/"));
      } else if (!(rest[0] === "releases" && rest.length === 1)) {
        return null;
      }
    }
  }
  const owner = parts[0];
  const name = parts[1].replace(/\.git$/i, "");
  if (!OWNER.test(owner) || !NAME.test(name) || name === "." || name === "..")
    return null;
  return { owner, name, tag };
}

export interface GitHubAsset {
  id: number;
  name: string;
  size: number;
  /** API URL; with `Accept: application/octet-stream` it serves the file. */
  url: string;
  browser_download_url: string;
  /** `sha256:<hex>`, which GitHub computes for release assets. */
  digest?: string | null;
}

export interface GitHubRelease {
  id: number;
  tag_name: string;
  name: string | null;
  draft: boolean;
  prerelease: boolean;
  published_at: string | null;
  created_at?: string | null;
  body: string | null;
  html_url: string;
  tarball_url: string | null;
  assets: GitHubAsset[];
}

/** The release a version request resolves to. */
export function selectRelease(
  releases: GitHubRelease[],
  options: { version?: string | null; prerelease?: boolean },
  repo: string,
): GitHubRelease {
  const published = releases.filter((release) => !release.draft);
  const wanted = options.version?.trim();
  if (wanted && wanted !== "latest") {
    const match =
      published.find((release) => release.tag_name === wanted) ??
      published.find(
        (release) =>
          versionFromTag(release.tag_name) === versionFromTag(wanted),
      );
    if (!match) throw notFound(`Release ${wanted} was not found in ${repo}`);
    return match;
  }
  const pool = options.prerelease
    ? published
    : published.filter((release) => !release.prerelease);
  const latest = newestRelease(pool);
  if (!latest) {
    throw notFound(
      published.length > 0
        ? `${repo} has only prereleases; allow prereleases to install one`
        : `${repo} has no releases`,
    );
  }
  return latest;
}

/**
 * The highest semver release; releases whose tags are not versions only
 * win when no tag is a version, by publication date.
 */
export function newestRelease(releases: GitHubRelease[]): GitHubRelease | null {
  const sorted = [...releases].sort(compareReleases);
  return sorted[0] ?? null;
}

/** Newest first: by version where both tags are semver, then by date. */
export function compareReleases(a: GitHubRelease, b: GitHubRelease) {
  const va = versionFromTag(a.tag_name);
  const vb = versionFromTag(b.tag_name);
  if (isSemver(va) || isSemver(vb)) {
    const order = compareVersions(vb, va);
    if (order !== 0) return order;
  }
  const da = Date.parse(a.published_at ?? a.created_at ?? "") || 0;
  const db = Date.parse(b.published_at ?? b.created_at ?? "") || 0;
  return db - da;
}

export type ReleaseArchive =
  | { kind: "asset"; asset: GitHubAsset }
  | { kind: "source"; url: string };

const ARCHIVE = /\.(?:tar\.gz|tgz)$/i;

/**
 * A `.tar.gz` / `.tgz` release asset, preferring one named after the
 * plugin (or containing "plugin"); otherwise GitHub's source tarball.
 */
export function selectArchive(
  release: GitHubRelease,
  hint: string | null,
): ReleaseArchive {
  const archives = release.assets.filter((asset) => ARCHIVE.test(asset.name));
  if (archives.length > 0) {
    const score = (asset: GitHubAsset) => {
      const name = asset.name.toLowerCase();
      if (hint && name.includes(hint.toLowerCase())) return 2;
      if (name.includes("plugin")) return 1;
      return 0;
    };
    const best = archives.reduce((a, b) => (score(b) > score(a) ? b : a));
    return { kind: "asset", asset: best };
  }
  if (!release.tarball_url) {
    throw notFound(
      `Release ${release.tag_name} has no .tar.gz asset or source archive`,
    );
  }
  return { kind: "source", url: release.tarball_url };
}

/** Lines of `<sha256>  <file>` (or `<sha256> *<file>`), as `sha256sum` writes. */
export function parseChecksums(text: string): Map<string, string> {
  const out = new Map<string, string>();
  for (const line of text.split(/\r?\n/)) {
    const match = /^([a-fA-F0-9]{64})\s+\*?(.+?)\s*$/.exec(line.trim());
    if (match) out.set(match[2].replace(/^\.\//, ""), match[1].toLowerCase());
  }
  return out;
}

const CHECKSUM_FILES = /^(?:sha256sums(?:\.txt)?|checksums(?:\.txt)?)$/i;

/** Where the expected sha256 of an asset comes from, if anywhere. */
export type ChecksumSource =
  | { kind: "digest"; sha256: string }
  | { kind: "file"; asset: GitHubAsset; name: string; single: boolean };

export function checksumSource(
  release: GitHubRelease,
  asset: GitHubAsset,
): ChecksumSource | null {
  const digest = /^sha256:([a-fA-F0-9]{64})$/.exec(asset.digest ?? "");
  if (digest) return { kind: "digest", sha256: digest[1].toLowerCase() };
  const single = release.assets.find(
    (item) => item.name.toLowerCase() === `${asset.name.toLowerCase()}.sha256`,
  );
  if (single)
    return { kind: "file", asset: single, name: asset.name, single: true };
  const sums = release.assets.find((item) => CHECKSUM_FILES.test(item.name));
  if (sums)
    return { kind: "file", asset: sums, name: asset.name, single: false };
  return null;
}

/** Reads the expected hash out of a `.sha256` or `SHA256SUMS` file. */
export function expectedFromFile(
  text: string,
  name: string,
  single: boolean,
): string | null {
  if (single) {
    const match = /^\s*([a-fA-F0-9]{64})\b/.exec(text);
    if (match) return match[1].toLowerCase();
  }
  return parseChecksums(text).get(name) ?? null;
}

/** Hosts a plugin download may touch, redirects included. */
export const DOWNLOAD_HOSTS = new Set([
  "github.com",
  "api.github.com",
  "codeload.github.com",
  "objects.githubusercontent.com",
  "release-assets.githubusercontent.com",
]);

const API = "https://api.github.com";
const CACHE_MS = 60 * 60_000;
const API_TIMEOUT_MS = 15_000;
const DOWNLOAD_TIMEOUT_MS = 5 * 60_000;
const MAX_PAGES = 5;

type Fetch = (input: string, init?: RequestInit) => Promise<Response>;

interface CacheEntry {
  etag: string | null;
  releases: GitHubRelease[];
  fetchedAt: number;
}

/**
 * The few GitHub REST calls plugin management needs. Release lists are
 * cached for an hour and revalidated with `If-None-Match`, which does not
 * count against the rate limit. The token, when configured, is only ever
 * sent to api.github.com.
 */
export class GitHubClient {
  readonly #cache = new Map<string, CacheEntry>();
  readonly #fetch: Fetch;

  constructor(
    private readonly token: string | null,
    fetchImpl: Fetch = fetch,
    private readonly now: () => number = Date.now,
  ) {
    this.#fetch = fetchImpl;
  }

  get hasToken() {
    return Boolean(this.token);
  }

  #headers(url: URL, accept = "application/vnd.github+json") {
    const headers: Record<string, string> = {
      Accept: accept,
      "User-Agent": USER_AGENT,
      "X-GitHub-Api-Version": "2022-11-28",
    };
    if (this.token && url.hostname === "api.github.com") {
      headers.Authorization = `Bearer ${this.token}`;
    }
    return headers;
  }

  /** Non-draft and draft releases, newest first as GitHub lists them. */
  async releases(
    repo: Pick<RepoRef, "owner" | "name">,
    options: { refresh?: boolean } = {},
  ): Promise<GitHubRelease[]> {
    const slug = repoSlug(repo);
    const key = slug.toLowerCase();
    const cached = this.#cache.get(key);
    if (cached && !options.refresh && this.now() - cached.fetchedAt < CACHE_MS)
      return cached.releases;

    const releases: GitHubRelease[] = [];
    let next: string | null =
      `${API}/repos/${encodeURIComponent(repo.owner)}/${encodeURIComponent(repo.name)}/releases?per_page=100`;
    let etag: string | null = null;
    for (let page = 0; next && page < MAX_PAGES; page++) {
      const url = new URL(next);
      const headers = this.#headers(url);
      if (page === 0 && cached?.etag) headers["If-None-Match"] = cached.etag;
      const response = await this.#request(url, { headers }, slug);
      if (page === 0 && response.status === 304 && cached) {
        cached.fetchedAt = this.now();
        return cached.releases;
      }
      if (!response.ok) throw await githubError(response, slug, this.hasToken);
      if (page === 0) etag = response.headers.get("etag");
      const body = (await response.json()) as unknown;
      if (!Array.isArray(body)) {
        throw new ApiError(
          502,
          "UPSTREAM_ERROR",
          "GitHub sent an unexpected answer",
        );
      }
      releases.push(...body.flatMap(toRelease));
      next = nextLink(response.headers.get("link"));
    }
    this.#cache.set(key, { etag, releases, fetchedAt: this.now() });
    return releases;
  }

  async #request(
    url: URL,
    init: RequestInit,
    slug: string,
    timeoutMs = API_TIMEOUT_MS,
  ) {
    try {
      return await this.#fetch(url.toString(), {
        ...init,
        signal: AbortSignal.timeout(timeoutMs),
      });
    } catch (error) {
      const timedOut =
        error instanceof DOMException && error.name === "TimeoutError";
      throw new ApiError(
        timedOut ? 504 : 502,
        timedOut ? "TIMEOUT" : "UPSTREAM_ERROR",
        timedOut
          ? `GitHub did not answer in time (${slug})`
          : `Could not reach GitHub: ${errorMessage(error)}`,
      );
    }
  }

  /**
   * Follows redirects by hand so every hop stays on an allowed HTTPS host,
   * and drops the token when leaving api.github.com.
   */
  async #open(start: string, accept: string, timeoutMs: number, slug: string) {
    let current = new URL(start);
    const signal = AbortSignal.timeout(timeoutMs);
    for (let hop = 0; hop < 6; hop++) {
      if (
        current.protocol !== "https:" ||
        !DOWNLOAD_HOSTS.has(current.hostname)
      ) {
        throw new ApiError(
          502,
          "UPSTREAM_ERROR",
          `Refusing to download from ${current.hostname}`,
        );
      }
      let response: Response;
      try {
        response = await this.#fetch(current.toString(), {
          headers: this.#headers(current, accept),
          redirect: "manual",
          signal,
        });
      } catch (error) {
        const timedOut =
          error instanceof DOMException && error.name === "TimeoutError";
        throw new ApiError(
          timedOut ? 504 : 502,
          timedOut ? "TIMEOUT" : "UPSTREAM_ERROR",
          timedOut
            ? "The download from GitHub took too long"
            : `Could not download from GitHub: ${errorMessage(error)}`,
        );
      }
      if (response.status >= 300 && response.status < 400) {
        const location = response.headers.get("location");
        await response.body?.cancel().catch(() => {});
        if (!location) break;
        current = new URL(location, current);
        continue;
      }
      if (!response.ok) throw await githubError(response, slug, this.hasToken);
      return { response, signal };
    }
    throw new ApiError(502, "UPSTREAM_ERROR", "Too many redirects from GitHub");
  }

  /** Reads a small text asset (checksum files). */
  async text(
    url: string,
    slug: string,
    maxBytes = 1024 * 1024,
  ): Promise<string> {
    const { response } = await this.#open(
      url,
      "application/octet-stream",
      API_TIMEOUT_MS,
      slug,
    );
    const length = Number(response.headers.get("content-length") ?? 0);
    if (length > maxBytes) {
      await response.body?.cancel().catch(() => {});
      throw invalidInput("The checksum file is too large");
    }
    const bytes = new Uint8Array(await response.arrayBuffer());
    if (bytes.byteLength > maxBytes)
      throw invalidInput("The checksum file is too large");
    return new TextDecoder().decode(bytes);
  }

  /**
   * Streams a download to `destination`, hashing it on the way, and stops
   * past `maxBytes`. Returns the sha256 and size.
   */
  async download(
    url: string,
    destination: string,
    options: { maxBytes: number; slug: string; accept?: string },
  ): Promise<{ sha256: string; bytes: number }> {
    const { response } = await this.#open(
      url,
      options.accept ?? "application/octet-stream",
      DOWNLOAD_TIMEOUT_MS,
      options.slug,
    );
    const tooLarge = () =>
      invalidInput(
        `The archive is larger than ${Math.round(options.maxBytes / 1024 / 1024)} MB`,
      );
    const length = Number(response.headers.get("content-length") ?? 0);
    if (length > options.maxBytes) {
      await response.body?.cancel().catch(() => {});
      throw tooLarge();
    }
    const hasher = new Bun.CryptoHasher("sha256");
    const writer = Bun.file(destination).writer();
    let total = 0;
    try {
      if (!response.body)
        throw new ApiError(502, "UPSTREAM_ERROR", "Empty download");
      for await (const chunk of response.body) {
        total += chunk.byteLength;
        if (total > options.maxBytes) throw tooLarge();
        hasher.update(chunk);
        writer.write(chunk);
      }
      await writer.end();
    } catch (error) {
      await Promise.resolve(writer.end()).catch(() => {});
      await rm(destination, { force: true });
      if (error instanceof ApiError) throw error;
      throw new ApiError(
        502,
        "UPSTREAM_ERROR",
        `The download from GitHub failed: ${errorMessage(error)}`,
      );
    }
    log.debug(`downloaded ${total} bytes for ${options.slug}`);
    return { sha256: hasher.digest("hex"), bytes: total };
  }
}

function toRelease(raw: unknown): GitHubRelease[] {
  if (!raw || typeof raw !== "object") return [];
  const value = raw as Record<string, unknown>;
  if (typeof value.tag_name !== "string" || typeof value.id !== "number")
    return [];
  const text = (key: string) =>
    typeof value[key] === "string" ? (value[key] as string) : null;
  const assets = Array.isArray(value.assets) ? value.assets : [];
  return [
    {
      id: value.id,
      tag_name: value.tag_name,
      name: text("name"),
      draft: value.draft === true,
      prerelease: value.prerelease === true,
      published_at: text("published_at"),
      created_at: text("created_at"),
      body: text("body"),
      html_url: text("html_url") ?? "",
      tarball_url: text("tarball_url"),
      assets: assets.flatMap((item): GitHubAsset[] => {
        if (!item || typeof item !== "object") return [];
        const asset = item as Record<string, unknown>;
        if (
          typeof asset.id !== "number" ||
          typeof asset.name !== "string" ||
          typeof asset.browser_download_url !== "string"
        )
          return [];
        return [
          {
            id: asset.id,
            name: asset.name,
            size: typeof asset.size === "number" ? asset.size : 0,
            url: typeof asset.url === "string" ? asset.url : "",
            browser_download_url: asset.browser_download_url,
            digest: typeof asset.digest === "string" ? asset.digest : null,
          },
        ];
      }),
    },
  ];
}

function nextLink(header: string | null): string | null {
  if (!header) return null;
  for (const part of header.split(",")) {
    const match = /<([^>]+)>\s*;\s*rel="next"/.exec(part);
    if (match) return match[1];
  }
  return null;
}

/** Turns a GitHub error answer into a message a person can act on. */
async function githubError(
  response: Response,
  slug: string,
  hasToken: boolean,
): Promise<ApiError> {
  await response.body?.cancel().catch(() => {});
  const remaining = response.headers.get("x-ratelimit-remaining");
  const reset = Number(response.headers.get("x-ratelimit-reset") ?? 0);
  const retryAfter = Number(response.headers.get("retry-after") ?? 0);
  if (
    response.status === 429 ||
    (response.status === 403 && (remaining === "0" || retryAfter > 0))
  ) {
    const resetAt =
      reset > 0
        ? new Date(reset * 1000).toISOString()
        : retryAfter > 0
          ? new Date(Date.now() + retryAfter * 1000).toISOString()
          : null;
    return new ApiError(
      429,
      "RATE_LIMITED",
      `GitHub's rate limit was reached${resetAt ? `; it resets at ${resetAt}` : ""}${hasToken ? "" : ". A GITHUB_TOKEN on the server raises the limit"}`,
      { resetAt, retryAfter: retryAfter || null },
    );
  }
  if (response.status === 404) {
    return new ApiError(
      404,
      "NOT_FOUND",
      `${slug} was not found on GitHub${hasToken ? "" : " (private repositories need GITHUB_TOKEN on the server)"}`,
      { repository: slug },
    );
  }
  if (response.status === 401) {
    return new ApiError(
      502,
      "UPSTREAM_ERROR",
      "GitHub rejected the server's GITHUB_TOKEN",
    );
  }
  return new ApiError(
    502,
    "UPSTREAM_ERROR",
    `GitHub answered ${response.status} for ${slug}`,
    { status: response.status },
  );
}
