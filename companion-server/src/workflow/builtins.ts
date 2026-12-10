import { rename, rm } from "node:fs/promises";
import path from "node:path";
import type { Config } from "../config";
import { errorMessage } from "../http/errors";
import type { TagService } from "../media/tags";
import { metadataToTags } from "../media/tags";
import { runProcess } from "../util/process";
import type { ArtifactManager, DuplicatePolicy } from "./artifacts";
import { artifactsDir } from "./artifacts";
import type { BuiltinAction } from "./schema";
import type { ArtifactRow, RunStore } from "./store";
import type { TrackMetadata } from "./types";

export interface BuiltinContext {
  runId: string;
  with: Record<string, unknown>;
  signal: AbortSignal;
  log: (stream: "stdout" | "stderr", line: string) => void;
  progress: (percent: number) => void;
  /** Switches the run to `importing` for the navidrome-import action. */
  setImporting: () => void;
}

export interface BuiltinDeps {
  config: Config;
  store: RunStore;
  artifacts: ArtifactManager;
  tags: TagService;
}

/** The `with:` keys each builtin reads (workflow editors offer them). */
export const BUILTIN_WITH_KEYS: Record<BuiltinAction, string[]> = {
  "ffmpeg-transcode": ["input", "format", "bitrate"],
  "metadata-normalize": ["input", "album", "album_artist", "embed_artwork"],
  "lyrics-fetch": ["input", "overwrite"],
  replaygain: ["input", "reference_lufs"],
  "navidrome-import": ["input", "on_duplicate", "naming_template"],
};

/**
 * Records the run's library naming template from a navidrome-import step's
 * `with.naming_template` (blank: the global one). The engine calls this for
 * a skipped import step too, so a later manual commit lands in the same place.
 * Paths stay inside `MUSIC_DIR`: tokens are sanitized and `resolveWithin`
 * rejects anything that leaves it.
 */
export function recordNamingTemplate(
  store: RunStore,
  runId: string,
  withValues: Record<string, unknown>,
) {
  const value = withValues.naming_template;
  const template = typeof value === "string" ? value.trim() : "";
  store.setRunNamingTemplate(runId, template || null);
}

const TRANSCODE: Record<string, { ext: string; args: string[] }> = {
  flac: { ext: ".flac", args: ["-c:a", "flac"] },
  alac: { ext: ".m4a", args: ["-c:a", "alac"] },
  mp3: { ext: ".mp3", args: ["-c:a", "libmp3lame"] },
  aac: { ext: ".m4a", args: ["-c:a", "aac"] },
  opus: { ext: ".opus", args: ["-c:a", "libopus"] },
  vorbis: { ext: ".ogg", args: ["-c:a", "libvorbis"] },
};

/**
 * Builtins work on the run's staged artifacts: every artifact by default, or
 * only the one whose path equals `with.input`.
 */
function targets(deps: BuiltinDeps, context: BuiltinContext): ArtifactRow[] {
  const rows = deps.store
    .artifactRows(context.runId)
    .filter((row) => !row.committed_path);
  const input = context.with.input;
  if (typeof input !== "string" || input.trim() === "") return rows;
  const wanted = input
    .split("\n")
    .map((line) => path.resolve(line.trim()))
    .filter(Boolean);
  return rows.filter((row) => wanted.includes(path.resolve(row.file_path)));
}

export async function runBuiltin(
  action: BuiltinAction,
  deps: BuiltinDeps,
  context: BuiltinContext,
): Promise<Record<string, unknown>> {
  const rows = targets(deps, context);
  switch (action) {
    case "metadata-normalize":
      return normalize(deps, context, rows);
    case "ffmpeg-transcode":
      return transcode(deps, context, rows);
    case "lyrics-fetch":
      return fetchLyrics(deps, context, rows);
    case "replaygain":
      return replaygain(deps, context, rows);
    case "navidrome-import":
      return navidromeImport(deps, context);
  }
}

function outputsFor(deps: BuiltinDeps, runId: string, rows: ArtifactRow[]) {
  const latest = deps.store
    .artifactRows(runId)
    .filter((row) => rows.some((r) => r.id === row.id));
  return {
    audio_path: latest[0]?.file_path ?? "",
    audio_paths: latest.map((row) => row.file_path).join("\n"),
    count: latest.length,
  };
}

