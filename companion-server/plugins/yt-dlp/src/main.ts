/**
 * yt-dlp for the Aonsoku Companion Server: search, instant previews and
 * downloads for YouTube and the other sites yt-dlp supports. It is bundled
 * with the server and is also the reference plugin: see ../README.md.
 */
import { readFile } from "node:fs/promises";
import path from "node:path";
import { type Channel, ManagedYtDlp } from "./binary";
import {
  type CallContext,
  type InitializeParams,
  PluginError,
  reportStatus,
  runPlugin,
} from "./protocol";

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
const PREVIEW_CACHE_MS = 10 * 60_000;
/** Longest wait for a stream to become available; YouTube asks about 5 s. */
const MAX_AVAILABLE_WAIT_MS = 15_000;
/**
 * YouTube changes its player often, and an older yt-dlp can no longer solve
 * its JS challenges; yt-dlp itself warns past this age.
 */
const STALE_AFTER_DAYS = 90;
const UPDATE_HINT =
  "Update yt-dlp: this usually means it can no longer solve YouTube's player challenges.";

interface Settings {
  /** Path of the uploaded cookies.txt, or null. */
  cookies: string | null;
  proxy: string | null;
  sponsorblock: boolean;
  channel: Channel;
  autoUpdate: boolean;
}

/**
 * A command and extra arguments come only from the environment
 * (`YTDLP_BIN`, `YTDLP_ARGS`, set by the operator), never from settings:
 * yt-dlp options such as `--exec` run commands, and the app must not be
 * able to run commands on the server. Without `YTDLP_BIN` the plugin runs
 * the yt-dlp it downloads and updates itself (./binary.ts), and a yt-dlp on
 * PATH only until that is installed.
 */
const pinnedBinary = process.env.YTDLP_BIN?.trim() || null;
const extraArgs = splitArgs(process.env.YTDLP_ARGS);
const managed = new ManagedYtDlp();

let settings: Settings = {
  cookies: null,
  proxy: null,
  sponsorblock: false,
  channel: "stable",
  autoUpdate: true,
};
const thumbnails = new Map<string, string>();
const previews = new Map<string, { location: unknown; expires: number }>();
/** Previews being resolved; a player asks for one song several times. */
const resolving = new Map<string, Promise<unknown>>();

function splitArgs(value: unknown): string[] {
  return typeof value === "string" && value.trim()
    ? value.trim().split(/\s+/)
    : [];
}

/** Only proxy URLs; anything else is ignored rather than passed on. */
function proxyUrl(value: unknown): string | null {
  if (typeof value !== "string" || !value.trim()) return null;
  try {
    const url = new URL(value.trim());
    return [
      "http:",
      "https:",
      "socks4:",
      "socks4a:",
      "socks5:",
      "socks5h:",
    ].includes(url.protocol)
      ? url.toString()
      : null;
  } catch {
    return null;
  }
}

async function configure(params: InitializeParams) {
  const values = params.settings ?? {};
  settings = {
    cookies: typeof values.cookies === "string" ? values.cookies : null,
    proxy: proxyUrl(values.proxy),
    sponsorblock: values.sponsorblock === true,
    channel: values.channel === "nightly" ? "nightly" : "stable",
    autoUpdate: values.auto_update !== false,
  };
  if (pinnedBinary) return;
  managed.onChange = () => {
    health()
      .then((result) => reportStatus(result.status, result.message))
      .catch(() => {});
  };
  await managed
    .configure(params.dataDir, {
      channel: settings.channel,
      autoUpdate: settings.autoUpdate,
      proxy: settings.proxy,
    })
    .catch((error) => console.error(`yt-dlp folder: ${error}`));
  // Installs or updates in the background; calls do not wait for it.
  managed.maintain();
}

/** Flags every yt-dlp call gets: no user config, extra args, sign-in. */
function common(): string[] {
  return [
    "--ignore-config",
    "--no-warnings",
    ...extraArgs,
    ...(settings.cookies ? ["--cookies", settings.cookies] : []),
    ...(settings.proxy ? ["--proxy", settings.proxy] : []),
  ];
}

