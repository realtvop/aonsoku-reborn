import { realpath } from "node:fs/promises";
import path from "node:path";
import { ApiError } from "../http/errors";

/** True when `child` is `root` itself or lies inside it (both absolute). */
export function isInside(root: string, child: string): boolean {
  const relative = path.relative(root, child);
  return (
    relative === "" ||
    (!relative.startsWith("..") && !path.isAbsolute(relative))
  );
}

/**
 * Resolves a client-supplied relative path under `root`, rejecting absolute
 * paths, NUL bytes and traversal. The deepest existing ancestor is passed
 * through `realpath`, so symlinks cannot lead outside `root` either.
 */
export async function resolveWithin(
  root: string,
  relative: string,
): Promise<string> {
  if (relative.includes("\0")) throw badPath(relative);
  const normalized = relative.replace(/\\/g, "/").trim();
  if (path.isAbsolute(normalized)) throw badPath(relative);
  const realRoot = await realpath(root);
  const target = path.resolve(realRoot, normalized);
  if (!isInside(realRoot, target)) throw badPath(relative);

  let existing = target;
  const missing: string[] = [];
  for (;;) {
    try {
      const real = await realpath(existing);
      if (!isInside(realRoot, real)) throw badPath(relative);
      return path.join(real, ...missing.reverse());
    } catch (error) {
      if (error instanceof ApiError) throw error;
      const parent = path.dirname(existing);
      if (parent === existing) throw badPath(relative);
      missing.push(path.basename(existing));
      existing = parent;
    }
  }
}

/** Verifies that an absolute path produced by a step or plugin stays inside `root`. */
export async function assertInside(root: string, absolute: string) {
  const [realRoot, real] = await Promise.all([
    realpath(root),
    realpath(absolute),
  ]);
  if (!isInside(realRoot, real)) {
    throw new ApiError(403, "FORBIDDEN", "Path escapes its allowed root", {
      path: path.basename(absolute),
    });
  }
  return real;
}

export function toRelative(root: string, absolute: string): string {
  return path.relative(root, absolute).split(path.sep).join("/");
}

function badPath(relative: string) {
  return new ApiError(
    400,
    "INVALID_INPUT",
    "Path is outside the allowed root",
    {
      path: relative,
    },
  );
}

/** Replaces characters that are unsafe in file names on common filesystems. */
export function sanitizeSegment(value: string, fallback = "Unknown"): string {
  const cleaned = value
    // biome-ignore lint/suspicious/noControlCharactersInRegex: strip control characters from file names
    .replace(/[\u0000-\u001f<>:"/\\|?*]/g, "_")
    .replace(/\s+/g, " ")
    .trim()
    .replace(/^\.+/, "_")
    .replace(/[. ]+$/, "");
  const result = cleaned.length > 0 ? cleaned : fallback;
  return truncateUtf8(result, 180);
}

function truncateUtf8(value: string, maxBytes: number): string {
  const encoder = new TextEncoder();
  if (encoder.encode(value).length <= maxBytes) return value;
  let out = "";
  for (const char of value) {
    if (encoder.encode(out + char).length > maxBytes) break;
    out += char;
  }
  return out;
}
