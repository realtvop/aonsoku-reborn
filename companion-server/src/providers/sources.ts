import { existsSync, readFileSync } from "node:fs";
import { chmod, rename, writeFile } from "node:fs/promises";
import { randomToken } from "../util/ids";

/**
 * Where an installed plugin came from. Kept by the server in
 * `${DATA_DIR}/plugin-sources.json`, outside the plugin folder that an
 * update replaces. A folder in `plugins/` without an entry was placed by
 * hand (`manual`).
 */
export interface Provenance {
  source: "github" | "upload" | "manual";
  /** `owner/name`, for GitHub installs. */
  repo?: string | null;
  /** The release tag that was installed. */
  tag?: string | null;
  /** The release asset that was installed, or null for the source tarball. */
  asset?: string | null;
  /** Folder of the plugin inside the archive (monorepos). */
  subdir?: string | null;
  /** Whether prereleases count as updates. */
  prerelease?: boolean;
  /** sha256 of the installed archive. */
  sha256?: string | null;
  version?: string | null;
  installedAt?: string;
  /** Never updated automatically or by "update all". */
  pinned?: boolean;
}

/** `${DATA_DIR}/plugin-sources.json`, keyed by plugin id. */
export class ProvenanceStore {
  constructor(private readonly file: string) {}

  all(): Record<string, Provenance> {
    if (!existsSync(this.file)) return {};
    try {
      const parsed = JSON.parse(readFileSync(this.file, "utf8")) as unknown;
      const plugins = (parsed as { plugins?: unknown })?.plugins;
      if (!plugins || typeof plugins !== "object" || Array.isArray(plugins))
        return {};
      const out: Record<string, Provenance> = {};
      for (const [id, value] of Object.entries(plugins)) {
        const entry = clean(value);
        if (entry) out[id] = entry;
      }
      return out;
    } catch {
      return {};
    }
  }

  get(id: string): Provenance | null {
    return this.all()[id] ?? null;
  }

  async set(id: string, value: Provenance | null) {
    const all = this.all();
    if (value) all[id] = value;
    else delete all[id];
    await this.#write(all);
  }

  async patch(id: string, changes: Partial<Provenance>) {
    const all = this.all();
    all[id] = { ...(all[id] ?? { source: "manual" }), ...changes };
    await this.#write(all);
  }

  async #write(all: Record<string, Provenance>) {
    const sorted = Object.fromEntries(
      Object.entries(all).sort(([a], [b]) => a.localeCompare(b)),
    );
    const temporary = `${this.file}.${randomToken(6)}.tmp`;
    await writeFile(
      temporary,
      `${JSON.stringify({ version: 1, plugins: sorted }, null, 2)}\n`,
      { mode: 0o600 },
    );
    await chmod(temporary, 0o600).catch(() => {});
    await rename(temporary, this.file);
  }
}

function clean(value: unknown): Provenance | null {
  if (!value || typeof value !== "object") return null;
  const entry = value as Record<string, unknown>;
  const source = entry.source;
  if (source !== "github" && source !== "upload" && source !== "manual")
    return null;
  const text = (key: string) =>
    typeof entry[key] === "string" ? (entry[key] as string) : null;
  return {
    source,
    repo: text("repo"),
    tag: text("tag"),
    asset: text("asset"),
    subdir: text("subdir"),
    prerelease: entry.prerelease === true,
    sha256: text("sha256"),
    version: text("version"),
    installedAt: text("installedAt") ?? undefined,
    pinned: entry.pinned === true,
  };
}
