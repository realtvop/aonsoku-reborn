import path from "node:path";
import type { Config } from "../config";
import { ApiError } from "../http/errors";
import { logger } from "../log";
import { runProcess } from "../util/process";
import type { ArtifactSource, TrackMetadata } from "../workflow/types";

const log = logger("tags");

export interface AudioInfo {
  durationSec: number | null;
  bitrateKbps: number | null;
  sampleRateHz: number | null;
  channels: number | null;
  bitsPerSample: number | null;
  codec: string | null;
  mimeType: string | null;
}

export interface TagReadResult {
  info: AudioInfo;
  tags: TrackMetadata;
  lyrics: string | null;
  hasCover: boolean;
}

export interface TagWritePayload {
  tags?: Partial<Record<keyof TrackMetadata, string | number | null>>;
  lyrics?: string | null;
  replaygain?: Record<string, string | null>;
  /** Where a download came from; an ISRC the file has stays. */
  origin?: { source: string | null; isrc: string | null };
}

/**
 * The `AONSOKU_SOURCE` tag of a download: the provider that made it and its
 * ID there, as its import record has them. The provider ends at the first
 * colon. The format stays in people's files, so it must not change.
 */
export function sourceTag(source: ArtifactSource): string | null {
  const { provider, externalId } = source;
  if (!provider || !externalId) return null;
  // An ID can be a page's address, which must not carry a sign-in.
  if (URL.canParse(externalId)) {
    const { username, password } = new URL(externalId);
    if (username || password) return null;
  }
  return `${provider}:${externalId}`;
}

/** Thin wrapper around `scripts/tags.py` (Python mutagen). */
export class TagService {
  #available: boolean | null = null;

  constructor(private readonly config: Config) {}

  get script() {
    return path.join(this.config.scriptsDir, "tags.py");
  }

  async available(): Promise<boolean> {
    if (this.#available !== null) return this.#available;
    try {
      const result = await runProcess(
        [this.config.tools.python, "-c", "import mutagen"],
        { timeoutMs: 10_000 },
      );
      this.#available = result.exitCode === 0;
    } catch {
      this.#available = false;
    }
    if (!this.#available) {
      log.warn("python3 with mutagen is not available; tag editing is off");
    }
    return this.#available;
  }

  async read(file: string): Promise<TagReadResult> {
    const result = await this.#call(["read", file]);
    return {
      info: result.info as AudioInfo,
      tags: result.tags as TrackMetadata,
      lyrics: (result.lyrics as string | null) ?? null,
      hasCover: Boolean(result.hasCover),
    };
  }

  async write(file: string, payload: TagWritePayload): Promise<void> {
    await this.#call(["write", file], JSON.stringify(payload));
  }

  /** Writes the embedded cover to `<outBase>.jpg|.png`; null when none. */
  async extractCover(
    file: string,
    outBase: string,
  ): Promise<{ path: string; mimeType: string } | null> {
    const result = await this.#call(["extract-cover", file, outBase]);
    if (typeof result.path !== "string") return null;
    return { path: result.path, mimeType: String(result.mimeType) };
  }

  async setCover(file: string, image: string): Promise<void> {
    await this.#call(["set-cover", file, image]);
  }

  async #call(
    args: string[],
    stdin?: string,
  ): Promise<Record<string, unknown>> {
    if (!(await this.available())) {
      throw new ApiError(
        503,
        "TAGS_UNAVAILABLE",
        "Tag editing needs python3 with mutagen on the server",
      );
    }
    const result = await runProcess(
      [this.config.tools.python, this.script, ...args],
      { stdin, timeoutMs: 60_000 },
    );
    let parsed: Record<string, unknown>;
    try {
      parsed = JSON.parse(result.stdout.trim().split("\n").pop() ?? "{}");
    } catch {
      throw new ApiError(
        500,
        "INTERNAL",
        "Tag helper returned invalid output",
        {
          stderr: result.stderr.slice(-500),
        },
      );
    }
    if (parsed.ok !== true) {
      throw new ApiError(422, "INVALID_INPUT", "Could not process audio tags", {
        reason: parsed.error ?? "unknown",
      });
    }
    return parsed;
  }
}

/** Converts metadata to the tag helper's write payload. */
export function metadataToTags(
  metadata: TrackMetadata,
): NonNullable<TagWritePayload["tags"]> {
  const tags: NonNullable<TagWritePayload["tags"]> = {};
  for (const key of [
    "title",
    "artist",
    "album",
    "albumArtist",
    "genre",
    "trackNumber",
    "discNumber",
    "year",
  ] as const) {
    if (key in metadata) tags[key] = metadata[key] ?? null;
  }
  return tags;
}
