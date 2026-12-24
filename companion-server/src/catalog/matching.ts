import { Converter } from "opencc-js/t2cn";

/**
 * When a source's song and a library song are the same recording. A missed
 * match only shows a song the library already has; a wrong one hides a song,
 * so the rules prefer missing.
 */

const fromTaiwan = Converter({ from: "tw", to: "cn" });
const fromHongKong = Converter({ from: "hk", to: "cn" });

/** Seconds two durations of one recording may differ by. */
export const DURATION_TOLERANCE = 3;

// "(feat. X)" and "[ft. X]" anywhere, and a trailing "feat. X" up to the
// next bracket or dash, so "Song feat. X (Live)" keeps "(Live)".
const BRACKETED_CREDIT = /\s*[([]\s*(?:feat|ft|featuring)\b\.?[^)\]]*[)\]]/giu;
const TRAILING_CREDIT =
  /\s(?:feat|ft|featuring)\b\.?\s[^([]*?(?=\s*[([]|\s-\s|$)/giu;

/**
 * Text as names are compared: one form of each character, lower case,
 * Chinese in Simplified, without punctuation and "feat." credits. Accents
 * and words such as "live" or "remix" stay, as they can name another song.
 * A name of symbols only is kept as it is.
 */
export function normalizeName(text: string | null | undefined): string {
  const plain = (text ?? "").normalize("NFKC").trim();
  const name = fromHongKong(
    fromTaiwan(
      plain.replace(BRACKETED_CREDIT, "").replace(TRAILING_CREDIT, ""),
    ),
  )
    .toLowerCase()
    .replace(/[^\p{L}\p{M}\p{N}]+/gu, " ")
    .trim();
  return name || plain.toLowerCase();
}

/** Title and artist as one key; null when either is missing. */
export function songKey(
  title: string | null | undefined,
  artist: string | null | undefined,
): string | null {
  const name = normalizeName(title);
  const by = normalizeName(artist);
  return name && by ? `${name}\n${by}` : null;
}

/** Whether both durations are known and close enough. */
export function sameDuration(
  a: number | null | undefined,
  b: number | null | undefined,
): boolean {
  if (typeof a !== "number" || typeof b !== "number") return false;
  return Math.abs(a - b) <= DURATION_TOLERANCE;
}

/** ISRCs as compared: upper case, without the dashes some tags carry. */
export function normalizeIsrc(value: unknown): string | null {
  if (typeof value !== "string") return null;
  const code = value.replace(/[\s-]/g, "").toUpperCase();
  return /^[A-Z]{2}[A-Z0-9]{3}\d{7}$/.test(code) ? code : null;
}