interface Result {
  exitCode: number;
  stdout: string;
  stderr: string;
}

interface Binary {
  command: string;
  /** `pinned`: YTDLP_BIN; `managed`: ./binary.ts; `system`: on PATH. */
  source: "pinned" | "managed" | "system";
  /** The managed install's folder, version and channel. */
  dir?: string;
  version?: string;
  channel?: Channel;
}

function currentBinary(): Binary | null {
  if (pinnedBinary) return { command: pinnedBinary, source: "pinned" };
  const installed = managed.executable();
  if (installed) {
    return {
      command: installed.path,
      source: "managed",
      dir: installed.dir,
      version: installed.version,
      channel: installed.channel,
    };
  }
  const system = Bun.which("yt-dlp");
  return system ? { command: system, source: "system" } : null;
}

/**
 * The yt-dlp to run. Downloads (`wait`) wait for a first install in
 * progress; searches and previews fail at once with its progress.
 */
async function binaryFor(wait: boolean, signal?: AbortSignal) {
  let binary = currentBinary();
  if (binary?.source === "managed") return binary;
  managed.maintain();
  if (!binary && wait && managed.configured && managed.asset) {
    await managed.ready(signal).catch((error) => {
      if (signal?.aborted) throw new PluginError("CANCELLED", "Cancelled");
      throw new PluginError("UNAVAILABLE", String(error.message ?? error));
    });
    binary = currentBinary();
  }
  if (binary) return binary;
  throw new PluginError(
    "UNAVAILABLE",
    managed.progress() ??
      managed.failure() ??
      (managed.asset
        ? "yt-dlp is not installed yet"
        : managed.unsupportedMessage()),
  );
}

/**
 * Runs yt-dlp from an argument array (never a shell). The managed build
 * also gets the Bun running this plugin as its JavaScript runtime, which
 * YouTube's player challenges need (unless YTDLP_ARGS chooses one).
 */
async function ytDlp(
  args: string[],
  options: {
    signal?: AbortSignal;
    timeoutMs?: number;
    cwd?: string;
    onLine?: (stream: "stdout" | "stderr", line: string) => void;
    /** Wait for a first install of yt-dlp that is in progress. */
    wait?: boolean;
  } = {},
): Promise<Result> {
  const binary = await binaryFor(options.wait === true, options.signal);
  const runtime =
    binary.source === "managed" &&
    !extraArgs.some((arg) => arg.startsWith("--js-runtimes"))
      ? ["--js-runtimes", `bun:${process.execPath}`]
      : [];
  const release = binary.dir ? managed.use(binary.dir) : () => {};
  let child: ReturnType<typeof Bun.spawn<"ignore", "pipe", "pipe">>;
  try {
    child = Bun.spawn([binary.command, ...runtime, ...args], {
      cwd: options.cwd,
      stdin: "ignore",
      stdout: "pipe",
      stderr: "pipe",
    });
  } catch {
    release();
    throw new PluginError(
      "UNAVAILABLE",
      `${binary.command} is not installed or not on PATH`,
    );
  }
  child.exited.finally(release);
  const kill = () => child.kill();
  options.signal?.addEventListener("abort", kill, { once: true });
  const timer = options.timeoutMs ? setTimeout(kill, options.timeoutMs) : null;
  const read = async (
    stream: ReadableStream<Uint8Array>,
    name: "stdout" | "stderr",
  ) => {
    let text = "";
    let partial = "";
    const decoder = new TextDecoder();
    for await (const chunk of stream) {
      const piece = decoder.decode(chunk, { stream: true });
      text += piece;
      if (options.onLine) {
        const lines = (partial + piece).split(/\r?\n|\r/);
        partial = lines.pop() ?? "";
        for (const line of lines) if (line.trim()) options.onLine(name, line);
      }
    }
    if (options.onLine && partial.trim()) options.onLine(name, partial);
    return text;
  };
  const [stdout, stderr, exitCode] = await Promise.all([
    read(child.stdout, "stdout"),
    read(child.stderr, "stderr"),
    child.exited,
  ]);
  if (timer) clearTimeout(timer);
  options.signal?.removeEventListener("abort", kill);
  if (options.signal?.aborted) throw new PluginError("CANCELLED", "Cancelled");
  return { exitCode, stdout, stderr };
}

