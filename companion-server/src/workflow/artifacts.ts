import { mkdir, rename, rm, stat, writeFile } from "node:fs/promises";
import path from "node:path";
import type { Config } from "../config";
import { ApiError, errorMessage } from "../http/errors";
import { logger } from "../log";
import { sourceTag, type TagService } from "../media/tags";
import type { NavidromeScanner } from "../navidrome";
import { exists, mimeForPath, moveFileAtomic, uniquePath } from "../util/fs";
import { nowIso, sortableId } from "../util/ids";
import { resolveWithin, sanitizeSegment } from "../util/paths";
import { renderNamingTemplate } from "./naming";
import type { ArtifactRow, RunStore } from "./store";
import type { ArtifactSource, RunArtifact, TrackMetadata } from "./types";
import { METADATA_KEYS } from "./types";

const log = logger("artifacts");

export type DuplicatePolicy = "skip" | "overwrite" | "rename";

export interface CommitResult {
  imported: { artifactId: string; relativePath: string }[];
  skipped: {
    artifactId: string;
    relativePath: string | null;
    reason: string;
  }[];
  scanTriggered: boolean;
}

export function runDir(config: Config, runId: string) {
  return path.join(config.runsDir, runId);
}

export function artifactsDir(config: Config, runId: string) {
  return path.join(runDir(config, runId), "artifacts");
}

/** Staged artifacts of a run: registration, probing, metadata and commit. */
export class ArtifactManager {
  constructor(
    private readonly config: Config,
    private readonly store: RunStore,
    private readonly tags: TagService,
    private readonly scanner: NavidromeScanner,
  ) {}

  /** Moves a produced file into the run's artifact area and records it. */
  async register(
    runId: string,
    file: string,
    options: {
      metadata?: TrackMetadata;
      source?: ArtifactSource;
      artworkUrl?: string;
    } = {},
  ): Promise<ArtifactRow> {
    const dir = artifactsDir(this.config, runId);
    await mkdir(dir, { recursive: true });
    let target = file;
    if (path.dirname(path.resolve(file)) !== path.resolve(dir)) {
      target = await uniquePath(
        path.join(dir, sanitizeSegment(path.basename(file), "track")),
      );
      await moveFileAtomic(file, target);
    }
    const id = sortableId("art");
    const row: ArtifactRow = {
      id,
      run_id: runId,
      filename: path.basename(target),
      file_path: target,
      mime_type: mimeForPath(target),
      size_bytes: (await stat(target)).size,
      duration_sec: null,
      codec: null,
      bitrate_kbps: null,
      sample_rate_hz: null,
      metadata: "{}",
      artwork_path: null,
      source: JSON.stringify(options.source ?? {}),
      committed_path: null,
      created_at: nowIso(),
    };
    const metadata = cleanMetadata(
      (options.metadata ?? {}) as Record<string, unknown>,
    );
    const fromTags = await this.#probeInto(row, metadata);
    if (fromTags && (await this.#writeProvided(row, metadata, fromTags))) {
      row.size_bytes = (await stat(row.file_path)).size;
    }
    if (!row.artwork_path && options.artworkUrl) {
      row.artwork_path = await this.#downloadArtwork(
        runId,
        id,
        options.artworkUrl,
      );
    }
    this.store.insertArtifact(row);
    this.store.emit(runId, {
      type: "artifact.ready",
      data: { runId, artifact: this.store.toArtifact(row) },
    });
    return row;
  }

  /** Re-reads file info and tags after a step rewrote the file. */
  async refresh(row: ArtifactRow, file = row.file_path) {
    const metadata = JSON.parse(row.metadata) as TrackMetadata;
    const updated: ArtifactRow = {
      ...row,
      file_path: file,
      filename: path.basename(file),
      mime_type: mimeForPath(file),
      size_bytes: (await stat(file)).size,
    };
    await this.#probeInto(updated, metadata, true);
    this.store.updateArtifact(row.id, {
      file_path: updated.file_path,
      filename: updated.filename,
      mime_type: updated.mime_type,
      size_bytes: updated.size_bytes,
      duration_sec: updated.duration_sec,
      codec: updated.codec,
      bitrate_kbps: updated.bitrate_kbps,
      sample_rate_hz: updated.sample_rate_hz,
      metadata: updated.metadata,
      artwork_path: updated.artwork_path,
    });
    return updated;
  }

