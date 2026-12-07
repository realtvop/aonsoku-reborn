import type { LyricLine } from "@applemusic-like-lyrics/core";
import {
  LyricsParser,
  parseLrcLines,
  parseStructuredLyrics,
} from "@aonsoku/core/lyrics-shared";
import type { IStructuredLyricLine } from "@/types/responses/song";

export {
  buildTranslationMap,
  LRC_METADATA_REGEX,
  LRC_TIMESTAMP_REGEX,
} from "@aonsoku/core/lyrics-shared";

function toAMLL(line: ReturnType<typeof parseLrcLines>[number]): LyricLine {
  const { startMs, endMs } = line;
  const words = line.words.length ? line.words : [line];
  return {
    words: words.map(({ text, startMs, endMs }) => ({
      word: text,
      startTime: startMs,
      endTime: endMs,
      romanWord: "",
      obscene: false,
    })),
    startTime: startMs,
    endTime: endMs,
    translatedLyric: line.translation,
    romanLyric: line.roman,
    isBG: false,
    isDuet: false,
  };
}

export function convertLrcToAMLL(
  lrcContent: string,
  songDurationMs?: number,
  romajiContent?: string,
): LyricLine[] {
  return parseLrcLines(lrcContent, songDurationMs, romajiContent).map(toAMLL);
}

export function convertStructuredToAMLL(
  primary: { line: readonly IStructuredLyricLine[] },
  translation?: { line: readonly IStructuredLyricLine[] },
  songDurationMs?: number,
): LyricLine[] {
  return parseStructuredLyrics(
    primary.line,
    translation?.line,
    songDurationMs ?? null,
  ).map((line) => toAMLL({ ...line, words: [] }));
}

export const areLyricsSynced = LyricsParser.isSynced;
