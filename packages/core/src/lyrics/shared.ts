import type { CustomLyricsCandidate, LyricsText } from "./models.ts";
import { isCreditsOnlyLyrics } from "./parser.ts";

export {
  LyricsParser,
  LRC_METADATA_REGEX,
  LRC_TIMESTAMP_REGEX,
  buildTranslationMap,
  isCreditsOnlyLyrics,
  parseLrcLines,
  parseStructuredLyrics,
  splitLyricsProvider,
} from "./parser.ts";

export function formatLyrics(text: string): string {
  return text.trim().replaceAll("\r\n", "\n");
}

export function nonemptyLyricsText(value: unknown): string | null {
  return typeof value === "string"
    ? formatLyrics(value).replaceAll("\r", "\n") || null
    : null;
}

export function lyricsText(
  value: unknown,
  romaji?: unknown,
): LyricsText | null {
  const text = nonemptyLyricsText(value);
  return text === null
    ? null
    : { value: text, romaji: nonemptyLyricsText(romaji) };
}

export interface LyricsCandidate {
  id?: string;
  artist?: string;
  title?: string;
  lyrics?: string;
  /** Timestamp-aligned romanization. */
  romaji?: string;
}

export function getCustomLyricsCandidateKey(
  candidate: LyricsCandidate,
  index: number,
): string {
  return (
    candidate.id ||
    `${index}:${candidate.artist || ""}:${candidate.title || ""}`
  );
}

export function getCustomLyricsSongKey(song: {
  artist: string;
  title: string;
  path?: string | null;
  album?: string | null;
}): string {
  return [song.path || "", song.artist, song.title, song.album || ""].join(
    "\u001f",
  );
}

export function readLyricsCandidates(value: unknown): LyricsCandidate[] {
  if (!Array.isArray(value)) return [];
  return value.filter(
    (candidate): candidate is LyricsCandidate =>
      candidate !== null &&
      typeof candidate === "object" &&
      typeof candidate.lyrics === "string" &&
      candidate.lyrics.trim().length > 0 &&
      !isCreditsOnlyLyrics(candidate.lyrics, {
        title: typeof candidate.title === "string" ? candidate.title : "",
        artist: typeof candidate.artist === "string" ? candidate.artist : "",
      }),
  );
}

export function normalizeLyricsCandidates(
  value: unknown,
): CustomLyricsCandidate[] {
  const candidates = Array.isArray(value) ? value : [value];
  return candidates.flatMap((item: unknown, index) => {
    if (!item || typeof item !== "object" || Array.isArray(item)) return [];
    const candidate = item as Record<string, unknown>;
    const text = lyricsText(candidate.lyrics, candidate.romaji);
    if (!text) return [];
    const artist = nonemptyLyricsText(candidate.artist) ?? "";
    const title = nonemptyLyricsText(candidate.title) ?? "";
    if (isCreditsOnlyLyrics(text.value, { title, artist })) return [];
    const id = Number.isSafeInteger(candidate.id)
      ? String(candidate.id)
      : (nonemptyLyricsText(candidate.id) ?? undefined);
    return [
      {
        id: getCustomLyricsCandidateKey({ id, artist, title }, index),
        artist,
        title,
        lyrics: text.value,
        romaji: text.romaji,
      },
    ];
  });
}

// The provider ranks candidates. An explicit selection outranks that order.
export function selectLyricsCandidate<T>(
  candidates: readonly T[],
  selectedKey: string | null | undefined,
  keyOf: (candidate: T, index: number) => string,
  fallback = true,
): T | undefined {
  const exact = selectedKey
    ? candidates.find(
        (candidate, index) => keyOf(candidate, index) === selectedKey,
      )
    : undefined;
  return exact ?? (fallback || !selectedKey ? candidates[0] : undefined);
}

export function resolveLyricsSourceOrder<Source extends string>(
  configured: readonly unknown[] | undefined,
  defaults: readonly Source[],
  isEnabled: (source: Source) => boolean = () => true,
  appendDefaults = false,
): Source[] {
  const allowed = new Set<unknown>(defaults);
  const sources = (Array.isArray(configured) ? configured : []).filter(
    (source): source is Source => allowed.has(source),
  );
  const ordered = appendDefaults ? [...sources, ...defaults] : sources;
  return [...new Set(ordered)].filter(isEnabled);
}