  /**
   * Writes the provider's metadata into the file where its tags say
   * otherwise, so the file holds what the run shows without a tags step.
   * Lyrics go in only when the file has none.
   */
  async #writeProvided(
    row: ArtifactRow,
    provided: TrackMetadata,
    fromTags: TrackMetadata,
  ): Promise<boolean> {
    const tags: Record<string, string | number> = {};
    for (const key of METADATA_KEYS) {
      const value = provided[key];
      if (key === "lyrics" || value === null || value === undefined) continue;
      if (value !== fromTags[key]) tags[key] = value;
    }
    const lyrics = provided.lyrics && !fromTags.lyrics ? provided.lyrics : null;
    if (Object.keys(tags).length === 0 && !lyrics) return false;
    try {
      await this.tags.write(row.file_path, {
        tags,
        ...(lyrics ? { lyrics } : {}),
      });
      return true;
    } catch (error) {
      log.warn(`could not tag ${row.filename}: ${errorMessage(error)}`);
      return false;
    }
  }

  /**
   * Fills technical info and merges existing tags (provider metadata wins).
   * Returns the file's own tags, or null when they could not be read.
   */
  async #probeInto(
    row: ArtifactRow,
    metadata: TrackMetadata,
    tagsWin = false,
  ): Promise<TrackMetadata | null> {
    let merged = metadata;
    let fromTags: TrackMetadata | null = null;
    if (await this.tags.available()) {
      try {
        const read = await this.tags.read(row.file_path);
        row.duration_sec = read.info.durationSec;
        row.codec = read.info.codec;
        row.bitrate_kbps = read.info.bitrateKbps;
        row.sample_rate_hz = read.info.sampleRateHz;
        if (read.info.mimeType?.startsWith("audio/"))
          row.mime_type = read.info.mimeType;
        fromTags = cleanMetadata({ ...read.tags, lyrics: read.lyrics });
        merged = tagsWin
          ? { ...metadata, ...fromTags }
          : { ...fromTags, ...metadata };
        if (read.hasCover) {
          const base = path.join(
            artifactsDir(this.config, row.run_id),
            ".covers",
            row.id,
          );
          await mkdir(path.dirname(base), { recursive: true });
          const cover = await this.tags.extractCover(row.file_path, base);
          if (cover) row.artwork_path = cover.path;
        }
      } catch (error) {
        log.warn(`probe failed for ${row.filename}: ${errorMessage(error)}`);
      }
    }
    row.metadata = JSON.stringify(merged);
    return fromTags;
  }

  async #downloadArtwork(runId: string, artifactId: string, url: string) {
    try {
      if (!/^https?:\/\//i.test(url)) return null;
      const response = await fetch(url, {
        signal: AbortSignal.timeout(15_000),
      });
      if (!response.ok) return null;
      const type = response.headers.get("content-type") ?? "";
      if (!type.startsWith("image/")) return null;
      const bytes = new Uint8Array(await response.arrayBuffer());
      if (bytes.length > 10 * 1024 * 1024) return null;
      const ext = type.includes("png")
        ? ".png"
        : type.includes("webp")
          ? ".webp"
          : ".jpg";
      const target = path.join(
        artifactsDir(this.config, runId),
        ".covers",
        `${artifactId}${ext}`,
      );
      await mkdir(path.dirname(target), { recursive: true });
      await writeFile(target, bytes);
      return target;
    } catch (error) {
      log.debug(`artwork download failed: ${errorMessage(error)}`);
      return null;
    }
  }

  /**
   * Where an artifact would land in the library. The run's import step may
   * name its own template; previews and manual commits use it too.
   */
  async plannedPath(
    row: ArtifactRow,
  ): Promise<{ relative: string; absolute: string } | null> {
    if (!this.config.musicDir) return null;
    const metadata = JSON.parse(row.metadata) as TrackMetadata;
    const ext = path.extname(row.filename) || ".audio";
    const fallback = path.basename(row.filename, ext);
    const template =
      this.store.runRow(row.run_id)?.naming_template ??
      this.config.library.namingTemplate;
    const relative = renderNamingTemplate(template, metadata, ext, fallback);
    const absolute = await resolveWithin(this.config.musicDir, relative);
    return { relative, absolute };
  }

  async view(row: ArtifactRow): Promise<RunArtifact> {
    let match: RunArtifact["inLibraryMatch"] = null;
    if (!row.committed_path) {
      try {
        const planned = await this.plannedPath(row);
        if (planned && (await exists(planned.absolute)))
          match = { relativePath: planned.relative };
      } catch {
        match = null;
      }
    }
    return this.store.toArtifact(row, match);
  }

  /** Applies a metadata patch to the staged file and the record. */
  async updateMetadata(
    row: ArtifactRow,
    patch: Record<string, unknown>,
  ): Promise<ArtifactRow> {
    if (row.committed_path) {
      throw new ApiError(409, "CONFLICT", "Artifact was already imported");
    }
    const current = JSON.parse(row.metadata) as TrackMetadata;
    const changes = cleanMetadata(validateMetadataPatch(patch));
    const next = { ...current, ...changes };
    const tagChanges: Record<string, string | number | null> = {};
    for (const [key, value] of Object.entries(changes)) {
      if (key !== "lyrics")
        tagChanges[key] = (value ?? null) as string | number | null;
    }
    await this.tags.write(row.file_path, {
      tags: tagChanges,
      ...(Object.hasOwn(changes, "lyrics")
        ? { lyrics: changes.lyrics ?? null }
        : {}),
    });
    this.store.updateArtifact(row.id, { metadata: JSON.stringify(next) });
    return { ...row, metadata: JSON.stringify(next) };
  }

  /**
   * Moves artifacts into `MUSIC_DIR` with the naming template. Each file is
   * moved atomically (rename, or copy + rename across volumes).
   */
  async commit(
    runId: string,
    artifactIds: string[] | null,
    onDuplicate: DuplicatePolicy,
  ): Promise<CommitResult> {
    const musicDir = this.config.musicDir;
    if (!musicDir) {
      throw new ApiError(409, "MODULE_DISABLED", "MUSIC_DIR is not configured");
    }
    if (this.config.library.readOnly) {
      throw new ApiError(403, "READ_ONLY", "The library is read-only");
    }
    const rows = this.store.artifactRows(runId);
    const selected = artifactIds
      ? rows.filter((row) => artifactIds.includes(row.id))
      : rows;
    if (artifactIds) {
      const missing = artifactIds.filter(
        (id) => !rows.some((row) => row.id === id),
      );
      if (missing.length > 0) {
        throw new ApiError(404, "NOT_FOUND", "Unknown artifacts", {
          artifactIds: missing,
        });
      }
    }
    const result: CommitResult = {
      imported: [],
      skipped: [],
      scanTriggered: false,
    };
    for (const row of selected) {
      if (row.committed_path) {
        result.skipped.push({
          artifactId: row.id,
          relativePath: row.committed_path,
          reason: "already_imported",
        });
        continue;
      }
      const planned = await this.plannedPath(row);
      if (!planned) continue;
      let destination = planned.absolute;
      if (await exists(destination)) {
        if (onDuplicate === "skip") {
          result.skipped.push({
            artifactId: row.id,
            relativePath: planned.relative,
            reason: "exists",
          });
          continue;
        }
        if (onDuplicate === "rename")
          destination = await uniquePath(destination);
      }
      const source = JSON.parse(row.source) as ArtifactSource;
      const sizeBytes = await this.#writeOrigin(row, source);
      await moveFileAtomic(row.file_path, destination);
      const relative = path
        .relative(musicDir, destination)
        .split(path.sep)
        .join("/");
      await this.#writeLyricsSidecar(row, destination);
      this.store.updateArtifact(row.id, {
        committed_path: relative,
        file_path: destination,
        size_bytes: sizeBytes,
      });
      if (source.provider && source.externalId) {
        this.store.recordImport(source.provider, source.externalId, relative);
      }
      result.imported.push({ artifactId: row.id, relativePath: relative });
    }
    if (result.imported.length > 0)
      result.scanTriggered = this.scanner.schedule();
    return result;
  }

  /**
   * Writes where the file came from into its tags, so it can be told from
   * the file alone. At the import, since a step before it can rewrite the
   * file and drop them; a file that cannot take tags is imported as it is.
   * Returns the file's size, by which its library song is found.
   */
  async #writeOrigin(row: ArtifactRow, from: ArtifactSource): Promise<number> {
    const origin = { source: sourceTag(from), isrc: from.isrc ?? null };
    if (!origin.source && !origin.isrc) return row.size_bytes;
    if (!(await this.tags.available())) return row.size_bytes;
    try {
      await this.tags.write(row.file_path, { origin });
    } catch (error) {
      log.warn(
        `could not tag the source of ${row.filename}: ${errorMessage(error)}`,
      );
    }
    return (await stat(row.file_path)).size;
  }

  /** Synced lyrics also go next to the file, which Navidrome reads. */
  async #writeLyricsSidecar(row: ArtifactRow, destination: string) {
    const metadata = JSON.parse(row.metadata) as TrackMetadata;
    if (!metadata.lyrics || !/\[\d{1,3}:\d{2}/.test(metadata.lyrics)) return;
    const sidecar = destination.replace(/\.[^./]+$/, ".lrc");
    if (await exists(sidecar)) return;
    const temporary = `${sidecar}.aonsoku-tmp`;
    await writeFile(temporary, metadata.lyrics, "utf8");
    await rename(temporary, sidecar);
  }

  async removeRunFiles(runId: string) {
    await rm(runDir(this.config, runId), { recursive: true, force: true });
  }
}

