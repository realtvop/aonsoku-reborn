import { Schema } from "effect";
import { getCustomLyricsSongKey } from "./shared.ts";

export const LyricLine = Schema.Struct({
  startMs: Schema.Int,
  endMs: Schema.Int,
  text: Schema.String,
  translation: Schema.String,
  roman: Schema.String,
});
export type LyricLine = typeof LyricLine.Type;

export const LyricsResult = Schema.Union([
  Schema.TaggedStruct("synced", {
    lines: Schema.Array(LyricLine),
    hasRoman: Schema.Boolean,
    provider: Schema.optional(Schema.String),
  }),
  Schema.TaggedStruct("plain", {
    lines: Schema.Array(Schema.String),
    translations: Schema.Array(Schema.String),
    provider: Schema.optional(Schema.String),
  }),
  Schema.TaggedStruct("none", {}),
]);
export type LyricsResult = typeof LyricsResult.Type;

export const StructuredLine = Schema.Struct({
  start: Schema.NullOr(Schema.Int),
  value: Schema.String,
});
export type StructuredLine = typeof StructuredLine.Type;

export const StructuredLyricsTrack = Schema.Struct({
  lang: Schema.String,
  synced: Schema.Boolean,
  line: Schema.Array(StructuredLine),
});
export type StructuredLyricsTrack = typeof StructuredLyricsTrack.Type;

export const LyricsText = Schema.Struct({
  value: Schema.String,
  romaji: Schema.NullOr(Schema.String),
  /** The title a custom server gave the lyrics; it may name their provider. */
  title: Schema.optional(Schema.NullOr(Schema.String)),
});
export type LyricsText = typeof LyricsText.Type;

export const LyricsData = Schema.Struct({
  structured: Schema.Array(StructuredLyricsTrack),
  text: Schema.NullOr(LyricsText),
});
export type LyricsData = typeof LyricsData.Type;

export const LyricsSourceKind = Schema.Literals([
  "subsonic",
  "lrclib",
  "custom",
]);
export type LyricsSourceKind = typeof LyricsSourceKind.Type;

export const LyricsSongQuery = Schema.Struct({
  id: Schema.String,
  artist: Schema.String,
  title: Schema.String,
  album: Schema.String,
  durationSeconds: Schema.Finite,
  path: Schema.String,
});
export type LyricsSongQuery = typeof LyricsSongQuery.Type;

export function songKey(song: LyricsSongQuery): string {
  return getCustomLyricsSongKey(song);
}

export const LyricsChoice = Schema.Struct({
  disabled: Schema.Boolean,
  offsetMs: Schema.Int,
  customKey: Schema.NullOr(Schema.String),
  customBody: Schema.NullOr(LyricsText),
  updatedAtMs: Schema.Int,
});
export type LyricsChoice = typeof LyricsChoice.Type;

export const LyricsSettingsInput = Schema.Struct({
  sourcePriority: Schema.Array(LyricsSourceKind),
  lrcLibEnabled: Schema.Boolean,
  customServerUrl: Schema.String,
  customServerAuth: Schema.String,
  showTranslation: Schema.Boolean,
  serverType: Schema.NullOr(Schema.String),
});
export type LyricsSettingsInput = typeof LyricsSettingsInput.Type;

export const CustomLyricsCandidate = Schema.Struct({
  id: Schema.String,
  title: Schema.String,
  artist: Schema.String,
  lyrics: Schema.String,
  romaji: Schema.NullOr(Schema.String),
});
export type CustomLyricsCandidate = typeof CustomLyricsCandidate.Type;

export class LyricsError extends Schema.TaggedError<LyricsError>()(
  "LyricsError",
  { message: Schema.String },
) {}
