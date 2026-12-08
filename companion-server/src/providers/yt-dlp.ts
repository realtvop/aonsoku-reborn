import { readFile } from "node:fs/promises";
import path from "node:path";
import type { Config } from "../config";
import { ApiError, errorMessage } from "../http/errors";
import { logger } from "../log";
import { exists } from "../util/fs";
import { ProcessError, runProcess } from "../util/process";
import type {
  DownloadContext,
  DownloadedFile,
  MediaLocation,
  Provider,
  ProviderInfo,
  ProviderStatus,
  SearchItem,
  SearchType,
} from "./types";

const log = logger("yt-dlp");
const YOUTUBE_ID = /^[\w-]{11}$/;
const AUDIO_FORMATS = new Set([
  "best",
  "opus",
  "m4a",
  "mp3",
  "flac",
  "vorbis",
  "wav",
  "aac",
  "alac",
]);

interface YtDlpEntry {
  id?: string;
  title?: string;
  track?: string;
  artist?: string;
  creator?: string;
  album?: string;
  channel?: string;
  uploader?: string;
  duration?: number;
  url?: string;
  webpage_url?: string;
  ie_key?: string;
  extractor_key?: string;
  thumbnail?: string;
  thumbnails?: { url?: string; height?: number }[];
  http_headers?: Record<string, string>;
  ext?: string;
  acodec?: string;
  abr?: number;
  requested_downloads?: {
    url?: string;
    http_headers?: Record<string, string>;
  }[];
  requested_formats?: {
    url?: string;
    http_headers?: Record<string, string>;
    ext?: string;
  }[];
}

/** Turns an external id back into a URL yt-dlp accepts. */
export function ytDlpTarget(externalId: string): string {
  if (YOUTUBE_ID.test(externalId)) {
    return `https://www.youtube.com/watch?v=${externalId}`;
  }
  let url: URL;
  try {
    url = new URL(externalId);
  } catch {
    throw new ApiError(400, "INVALID_INPUT", "Unknown external id");
  }
  if (url.protocol !== "https:" && url.protocol !== "http:") {
    throw new ApiError(
      400,
      "INVALID_INPUT",
      "Only http(s) sources are supported",
    );
  }
  return url.toString();
}

/** The built-in provider: yt-dlp covers YouTube and many other sites. */
export class YtDlpProvider implements Provider {
  readonly id = "yt-dlp";
  readonly recommendedWorkflowId = "yt-dlp-standard";
  #status: ProviderStatus = "unavailable";
  #message: string | null = "Not checked yet";
  #thumbnails = new Map<string, string>();
  #previews = new Map<string, { location: MediaLocation; expires: number }>();

  constructor(private readonly config: Config) {}

  info(): ProviderInfo {
    return {
      id: this.id,
      name: "YouTube / Universal",
      supportsSearch: true,
      supportsInstantPreview: true,
      supportsDownload: true,
      requiresServices: [],
      status: this.#status,
      kind: "builtin",
      message: this.#message,
    };
  }

