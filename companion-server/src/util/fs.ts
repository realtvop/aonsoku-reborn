import { copyFile, mkdir, rename, rm, stat, unlink } from "node:fs/promises";
import path from "node:path";
import { randomToken } from "./ids";

export async function exists(target: string): Promise<boolean> {
  try {
    await stat(target);
    return true;
  } catch {
    return false;
  }
}

/**
 * Moves a file atomically. On the same volume this is a single `rename`.
 * Across volumes (`EXDEV`) the file is first copied to a temporary name in the
 * destination directory and then renamed over the destination, so readers
 * such as Navidrome never see a partial file.
 */
export async function moveFileAtomic(source: string, destination: string) {
  await mkdir(path.dirname(destination), { recursive: true });
  try {
    await rename(source, destination);
    return;
  } catch (error) {
    if ((error as NodeJS.ErrnoException).code !== "EXDEV") throw error;
  }
  const temporary = path.join(
    path.dirname(destination),
    `.${path.basename(destination)}.${randomToken(6)}.aonsoku-tmp`,
  );
  try {
    await copyFile(source, temporary);
    await rename(temporary, destination);
  } catch (error) {
    await rm(temporary, { force: true });
    throw error;
  }
  await unlink(source);
}

/** Returns `name`, or `name (2)`, `name (3)`… until it does not exist. */
export async function uniquePath(target: string): Promise<string> {
  if (!(await exists(target))) return target;
  const dir = path.dirname(target);
  const ext = path.extname(target);
  const stem = path.basename(target, ext);
  for (let n = 2; n < 1000; n++) {
    const candidate = path.join(dir, `${stem} (${n})${ext}`);
    if (!(await exists(candidate))) return candidate;
  }
  throw new Error("Could not find a free file name");
}

const AUDIO_EXTENSIONS = new Set([
  ".mp3",
  ".m4a",
  ".mp4",
  ".aac",
  ".flac",
  ".ogg",
  ".oga",
  ".opus",
  ".wav",
  ".aif",
  ".aiff",
  ".wv",
  ".ape",
  ".webm",
  ".mka",
  ".dsf",
]);

export function isAudioFile(name: string): boolean {
  return AUDIO_EXTENSIONS.has(path.extname(name).toLowerCase());
}

const MIME_BY_EXTENSION: Record<string, string> = {
  ".mp3": "audio/mpeg",
  ".m4a": "audio/mp4",
  ".mp4": "audio/mp4",
  ".aac": "audio/aac",
  ".flac": "audio/flac",
  ".ogg": "audio/ogg",
  ".oga": "audio/ogg",
  ".opus": "audio/ogg",
  ".wav": "audio/wav",
  ".aif": "audio/aiff",
  ".aiff": "audio/aiff",
  ".webm": "audio/webm",
  ".mka": "audio/x-matroska",
  ".wv": "audio/x-wavpack",
  ".ape": "audio/x-ape",
  ".dsf": "audio/x-dsf",
  ".jpg": "image/jpeg",
  ".jpeg": "image/jpeg",
  ".png": "image/png",
  ".webp": "image/webp",
  ".lrc": "text/plain; charset=utf-8",
};

export function mimeForPath(name: string): string {
  return (
    MIME_BY_EXTENSION[path.extname(name).toLowerCase()] ??
    "application/octet-stream"
  );
}
