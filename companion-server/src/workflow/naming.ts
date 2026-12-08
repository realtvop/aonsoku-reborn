import { sanitizeSegment } from "../util/paths";
import type { TrackMetadata } from "./types";

/**
 * Renders the library naming template into a relative path (with `/`
 * separators and the extension appended). Tokens: `{title}`, `{artist}`,
 * `{album}`, `{albumArtist}`, `{year}`, `{genre}`, `{track}` (two digits),
 * `{disc}` (`2-` for discs after the first, otherwise empty).
 */
export function renderNamingTemplate(
  template: string,
  metadata: TrackMetadata,
  extension: string,
  fallbackTitle: string,
): string {
  const artist = metadata.artist?.trim() || "Unknown Artist";
  const values: Record<string, string> = {
    title: metadata.title?.trim() || fallbackTitle,
    artist,
    album: metadata.album?.trim() || "Unknown Album",
    albumArtist: metadata.albumArtist?.trim() || artist,
    year: metadata.year ? String(metadata.year) : "",
    genre: metadata.genre?.trim() || "",
    track:
      metadata.trackNumber && metadata.trackNumber > 0
        ? String(metadata.trackNumber).padStart(2, "0")
        : "",
    disc:
      metadata.discNumber && metadata.discNumber > 1
        ? `${metadata.discNumber}-`
        : "",
  };

  const segments = template
    .replace(/\\/g, "/")
    .split("/")
    .map((segment) =>
      segment.replace(/\{(\w+)\}/g, (_, key: string) =>
        // Values are sanitized per token so they cannot add separators.
        key in values ? sanitizeToken(values[key]) : "",
      ),
    )
    .map((segment) =>
      segment.replace(/^[\s\-–.]+/, "").replace(/[\s\-–]+$/, ""),
    )
    .map((segment, index, all) =>
      // A folder emptied by cleanup keeps its level; the file keeps a name.
      sanitizeSegment(
        segment,
        index === all.length - 1 ? fallbackTitle : "Unknown",
      ),
    );
  const ext = extension.startsWith(".") ? extension : `.${extension}`;
  return `${segments.join("/")}${ext.toLowerCase()}`;
}

function sanitizeToken(value: string): string {
  return value.replace(/[/\\]/g, "_");
}