export function cleanMetadata(raw: Record<string, unknown>): TrackMetadata {
  const out: TrackMetadata = {};
  for (const key of METADATA_KEYS) {
    if (!Object.hasOwn(raw, key)) continue;
    const value = raw[key];
    if (value === undefined) continue;
    if (key === "trackNumber" || key === "discNumber" || key === "year") {
      const parsed = value === null || value === "" ? null : Number(value);
      out[key] =
        parsed !== null && Number.isFinite(parsed) ? Math.trunc(parsed) : null;
    } else {
      const text = value === null ? null : String(value);
      out[key] = key === "lyrics" ? text : (text?.trim() ?? null) || null;
    }
  }
  return out;
}

function validateMetadataPatch(patch: Record<string, unknown>) {
  const unknown = Object.keys(patch).filter(
    (key) => !METADATA_KEYS.includes(key as keyof TrackMetadata),
  );
  if (unknown.length > 0) {
    throw new ApiError(400, "INVALID_INPUT", "Unknown metadata fields", {
      fields: unknown,
    });
  }
  for (const [key, value] of Object.entries(patch)) {
    if (value === null) continue;
    if (key === "trackNumber" || key === "discNumber" || key === "year") {
      if (!Number.isFinite(Number(value))) {
        throw new ApiError(400, "INVALID_INPUT", `${key} must be a number`);
      }
    } else if (
      typeof value !== "string" ||
      value.length > (key === "lyrics" ? 200_000 : 1000)
    ) {
      throw new ApiError(400, "INVALID_INPUT", `${key} must be a string`);
    }
  }
  return patch;
}