async function normalize(
  deps: BuiltinDeps,
  context: BuiltinContext,
  rows: ArtifactRow[],
) {
  const canWrite = await deps.tags.available();
  if (!canWrite) {
    context.log(
      "stderr",
      "python3 + mutagen missing: tags are kept in the run only",
    );
  }
  for (const [index, row] of rows.entries()) {
    const metadata = JSON.parse(row.metadata) as TrackMetadata;
    const stem = path.basename(row.filename, path.extname(row.filename));
    const cleanedStem = stem.replace(/\s*\[[\w-]{6,}\]$/, "").trim();
    const next: TrackMetadata = { ...metadata };
    if (!next.title) {
      const split = /^(.+?)\s+-\s+(.+)$/.exec(cleanedStem);
      if (split && !next.artist) {
        next.artist = split[1];
        next.title = split[2];
      } else {
        next.title = cleanedStem;
      }
    }
    for (const key of [
      "title",
      "artist",
      "album",
      "albumArtist",
      "genre",
    ] as const) {
      const value = next[key];
      if (typeof value === "string")
        next[key] = value.replace(/\s+/g, " ").trim() || null;
    }
    if (typeof context.with.album === "string" && context.with.album)
      next.album = context.with.album;
    if (
      typeof context.with.album_artist === "string" &&
      context.with.album_artist
    ) {
      next.albumArtist = context.with.album_artist;
    }
    if (!next.albumArtist && next.artist) next.albumArtist = next.artist;
    if (canWrite) {
      await deps.tags.write(row.file_path, { tags: metadataToTags(next) });
      if (row.artwork_path && context.with.embed_artwork !== false) {
        await deps.tags
          .setCover(row.file_path, row.artwork_path)
          .catch((error) =>
            context.log(
              "stderr",
              `could not embed artwork: ${errorMessage(error)}`,
            ),
          );
      }
    }
    deps.store.updateArtifact(row.id, { metadata: JSON.stringify(next) });
    context.log("stdout", `normalized ${row.filename}`);
    context.progress(Math.round(((index + 1) / rows.length) * 100));
  }
  return outputsFor(deps, context.runId, rows);
}

async function transcode(
  deps: BuiltinDeps,
  context: BuiltinContext,
  rows: ArtifactRow[],
) {
  const format = String(context.with.format ?? "flac");
  const preset = TRANSCODE[format];
  if (!preset) throw new Error(`Unsupported transcode format ${format}`);
  const bitrate = context.with.bitrate;
  const bitrateArgs =
    typeof bitrate === "string" && /^\d{2,4}k$/.test(bitrate)
      ? ["-b:a", bitrate]
      : [];
  for (const [index, row] of rows.entries()) {
    const stem = path.basename(row.filename, path.extname(row.filename));
    const output = path.join(
      artifactsDir(deps.config, context.runId),
      `${stem}.transcoding${preset.ext}`,
    );
    const duration = row.duration_sec ?? 0;
    const result = await runProcess(
      [
        deps.config.tools.ffmpeg,
        "-hide_banner",
        "-nostdin",
        "-y",
        "-i",
        row.file_path,
        "-map",
        "0:a:0",
        "-map_metadata",
        "0",
        ...preset.args,
        ...bitrateArgs,
        "-progress",
        "pipe:1",
        "-nostats",
        output,
      ],
      {
        signal: context.signal,
        onStdoutLine: (line) => {
          const match = /^out_time_us=(\d+)/.exec(line);
          if (match && duration > 0) {
            const done = Number(match[1]) / 1_000_000 / duration;
            context.progress(
              Math.round(((index + Math.min(done, 1)) / rows.length) * 100),
            );
          }
        },
        onStderrLine: (line) => context.log("stderr", line),
      },
    );
    if (result.exitCode !== 0) {
      await rm(output, { force: true });
      throw new Error(`ffmpeg exited with code ${result.exitCode}`);
    }
    const final = path.join(path.dirname(output), `${stem}${preset.ext}`);
    if (path.resolve(final) !== path.resolve(row.file_path)) {
      await rm(row.file_path, { force: true });
    }
    await rename(output, final);
    await deps.artifacts.refresh(row, final);
    context.log(
      "stdout",
      `transcoded ${row.filename} → ${path.basename(final)}`,
    );
  }
  return outputsFor(deps, context.runId, rows);
}