function lastLine(text: string) {
  return (
    text
      .split("\n")
      .map((line) => line.trim())
      .filter(Boolean)
      .pop()
      ?.replace(/^ERROR:\s*/, "") ?? ""
  );
}

/** Days since a yt-dlp release, from its YYYY.MM.DD version, or null. */
function releaseAgeDays(version: string): number | null {
  const match = /^(\d{4})\.(\d{2})\.(\d{2})/.exec(version.trim());
  if (!match) return null;
  const released = Date.UTC(
    Number(match[1]),
    Number(match[2]) - 1,
    Number(match[3]),
  );
  return Math.floor((Date.now() - released) / 86_400_000);
}

/**
 * The message for a failed call. When yt-dlp cannot solve YouTube's player
 * challenges it gets no formats, and YouTube's reason is a vague "The page
 * needs to be reloaded" (the solver warnings are hidden by --no-warnings).
 */
function failure(stderr: string, fallback: string) {
  const message = lastLine(stderr) || fallback;
  if (!/page needs to be reloaded|challenge solving failed/i.test(message)) {
    return message;
  }
  // A newer yt-dlp usually solves the new challenge: look for one now.
  managed.maintain(true);
  return `${message} ${UPDATE_HINT}`;
}

/** Turns an external id back into a URL yt-dlp accepts. */
function target(externalId: string): string {
  if (YOUTUBE_ID.test(externalId)) {
    return `https://www.youtube.com/watch?v=${externalId}`;
  }
  let url: URL;
  try {
    url = new URL(externalId);
  } catch {
    throw new PluginError("INVALID_INPUT", "Unknown external id");
  }
  if (url.protocol !== "https:" && url.protocol !== "http:") {
    throw new PluginError(
      "INVALID_INPUT",
      "Only http(s) sources are supported",
    );
  }
  return url.toString();
}

interface Entry {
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
  /** Unix seconds from which the site serves the stream; 403 before it. */
  available_at?: number;
  requested_downloads?: Stream[];
  requested_formats?: Stream[];
}

type Stream = Pick<Entry, "url" | "http_headers" | "available_at">;

function toItem(entry: Entry) {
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
  if (!externalId) return null;
  const thumbnail =
    entry.thumbnail ??
    [...(entry.thumbnails ?? [])]
      .sort((a, b) => (b.height ?? 0) - (a.height ?? 0))
      .find((t) => t.url)?.url ??
    (isYoutube ? `https://i.ytimg.com/vi/${entry.id}/hqdefault.jpg` : null);
  if (thumbnail) remember(externalId, thumbnail);
  return {
    externalId,
    type: "track",
    title: entry.track ?? entry.title ?? "Untitled",
    artist:
      entry.artist ?? entry.creator ?? entry.channel ?? entry.uploader ?? null,
    album: entry.album ?? null,
    durationSec:
      typeof entry.duration === "number" ? Math.round(entry.duration) : null,
    artworkUrl: thumbnail,
    sourceUrl,
    qualityHint: isYoutube ? "opus-160k" : null,
    supportsInstantPreview: true,
  };
}

