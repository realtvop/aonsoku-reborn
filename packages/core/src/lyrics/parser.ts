import type {
  LyricLine,
  LyricsData,
  LyricsResult,
  StructuredLyricsTrack,
} from "./models.ts";

const timestamp = /\[(\d+):(\d+)(?:[.:](\d+))?\]/g;
const leadingTimestamps = /^(?:\[\d+:\d+(?:[.:]\d+)?\])+/;
const offsetTag = /^\[offset:([+-]?\d+)\]$/i;
const metadata = /^\[(ti|ar|al|by|offset|re|ve|length):/i;
const wordTimestamp = /<\d+:\d+(?:[.:]\d+)?>/g;
const lastLineMs = 5_000;

type TimedLine = { startMs: number; text: string };

function splitLines(text: string): string[] {
  return text
    .trim()
    .split(/\r\n?|\n/)
    .map((line) => line.trim());
}

function isSynced(text: string): boolean {
  return splitLines(text)
    .slice(0, 20)
    .some((line) => leadingTimestamps.test(line));
}

function timedLines(text: string): (TimedLine & { sourceMs: number })[] {
  const source = splitLines(text);
  let offsetMs = 0;
  for (const line of source) {
    const offset = Number(offsetTag.exec(line)?.[1]);
    if (Number.isSafeInteger(offset)) offsetMs = offset;
  }

  const lines: (TimedLine & { sourceMs: number })[] = [];
  for (const line of source) {
    const stamps = leadingTimestamps.exec(line)?.[0];
    if (!stamps) continue;
    const content = line.slice(stamps.length).replace(wordTimestamp, "").trim();
    for (const [, minutes, seconds, fraction = ""] of stamps.matchAll(
      timestamp,
    )) {
      const sourceMs =
        Number(minutes) * 60_000 +
        Number(seconds) * 1_000 +
        Number(fraction.slice(0, 3).padEnd(3, "0"));
      const shiftedMs = sourceMs + offsetMs;
      if (Number.isSafeInteger(sourceMs) && Number.isSafeInteger(shiftedMs)) {
        lines.push({
          sourceMs,
          startMs: Math.max(0, shiftedMs),
          text: content,
        });
      }
    }
  }
  return lines.sort((a, b) => a.sourceMs - b.sourceMs);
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

function parseLrc(
  text: string,
  durationMs: number | null = null,
  romaji: string | null = null,
): LyricLine[] | null {
  const timed = timedLines(text);
  if (!timed.some(({ text }) => text.length > 0)) return null;

  const roman = new Map(
    timedLines(romaji ?? "")
      .filter((line) => line.text.length > 0)
      .map((line) => [line.startMs, line.text]),
  );

  const main: Array<TimedLine & { translation: string }> = [];
  for (let index = 0; index < timed.length; index++) {
    const { sourceMs, ...line } = timed[index];
    const next = timed[index + 1];
    // Distinct cues can both clamp to zero after applying a negative offset.
    const translation = next?.sourceMs === sourceMs ? timed[++index].text : "";
    main.push({ ...line, translation });
  }

  return main.map((line, index) => ({
    ...line,
    endMs: endOf(line.startMs, main[index + 1]?.startMs, durationMs),
    roman: roman.get(line.startMs) ?? "",
  }));
}

function fromStructured(
  primary: StructuredLyricsTrack,
  translation: StructuredLyricsTrack | undefined,
  durationMs: number | null,
): LyricLine[] {
  const external = new Map<number, string>();
  for (const { start, value } of translation?.line ?? []) {
    if (start !== null && value) external.set(start, value);
  }

  const main: Array<{
    start: number | null;
    text: string;
    translation: string;
  }> = [];
  for (let index = 0; index < primary.line.length; index++) {
    const { start, value } = primary.line[index];
    let translated = external.get(start ?? 0) ?? "";
    // With no second track, the last two lines at each start form a pair.
    if (
      !translation &&
      primary.line[index + 1]?.start === start &&
      primary.line[index + 2]?.start !== start
    ) {
      translated = primary.line[++index].value;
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
    .filter((line) => !metadata.test(line))
    .map((line) =>
      line.replace(leadingTimestamps, "").replace(wordTimestamp, "").trim(),
    )
    .filter(Boolean);
}

function resolve(
  data: LyricsData,
  showTranslation = true,
  durationMs: number | null = null,
): LyricsResult {
  const tracks = data.structured.filter((track) =>
    track.line.some(({ value }) => value.trim()),
  );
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
      ? fromStructured(primary, translation, durationMs)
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
