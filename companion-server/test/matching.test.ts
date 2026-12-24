import { describe, expect, test } from "bun:test";
import {
  normalizeIsrc,
  normalizeName,
  sameDuration,
  songKey,
} from "../src/catalog/matching";
import { sourceTag } from "../src/media/tags";

describe("song matching", () => {
  test("names compare without case, punctuation, script and credits", () => {
    for (const [a, b] of [
      ["Don’t Stop", "don't stop"],
      ["ＡＢＣ", "abc"],
      ["愛情轉移", "爱情转移"],
      ["Song (feat. Someone)", "Song"],
      ["Song [ft. A & B]", "Song"],
      ["Song feat. Someone", "Song"],
      ["Song feat. Someone (Live)", "Song (Live)"],
      ["Song feat. Someone - Remix", "Song - Remix"],
      ["A & B", "A, B"],
    ]) {
      expect(normalizeName(a)).toBe(normalizeName(b));
    }
  });

  test("other recordings and other words stay apart", () => {
    for (const [a, b] of [
      ["Song (Live)", "Song"],
      ["Song (Remix)", "Song"],
      ["Song feat. Someone (Acoustic)", "Song"],
      ["Song - Instrumental", "Song"],
      ["がき", "かき"],
      ["Résumé", "Resume"],
      ["÷", "×"],
      ["Defeat", "De"],
    ]) {
      expect(normalizeName(a)).not.toBe(normalizeName(b));
    }
  });

  test("a key needs a title and an artist", () => {
    expect(songKey("Song", "Artist")).toBe(songKey("SONG!", "artist"));
    expect(songKey("Song", null)).toBeNull();
    expect(songKey(" ", "Artist")).toBeNull();
    expect(songKey("???", "Artist")).not.toBeNull();
  });

  test("durations and recording codes", () => {
    expect(sameDuration(200, 203)).toBe(true);
    expect(sameDuration(200, 203.5)).toBe(false);
    expect(sameDuration(null, 200)).toBe(false);
    expect(sameDuration(0, null)).toBe(false);
    expect(normalizeIsrc("us-abc-12-34567")).toBe("USABC1234567");
    expect(normalizeIsrc("nope")).toBeNull();
    expect(normalizeIsrc(undefined)).toBeNull();
  });
});

describe("the source tag of a download", () => {
  // It stays in people's files: a changed format would orphan them.
  test("names the provider and its ID", () => {
    expect(sourceTag({ provider: "yt-dlp", externalId: "a-B_1:2" })).toBe(
      "yt-dlp:a-B_1:2",
    );
    expect(
      sourceTag({ provider: "yt-dlp", externalId: "https://a.test/song/1" }),
    ).toBe("yt-dlp:https://a.test/song/1");
  });

  test("is left out without an ID or with a sign-in in it", () => {
    expect(sourceTag({ provider: "yt-dlp" })).toBeNull();
    expect(
      sourceTag({ provider: "yt-dlp", externalId: "https://me:pw@a.test/1" }),
    ).toBeNull();
  });
});