async function fetchLyrics(
  deps: BuiltinDeps,
  context: BuiltinContext,
  rows: ArtifactRow[],
) {
  const overwrite = context.with.overwrite === true;
  let found = 0;
  for (const [index, row] of rows.entries()) {
    const metadata = JSON.parse(row.metadata) as TrackMetadata;
    if (metadata.lyrics && !overwrite) continue;
    if (!metadata.title || !metadata.artist) {
      context.log(
        "stderr",
        `${row.filename}: needs title and artist to look up lyrics`,
      );
      continue;
    }
    const url = new URL("https://lrclib.net/api/get");
    url.searchParams.set("track_name", metadata.title);
    url.searchParams.set("artist_name", metadata.artist);
    if (metadata.album) url.searchParams.set("album_name", metadata.album);
    if (row.duration_sec)
      url.searchParams.set("duration", String(Math.round(row.duration_sec)));
    try {
      const response = await fetch(url, {
        signal: AbortSignal.any([context.signal, AbortSignal.timeout(15_000)]),
        headers: {
          "User-Agent":
            "aonsoku-companion (https://github.com/realtvop/aonsoku)",
        },
      });
      if (response.status === 404) {
        context.log("stdout", `${row.filename}: no lyrics found`);
        continue;
      }
      if (!response.ok) throw new Error(`HTTP ${response.status}`);
      const body = (await response.json()) as {
        syncedLyrics?: string | null;
        plainLyrics?: string | null;
      };
      const lyrics = body.syncedLyrics || body.plainLyrics;
      if (!lyrics) continue;
      if (await deps.tags.available())
        await deps.tags.write(row.file_path, { lyrics });
      deps.store.updateArtifact(row.id, {
        metadata: JSON.stringify({ ...metadata, lyrics }),
      });
      found += 1;
      context.log(
        "stdout",
        `${row.filename}: ${body.syncedLyrics ? "synced" : "plain"} lyrics added`,
      );
    } catch (error) {
      if (context.signal.aborted) throw error;
      context.log(
        "stderr",
        `${row.filename}: lyrics lookup failed (${errorMessage(error)})`,
      );
    }
    context.progress(Math.round(((index + 1) / rows.length) * 100));
  }
  return { ...outputsFor(deps, context.runId, rows), lyrics_found: found };
}

async function replaygain(
  deps: BuiltinDeps,
  context: BuiltinContext,
  rows: ArtifactRow[],
) {
  const reference = Number(context.with.reference_lufs ?? -18);
  for (const [index, row] of rows.entries()) {
    let integrated: number | null = null;
    let peak: number | null = null;
    const result = await runProcess(
      [
        deps.config.tools.ffmpeg,
        "-hide_banner",
        "-nostdin",
        "-i",
        row.file_path,
        "-map",
        "0:a:0",
        "-af",
        "ebur128=peak=true:framelog=quiet",
        "-f",
        "null",
        "-",
      ],
      {
        signal: context.signal,
        onStderrLine: (line) => {
          const i = /^\s*I:\s+(-?[\d.]+) LUFS/.exec(line);
          if (i) integrated = Number(i[1]);
          const p = /^\s*Peak:\s+(-?[\d.]+) dBFS/.exec(line);
          if (p) peak = Number(p[1]);
        },
      },
    );
    if (result.exitCode !== 0 || integrated === null) {
      throw new Error(`ffmpeg loudness analysis failed for ${row.filename}`);
    }
    const gain = (reference - integrated).toFixed(2);
    const linearPeak = peak === null ? null : (10 ** (peak / 20)).toFixed(6);
    await deps.tags.write(row.file_path, {
      replaygain: {
        track_gain: `${gain} dB`,
        track_peak: linearPeak,
      },
    });
    context.log("stdout", `${row.filename}: ${integrated} LUFS → ${gain} dB`);
    context.progress(Math.round(((index + 1) / rows.length) * 100));
  }
  return outputsFor(deps, context.runId, rows);
}

async function navidromeImport(deps: BuiltinDeps, context: BuiltinContext) {
  const policy = String(context.with.on_duplicate ?? "skip");
  const onDuplicate: DuplicatePolicy =
    policy === "overwrite" || policy === "rename" ? policy : "skip";
  recordNamingTemplate(deps.store, context.runId, context.with);
  context.setImporting();
  const input = context.with.input;
  const ids =
    typeof input === "string" && input.trim() !== ""
      ? targets(deps, context).map((row) => row.id)
      : null;
  const result = await deps.artifacts.commit(context.runId, ids, onDuplicate);
  for (const item of result.imported)
    context.log("stdout", `imported ${item.relativePath}`);
  for (const item of result.skipped) {
    context.log(
      "stderr",
      `skipped ${item.relativePath ?? item.artifactId}: ${item.reason}`,
    );
  }
  context.progress(100);
  return {
    imported: result.imported.length,
    skipped: result.skipped.length,
    scan_triggered: result.scanTriggered,
  };
}