  get #bin() {
    return this.config.providers.ytDlp.binary;
  }

  async refreshHealth() {
    try {
      const result = await runProcess([this.#bin, "--version"], {
        timeoutMs: 15_000,
      });
      if (result.exitCode === 0) {
        this.#status = "healthy";
        this.#message = `yt-dlp ${result.stdout.trim()}`;
      } else {
        this.#status = "unavailable";
        this.#message = "yt-dlp --version failed";
      }
    } catch (error) {
      this.#status = "unavailable";
      this.#message = `yt-dlp is not installed (${errorMessage(error)})`;
    }
  }

  async #cookieArgs(): Promise<string[]> {
    const file = path.join(this.config.cookiesDir, "yt-dlp.txt");
    return (await exists(file)) ? ["--cookies", file] : [];
  }

  async search(
    query: string,
    options: { type: SearchType; limit: number; signal: AbortSignal },
  ): Promise<SearchItem[]> {
    if (options.type !== "track") return [];
    const limit = Math.min(Math.max(options.limit, 1), 50);
    const isUrl = /^https?:\/\//i.test(query.trim());
    const target = isUrl
      ? ytDlpTarget(query.trim())
      : `ytsearch${limit}:${query}`;
    const result = await runProcess(
      [
        this.#bin,
        "--dump-json",
        "--flat-playlist",
        "--skip-download",
        "--no-warnings",
        "--ignore-config",
        ...this.config.providers.ytDlp.extraArgs,
        "--playlist-end",
        String(limit),
        ...(await this.#cookieArgs()),
        "--",
        target,
      ],
      {
        signal: options.signal,
        timeoutMs: this.config.discovery.searchTimeoutMs,
      },
    );
    if (result.exitCode !== 0) {
      throw new ApiError(502, "UPSTREAM_ERROR", "yt-dlp search failed", {
        stderr: result.stderr.slice(-300),
      });
    }
    const items: SearchItem[] = [];
    for (const line of result.stdout.split("\n")) {
      if (!line.trim()) continue;
      try {
        items.push(this.#toItem(JSON.parse(line) as YtDlpEntry));
      } catch (error) {
        log.debug(`skipping search line: ${errorMessage(error)}`);
      }
    }
    return items.slice(0, limit);
  }

  #toItem(entry: YtDlpEntry): SearchItem {
    const isYoutube =
      (entry.ie_key ?? entry.extractor_key ?? "")
        .toLowerCase()
        .startsWith("youtube") &&
      entry.id !== undefined &&
      YOUTUBE_ID.test(entry.id);
    const sourceUrl =
      entry.webpage_url ??
      (isYoutube
        ? `https://www.youtube.com/watch?v=${entry.id}`
        : (entry.url ?? null));
    const externalId = isYoutube ? (entry.id as string) : (sourceUrl ?? "");
    if (!externalId) throw new Error("entry without id");
    const thumbnail =
      entry.thumbnail ??
      [...(entry.thumbnails ?? [])]
        .sort((a, b) => (b.height ?? 0) - (a.height ?? 0))
        .find((t) => t.url)?.url ??
      (isYoutube ? `https://i.ytimg.com/vi/${entry.id}/hqdefault.jpg` : null);
    if (thumbnail) this.#thumbnails.set(externalId, thumbnail);
    if (this.#thumbnails.size > 2000) {
      const oldest = this.#thumbnails.keys().next().value;
      if (oldest) this.#thumbnails.delete(oldest);
    }
    return {
      externalId,
      type: "track",
      title: entry.track ?? entry.title ?? "Untitled",
      artist:
        entry.artist ??
        entry.creator ??
        entry.channel ??
        entry.uploader ??
        null,
      album: entry.album ?? null,
      durationSec:
        typeof entry.duration === "number" ? Math.round(entry.duration) : null,
      artworkUrl: thumbnail,
      sourceUrl,
      qualityHint: isYoutube ? "opus-160k" : null,
      supportsInstantPreview: true,
    };
  }

  async preview(
    externalId: string,
    signal: AbortSignal,
  ): Promise<MediaLocation> {
    const cached = this.#previews.get(externalId);
    if (cached && cached.expires > Date.now()) return cached.location;
    const result = await runProcess(
      [
        this.#bin,
        "-J",
        "--no-playlist",
        "--no-warnings",
        "--ignore-config",
        ...this.config.providers.ytDlp.extraArgs,
        "-f",
        "bestaudio[protocol^=http]/bestaudio/best",
        ...(await this.#cookieArgs()),
        "--",
        ytDlpTarget(externalId),
      ],
      { signal, timeoutMs: 45_000 },
    );
    if (result.exitCode !== 0) {
      throw new ApiError(
        502,
        "UPSTREAM_ERROR",
        "yt-dlp could not resolve a preview",
        {
          stderr: result.stderr.slice(-300),
        },
      );
    }
    const info = JSON.parse(result.stdout) as YtDlpEntry;
    const format =
      info.requested_downloads?.[0] ?? info.requested_formats?.[0] ?? info;
    const url = format.url ?? info.url;
    if (!url) {
      throw new ApiError(
        502,
        "UPSTREAM_ERROR",
        "yt-dlp returned no stream URL",
      );
    }
    const location: MediaLocation = {
      url,
      headers: format.http_headers ?? info.http_headers ?? {},
      mimeType: mimeForExt(info.ext),
    };
    this.#previews.set(externalId, {
      location,
      expires: Date.now() + this.config.discovery.previewCacheSeconds * 1000,
    });
    if (info.thumbnail) this.#thumbnails.set(externalId, info.thumbnail);
    return location;
  }

  async artwork(externalId: string): Promise<MediaLocation | null> {
    const known = this.#thumbnails.get(externalId);
    if (known) return { url: known };
    if (YOUTUBE_ID.test(externalId)) {
      return { url: `https://i.ytimg.com/vi/${externalId}/hqdefault.jpg` };
    }
    return null;
  }

  async download(context: DownloadContext): Promise<DownloadedFile[]> {
    const rawUrl = context.params.url;
    if (typeof rawUrl !== "string" || rawUrl.trim() === "") {
      throw new ApiError(400, "INVALID_INPUT", "yt-dlp step needs `with.url`");
    }
    const target = ytDlpTarget(rawUrl.trim());
    const format = String(context.params.audio_format ?? "best");
    if (!AUDIO_FORMATS.has(format)) {
      throw new ApiError(
        400,
        "INVALID_INPUT",
        `Unsupported audio_format ${format}`,
      );
    }
    const playlist =
      context.params.playlist === true || context.params.playlist === "true";
    const filesList = path.join(context.workDir, ".yt-dlp-files.txt");
    const infoList = path.join(context.workDir, ".yt-dlp-info.jsonl");
    const args = [
      this.#bin,
      "--ignore-config",
      ...this.config.providers.ytDlp.extraArgs,
      "--newline",
      "--no-warnings",
      "-f",
      "bestaudio/best",
      "-x",
      "--audio-format",
      format,
      "--embed-metadata",
      "--embed-thumbnail",
      "--convert-thumbnails",
      "jpg",
      playlist ? "--yes-playlist" : "--no-playlist",
      "-o",
      path.join(
        context.workDir,
        playlist
          ? "%(playlist_index|0)02d - %(title).150B [%(id)s].%(ext)s"
          : "%(title).150B [%(id)s].%(ext)s",
      ),
      "--print-to-file",
      "after_move:filepath",
      filesList,
      "--print-to-file",
      "after_move:%(.{id,title,track,artist,creator,uploader,channel,album,album_artist,track_number,disc_number,release_year,upload_date,genre,webpage_url,thumbnail})j",
      infoList,
      ...(await this.#cookieArgs()),
      "--",
      target,
    ];
    const onLine = (stream: "stdout" | "stderr") => (line: string) => {
      const match = /\[download\]\s+([\d.]+)%/.exec(line);
      if (match) context.progress(Math.min(99, Number(match[1])));
      context.log(stream, line);
    };
    let result: Awaited<ReturnType<typeof runProcess>>;
    try {
      result = await runProcess(args, {
        cwd: context.workDir,
        signal: context.signal,
        onStdoutLine: onLine("stdout"),
        onStderrLine: onLine("stderr"),
      });
    } catch (error) {
      if (error instanceof ProcessError) throw new Error(error.message);
      throw error;
    }
    if (result.exitCode !== 0) {
      throw new Error(`yt-dlp exited with code ${result.exitCode}`);
    }
    const paths = (await readFile(filesList, "utf8").catch(() => ""))
      .split("\n")
      .map((line) => line.trim())
      .filter(Boolean);
    const infos = (await readFile(infoList, "utf8").catch(() => ""))
      .split("\n")
      .filter((line) => line.trim())
      .map((line) => {
        try {
          return JSON.parse(line) as Record<string, unknown>;
        } catch {
          return {};
        }
      });
    if (paths.length === 0) throw new Error("yt-dlp produced no files");
    return paths.map((file, index) => {
      const info = infos[index] ?? {};
      const year =
        num(info.release_year) ??
        (typeof info.upload_date === "string"
          ? num(info.upload_date.slice(0, 4))
          : null);
      const artist =
        str(info.artist) ??
        str(info.creator) ??
        str(info.channel) ??
        str(info.uploader);
      const id = str(info.id);
      return {
        path: file,
        externalId:
          id && YOUTUBE_ID.test(id) ? id : (str(info.webpage_url) ?? undefined),
        sourceUrl: str(info.webpage_url) ?? undefined,
        artworkUrl: str(info.thumbnail) ?? undefined,
        metadata: {
          title: str(info.track) ?? str(info.title),
          artist,
          album: str(info.album),
          albumArtist: str(info.album_artist),
          trackNumber: num(info.track_number),
          discNumber: num(info.disc_number),
          year,
          genre: str(info.genre),
        },
      };
    });
  }

  dispose() {
    this.#previews.clear();
  }
}

function str(value: unknown): string | null {
  return typeof value === "string" && value.trim() !== "" && value !== "NA"
    ? value
    : null;
}

function num(value: unknown): number | null {
  const parsed =
    typeof value === "number" ? value : Number.parseInt(String(value), 10);
  return Number.isFinite(parsed) ? parsed : null;
}

function mimeForExt(ext: string | undefined): string {
  switch (ext) {
    case "webm":
      return "audio/webm";
    case "m4a":
    case "mp4":
      return "audio/mp4";
    case "mp3":
      return "audio/mpeg";
    case "ogg":
    case "opus":
      return "audio/ogg";
    default:
      return "application/octet-stream";
  }
}