function remember(externalId: string, thumbnail: string) {
  thumbnails.set(externalId, thumbnail);
  if (thumbnails.size > 2000) {
    const oldest = thumbnails.keys().next().value;
    if (oldest) thumbnails.delete(oldest);
  }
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

/**
 * Which yt-dlp runs and its version, a download or update in progress, and
 * the sign-in. The server asks every five minutes, which also drives the
 * managed install's update checks.
 */
async function health(): Promise<{
  status: "healthy" | "degraded" | "unavailable";
  message: string;
}> {
  managed.maintain();
  const binary = currentBinary();
  if (!binary) {
    if (!managed.configured) {
      return { status: "unavailable", message: "yt-dlp is not installed" };
    }
    if (!managed.asset) {
      return { status: "unavailable", message: managed.unsupportedMessage() };
    }
    const progress = managed.progress();
    const failed = managed.failure();
    return progress || !failed
      ? { status: "degraded", message: progress ?? "Installing yt-dlp" }
      : { status: "unavailable", message: failed };
  }
  let version = binary.version ?? null;
  if (!version) {
    try {
      const result = await ytDlp(["--version"], { timeoutMs: 15_000 });
      if (result.exitCode !== 0) {
        return { status: "unavailable", message: "yt-dlp --version failed" };
      }
      version = result.stdout.trim();
    } catch (error) {
      return {
        status: "unavailable",
        message: error instanceof Error ? error.message : String(error),
      };
    }
  }
  const source =
    binary.source === "pinned"
      ? " (YTDLP_BIN)"
      : binary.source === "system"
        ? " (PATH)"
        : binary.channel === "nightly"
          ? " (nightly)"
          : "";
  const signIn = settings.cookies
    ? "signed in with cookies.txt"
    : "not signed in";
  const notice = binary.source === "pinned" ? null : managed.notice();
  const age = releaseAgeDays(version);
  const stale = age !== null && age > STALE_AFTER_DAYS;
  const parts = [
    stale
      ? `yt-dlp ${version}${source} is ${age} days old; YouTube may refuse it. Update yt-dlp`
      : `yt-dlp ${version}${source}`,
    notice,
    signIn,
  ];
  return {
    status: stale ? "degraded" : "healthy",
    message: parts.filter(Boolean).join(" · "),
  };
}

async function search(params: Record<string, unknown>, context: CallContext) {
  if (params.type !== "track") return { items: [] };
  const query = String(params.query ?? "").trim();
  const limit = Math.min(Math.max(Number(params.limit) || 20, 1), 50);
  const isUrl = /^https?:\/\//i.test(query);
  const result = await ytDlp(
    [
      "--dump-json",
      "--flat-playlist",
      "--skip-download",
      ...common(),
      "--playlist-end",
      String(limit),
      "--",
      isUrl ? target(query) : `ytsearch${limit}:${query}`,
    ],
    { signal: context.signal, timeoutMs: 30_000 },
  );
  if (result.exitCode !== 0) {
    throw new PluginError(
      "SEARCH_FAILED",
      failure(result.stderr, "yt-dlp search failed"),
    );
  }
  const items = [];
  for (const line of result.stdout.split("\n")) {
    if (!line.trim()) continue;
    try {
      const item = toItem(JSON.parse(line) as Entry);
      if (item) items.push(item);
    } catch {
      // Skip lines yt-dlp could not describe.
    }
  }
  return { items: items.slice(0, limit) };
}

async function preview(params: Record<string, unknown>, context: CallContext) {
  const externalId = String(params.externalId ?? "");
  const cached = previews.get(externalId);
  if (cached && cached.expires > Date.now()) return cached.location;
  // Shared, so a caller that goes away does not end it for the others.
  let pending = resolving.get(externalId);
  if (!pending) {
    pending = resolvePreview(externalId).finally(() =>
      resolving.delete(externalId),
    );
    resolving.set(externalId, pending);
  }
  const { signal } = context;
  return Promise.race([
    pending,
    new Promise<never>((_, reject) => {
      const cancel = () => reject(new PluginError("CANCELLED", "Cancelled"));
      if (signal.aborted) cancel();
      else signal.addEventListener("abort", cancel, { once: true });
    }),
  ]);
}

async function resolvePreview(externalId: string) {
  const result = await ytDlp(
    [
      "-J",
      "--no-playlist",
      ...common(),
      "-f",
      "bestaudio[protocol^=http]/bestaudio/best",
      "--",
      target(externalId),
    ],
    { timeoutMs: 45_000 },
  );
  if (result.exitCode !== 0) {
    throw new PluginError(
      "PREVIEW_FAILED",
      failure(result.stderr, "yt-dlp could not resolve a preview"),
    );
  }
  const info = JSON.parse(result.stdout) as Entry;
  const format =
    info.requested_downloads?.[0] ?? info.requested_formats?.[0] ?? info;
  const url = format.url ?? info.url;
  if (!url)
    throw new PluginError("PREVIEW_FAILED", "yt-dlp returned no stream URL");
  const location = {
    url,
    headers: format.http_headers ?? info.http_headers ?? {},
    mimeType: mimeForExt(info.ext),
  };
  const wait =
    (format.available_at ?? info.available_at ?? 0) * 1000 - Date.now();
  if (wait > 0) await Bun.sleep(Math.min(wait, MAX_AVAILABLE_WAIT_MS));
  previews.set(externalId, {
    location,
    expires: Date.now() + PREVIEW_CACHE_MS,
  });
  if (info.thumbnail) remember(externalId, info.thumbnail);
  return location;
}

function artwork(params: Record<string, unknown>) {
  const externalId = String(params.externalId ?? "");
  const known = thumbnails.get(externalId);
  if (known) return { url: known };
  if (YOUTUBE_ID.test(externalId)) {
    return { url: `https://i.ytimg.com/vi/${externalId}/hqdefault.jpg` };
  }
  return null;
}

async function download(params: Record<string, unknown>, context: CallContext) {
  const input = (params.params ?? {}) as Record<string, unknown>;
  const workDir = String(params.workDir ?? "");
  const rawUrl = input.url;
  if (typeof rawUrl !== "string" || rawUrl.trim() === "") {
    throw new PluginError("INVALID_INPUT", "The yt-dlp step needs `with.url`");
  }
  const format = String(input.audio_format ?? "best");
  if (!AUDIO_FORMATS.has(format)) {
    throw new PluginError(
      "INVALID_INPUT",
      `Unsupported audio_format ${format}`,
    );
  }
  const playlist = input.playlist === true || input.playlist === "true";
  if (!currentBinary()) {
    context.log("stdout", managed.progress() ?? "Installing yt-dlp");
  }
  const filesList = path.join(workDir, ".yt-dlp-files.txt");
  const infoList = path.join(workDir, ".yt-dlp-info.jsonl");
  const result = await ytDlp(
    [
      ...common(),
      "--newline",
      "-f",
      "bestaudio/best",
      "-x",
      "--audio-format",
      format,
      "--embed-metadata",
      "--embed-thumbnail",
      "--convert-thumbnails",
      "jpg",
      ...(settings.sponsorblock
        ? ["--sponsorblock-remove", "music_offtopic,intro,outro,selfpromo"]
        : []),
      playlist ? "--yes-playlist" : "--no-playlist",
      "-o",
      path.join(
        workDir,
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
      "--",
      target(rawUrl.trim()),
    ],
    {
      cwd: workDir,
      signal: context.signal,
      wait: true,
      onLine: (stream, line) => {
        const match = /\[download\]\s+([\d.]+)%/.exec(line);
        if (match) context.progress(Math.min(99, Number(match[1])));
        context.log(stream, line);
      },
    },
  );
  if (result.exitCode !== 0) {
    throw new PluginError(
      "DOWNLOAD_FAILED",
      failure(result.stderr, `yt-dlp exited with code ${result.exitCode}`),
    );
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
  if (paths.length === 0)
    throw new PluginError("DOWNLOAD_FAILED", "yt-dlp produced no files");
  return {
    files: paths.map((file, index) => {
      const info = infos[index] ?? {};
      const year =
        num(info.release_year) ??
        (typeof info.upload_date === "string"
          ? num(info.upload_date.slice(0, 4))
          : null);
      const id = str(info.id);
      return {
        path: file,
        externalId:
          id && YOUTUBE_ID.test(id) ? id : (str(info.webpage_url) ?? undefined),
        sourceUrl: str(info.webpage_url) ?? undefined,
        artworkUrl: str(info.thumbnail) ?? undefined,
        metadata: {
          title: str(info.track) ?? str(info.title),
          artist:
            str(info.artist) ??
            str(info.creator) ??
            str(info.channel) ??
            str(info.uploader),
          album: str(info.album),
          albumArtist: str(info.album_artist),
          trackNumber: num(info.track_number),
          discNumber: num(info.disc_number),
          year,
          genre: str(info.genre),
        },
      };
    }),
  };
}

/**
 * The "Check YouTube sign-in" button: lists one entry of the watch history,
 * which YouTube only serves to a signed-in account.
 */
async function checkSignIn(context: CallContext) {
  if (!settings.cookies) {
    return { ok: false, message: "No cookies.txt uploaded yet." };
  }
  const result = await ytDlp(
    [
      "-J",
      "--flat-playlist",
      "--playlist-end",
      "1",
      ...common(),
      "--",
      "https://www.youtube.com/feed/history",
    ],
    { signal: context.signal, timeoutMs: 60_000 },
  );
  return result.exitCode === 0
    ? { ok: true, message: "Signed in: YouTube accepted the cookies." }
    : {
        ok: false,
        message:
          lastLine(result.stderr) ||
          "YouTube did not accept the cookies. Export them again.",
      };
}

/** The server gives an action two minutes; a slow download goes on. */
const ACTION_WAIT_MS = 100_000;

/**
 * The "Update yt-dlp" and "Reinstall yt-dlp" buttons: installs the newest
 * release of the chosen channel (again, for a reinstall).
 */
async function updateYtDlp(force: boolean) {
  if (pinnedBinary) {
    return {
      ok: false,
      message: "yt-dlp comes from YTDLP_BIN on the server; update it there.",
    };
  }
  if (!managed.configured) {
    return { ok: false, message: "yt-dlp's folder could not be created." };
  }
  if (!managed.asset) {
    return { ok: false, message: managed.unsupportedMessage() };
  }
  const job = managed.update(force).then(
    (result) => ({ result, error: null }),
    (error: unknown) => ({
      result: null,
      error: error instanceof Error ? error.message : String(error),
    }),
  );
  let timer: ReturnType<typeof setTimeout> | undefined;
  const outcome = await Promise.race([
    job,
    new Promise<null>((resolve) => {
      timer = setTimeout(() => resolve(null), ACTION_WAIT_MS);
    }),
  ]);
  clearTimeout(timer);
  if (!outcome) {
    return {
      ok: true,
      message: `${managed.progress() ?? "Updating yt-dlp"}; it is used once ready.`,
    };
  }
  if (!outcome.result) {
    return { ok: false, message: `Could not update yt-dlp: ${outcome.error}` };
  }
  const { from, version, changed } = outcome.result;
  if (!changed)
    return { ok: true, message: `yt-dlp ${version} is up to date.` };
  return {
    ok: true,
    message: !from
      ? `Installed yt-dlp ${version}.`
      : from === version
        ? `Reinstalled yt-dlp ${version}.`
        : `Updated yt-dlp ${from} → ${version}.`,
  };
}

await runPlugin({
  initialize: configure,
  health,
  search,
  preview,
  artwork,
  download,
  action: (params, context) => {
    if (params.action === "check_sign_in") return checkSignIn(context);
    if (params.action === "update_yt_dlp") return updateYtDlp(false);
    if (params.action === "reinstall_yt_dlp") return updateYtDlp(true);
    throw new PluginError(
      "NOT_FOUND",
      `Unknown action ${String(params.action)}`,
    );
  },
});
