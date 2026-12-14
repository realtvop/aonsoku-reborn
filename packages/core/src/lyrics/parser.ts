import type { LyricLine, LyricsData, LyricsResult } from "./models.ts";

const timestamp = /\[(\d+):(\d+)(?:[.:](\d+))?\]/g;
const leadingTimestamps = /^(?:\[\d+:\d+(?:[.:]\d+)?\])+/;
const offsetTag = /^\[offset:([+-]?\d+)\]$/i;
export const LRC_METADATA_REGEX = /^\[(ti|ar|al|by|offset|re|ve|length):/i;
export const LRC_TIMESTAMP_REGEX = /^\[\d+:\d+(?:[.:]\d+)?\]/;
const wordTimestamp = /<(\d+):(\d+)(?:[.:](\d+))?>/g;
const lastLineMs = 5_000;

type TimedLine = { startMs: number; text: string };
type StructuredLine = { start?: number | null; value: string };
type WordCue = TimedLine & { endMs: number };

function timestampMs(minutes: string, seconds: string, fraction = ""): number {
  return (
    Number(minutes) * 60_000 +
    Number(seconds) * 1_000 +
    Number(fraction.slice(0, 3).padEnd(3, "0"))
  );
}

function enhancedLrcWords(
  content: string,
  shift: number,
  lineStart: number,
): TimedLine[] {
  const stamps = [...content.matchAll(wordTimestamp)];
  if (!stamps.length) return [];

  const leadingText = content.slice(0, stamps[0].index).trimStart();
  const words = leadingText.trim()
    ? [{ startMs: lineStart, text: leadingText }]
    : [];
  for (const [index, stamp] of stamps.entries()) {
    const start = stamp.index + stamp[0].length;
    const text = content.slice(start, stamps[index + 1]?.index);
    const time = timestampMs(stamp[1], stamp[2], stamp[3]) + shift;
    if (Number.isSafeInteger(time)) {
      words.push({ startMs: Math.max(0, time), text });
    }
  }
  return words;
}

function splitLines(text: string): string[] {
  return text
    .trim()
    .split(/\r\n?|\n/)
    .map((line) => line.trim());
}

function isSynced(text: string): boolean {
  return splitLines(text)
    .slice(0, 20)
    .some((line) => LRC_TIMESTAMP_REGEX.test(line));
}

function timedLines(
  text: string,
  includeWords = false,
) {
  const source = splitLines(text);
  let offset: number | undefined;
  for (const line of source) {
    const value = Number(offsetTag.exec(line)?.[1]);
    if (Number.isSafeInteger(value)) offset = value;
  }
  const offsetMs = offset ?? 0;

  const lines: (TimedLine & { sourceMs: number; words: TimedLine[] })[] = [];
  for (const line of source) {
    const stamps = leadingTimestamps.exec(line)?.[0];
    if (!stamps) continue;
    const content = line.slice(stamps.length);
    const times = [...stamps.matchAll(timestamp)].map(
      ([, minutes, seconds, fraction]) =>
        timestampMs(minutes, seconds, fraction),
    );
    for (const sourceMs of times) {
      const shiftedMs = sourceMs + offsetMs;
      if (Number.isSafeInteger(sourceMs) && Number.isSafeInteger(shiftedMs)) {
        lines.push({
          sourceMs,
          startMs: Math.max(0, shiftedMs),
          text: content.replace(wordTimestamp, "").trim(),
          words: includeWords
            ? enhancedLrcWords(
                content,
                offsetMs + sourceMs - times[0],
                Math.max(0, shiftedMs),
              )
            : [],
        });
      }
    }
  }
  return {
    lines: lines.sort((a, b) => a.sourceMs - b.sourceMs),
    hasOffset: offset !== undefined,
  };
}

function endOf(
  startMs: number,
  nextMs: number | null | undefined,
  durationMs: number | null,
): number {
  return Math.max(
    startMs,
    nextMs ??
      durationMs ??
      Math.min(startMs + lastLineMs, Number.MAX_SAFE_INTEGER),
  );
}

export function parseLrcLines(
  text: string,
  durationMs: number | null = null,
  romaji: string | null = null,
  includeWords = true,
): (LyricLine & { words: WordCue[] })[] {
  const { lines: timed } = timedLines(text, includeWords);

  const companion = timedLines(romaji ?? "");
  const roman = new Map(
    companion.lines
      .filter((line) => line.text.length > 0)
      .map((line) => [
        companion.hasOffset ? line.startMs : line.sourceMs,
        line.text,
      ]),
  );

  const main: Array<
    TimedLine & { translation: string; roman: string; words: TimedLine[] }
  > = [];
  for (let index = 0; index < timed.length; index++) {
    const { sourceMs, ...line } = timed[index];
    const next = timed[index + 1];
    // Distinct cues can both clamp to zero after applying a negative offset.
    const translation = next?.sourceMs === sourceMs ? timed[++index].text : "";
    main.push({
      ...line,
      translation,
      roman: roman.get(companion.hasOffset ? line.startMs : sourceMs) ?? "",
    });
  }

  return main.map((line, index) => {
    const endMs = endOf(line.startMs, main[index + 1]?.startMs, durationMs);
    return {
      ...line,
      endMs,
      words: line.words.flatMap((word, wordIndex) => {
        const startMs = Math.max(line.startMs, Math.min(endMs, word.startMs));
        const end = Math.max(
          startMs,
          Math.min(endMs, line.words[wordIndex + 1]?.startMs ?? endMs),
        );
        return word.text ? [{ ...word, startMs, endMs: end }] : [];
      }),
    };
  });
}

function parseLrc(
  text: string,
  durationMs: number | null = null,
  romaji: string | null = null,
): LyricLine[] | null {
  const lines = parseLrcLines(text, durationMs, romaji, false);
  if (!lines.some((line) => line.text || line.translation)) return null;
  return lines.map(({ words: _, ...line }) => line);
}

export function buildTranslationMap(
  lines: readonly StructuredLine[],
): Map<number, string> {
  const map = new Map<number, string>();
  for (const { start, value } of lines) {
    if (start != null && value) map.set(start, value);
  }
  return map;
}

export function parseStructuredLyrics(
  primary: readonly StructuredLine[],
  translation: readonly StructuredLine[] | undefined,
  durationMs: number | null,
): LyricLine[] {
  const external = buildTranslationMap(translation ?? []);

  const main: Array<{
    start: number | null | undefined;
    text: string;
    translation: string;
  }> = [];
  for (let index = 0; index < primary.length; index++) {
    const { start, value } = primary[index];
    let translated = external.get(start ?? 0) ?? "";
    // With no second track, the last two lines at each start form a pair.
    const next = primary[index + 1];
    if (
      !translation &&
      next &&
      next.start === start &&
      (index + 2 === primary.length || primary[index + 2].start !== start)
    ) {
      translated = primary[++index].value;
    }
    main.push({ start, text: value, translation: translated });
  }

  return main.map(({ start, text, translation }, index) => {
    const startMs = start ?? 0;
    const next = main[index + 1];
    return {
      startMs,
      endMs: endOf(
        startMs,
        next && (next.start ?? endOf(startMs, null, null)),
        durationMs,
      ),
      text,
      translation,
      roman: "",
    };
  });
}

function plainLines(text: string): string[] {
  return splitLines(text)
    .filter((line) => !LRC_METADATA_REGEX.test(line))
    .map((line) =>
      line.replace(leadingTimestamps, "").replace(wordTimestamp, "").trim(),
    )
    .filter(Boolean);
}

// Aggregating servers end a title with the service it came from, as in
// "Title (网易云音乐)". Other trailing parentheses belong to the title.
const titleSuffix = /\s*[(（]([^()（）]+)[)）]\s*$/;
const providerName =
  /^(?:\S*音[乐樂]|网易云?|酷狗|酷我|咪咕|(?:qq|apple|youtube|amazon|netease|kugou|kuwo|migu|soda)(?: ?(?:cloud ?)?music)?|lrclib|musixmatch|genius|spotify|deezer|tidal|petitlyrics|amll(?: ttml)?(?: db)?)$/i;

/** The service a candidate's title names, and the title without it. */
export function splitLyricsProvider(title: string): {
  title: string;
  provider: string | null;
} {
  const suffix = titleSuffix.exec(title);
  const provider = suffix?.[1].trim() ?? "";
  return suffix && providerName.test(provider)
    ? { title: title.slice(0, suffix.index), provider }
    : { title, provider: null };
}

function comparable(text: string): string {
  return text.normalize("NFKC").toLowerCase().replace(/\s+/g, " ").trim();
}

/**
 * Whether the text only repeats the song's title and artist, as servers
 * answer from the request when they found no lyrics. Repeated lines are sung.
 */
export function isCreditsOnlyLyrics(
  text: string,
  song: { readonly title: string; readonly artist: string },
): boolean {
  const lines = plainLines(text).map(comparable);
  const title = comparable(splitLyricsProvider(song.title).title);
  const artist = comparable(song.artist);
  const credits = new Set([
    title,
    artist,
    `${title} - ${artist}`,
    `${artist} - ${title}`,
  ]);
  return (
    lines.length > 0 &&
    new Set(lines).size === lines.length &&
    lines.every((line) => credits.has(line))
  );
}

function resolve(
  data: LyricsData,
  showTranslation = true,
  durationMs: number | null = null,
): LyricsResult {
  const result = resolveLines(data, showTranslation, durationMs);
  const usesText = !data.structured.some(hasWords);
  const provider =
    usesText && data.text?.title
      ? splitLyricsProvider(data.text.title).provider
      : null;
  return provider && result._tag !== "none" ? { ...result, provider } : result;
}

function hasWords(track: LyricsData["structured"][number]): boolean {
  return track.line.some(({ value }) => value.trim());
}

function resolveLines(
  data: LyricsData,
  showTranslation: boolean,
  durationMs: number | null,
): LyricsResult {
  const tracks = data.structured.filter(hasWords);
  const primaryIndex = Math.max(
    0,
    tracks.findIndex((track) => track.synced),
  );
  const primary = tracks[primaryIndex];
  const translation = tracks[primaryIndex + 1];
  if (primary && !primary.synced) {
    return {
      _tag: "plain",
      lines: primary.line.map(({ value }) => value),
      translations: showTranslation
        ? (translation?.line.map(({ value }) => value) ?? [])
        : [],
    };
  }
  if (primary || (data.text && isSynced(data.text.value))) {
    const lines = primary
      ? parseStructuredLyrics(primary.line, translation?.line, durationMs)
      : parseLrc(data.text?.value ?? "", durationMs, data.text?.romaji);
    if (lines?.length) {
      return {
        _tag: "synced",
        lines: showTranslation
          ? lines
          : lines.map((line) => ({ ...line, translation: "" })),
        hasRoman: lines.some(({ roman }) => roman.length > 0),
      };
    }
    return { _tag: "none" };
  }

  const lines = plainLines(data.text?.value ?? "");
  return lines.length > 0
    ? { _tag: "plain", lines, translations: [] }
    : { _tag: "none" };
}

export const LyricsParser = { isSynced, parseLrc, plainLines, resolve };
