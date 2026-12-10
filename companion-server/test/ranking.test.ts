import { describe, expect, test } from "bun:test";
import { matchScore, rankResults } from "../src/discovery/ranking";
import type { SearchItem } from "../src/providers/types";

const item = (
  title: string,
  artist: string | null = null,
  album: string | null = null,
): SearchItem => ({
  externalId: title,
  type: "track",
  title,
  artist,
  album,
  durationSec: null,
  artworkUrl: null,
  sourceUrl: null,
  qualityHint: null,
  supportsInstantPreview: false,
  artistId: null,
  releaseDate: null,
  trackCount: null,
  trackNumber: null,
  description: null,
});
const titles = (entries: { item: SearchItem }[]) =>
  entries.map((entry) => entry.item.title);
const wrap = (...items: SearchItem[]) =>
  items.map((value) => ({ item: value }));

describe("search ranking", () => {
  test("scores exact, partial and missing matches", () => {
    expect(matchScore("Hello", item("hello"))).toBe(1);
    expect(matchScore("adele hello", item("Hello", "Adele"))).toBe(1);
    expect(matchScore("Café", item("cafe"))).toBe(1);
    const partial = matchScore("hello adele", item("Hello (Live)", "Adele"));
    expect(partial).toBeGreaterThan(0.6);
    expect(partial).toBeLessThan(1);
    expect(matchScore("hello", item("Goodbye"))).toBe(0);
    // Traditional and Simplified Chinese match each other.
    expect(matchScore("爱不释耳", item("愛不釋耳"))).toBe(1);
    expect(matchScore("專屬推薦", item("专属推荐歌单"))).toBeGreaterThan(0.6);
  });

  test("puts the best match first and keeps each provider's order", () => {
    const youtube = wrap(item("Hello reaction video"), item("Hello"));
    const other = wrap(item("Hello", "Adele"), item("Hello Kitty"));
    expect(titles(rankResults("hello", [youtube, other]))).toEqual([
      "Hello",
      "Hello reaction video",
      "Hello",
      "Hello Kitty",
    ]);
  });

  test("no provider fills the top while another has matches", () => {
    // Every YouTube result matches better than the catalog's.
    const youtube = wrap(
      item("Lemon", "Kenshi Yonezu"),
      item("Lemon (cover)", "Kenshi Yonezu"),
      item("Lemon live", "Kenshi Yonezu"),
      item("Lemon piano", "Kenshi Yonezu"),
    );
    const catalog = wrap(item("Lemon Tree"), item("Lemonade"));
    expect(titles(rankResults("lemon kenshi", [youtube, catalog]))).toEqual([
      "Lemon",
      "Lemon (cover)",
      "Lemon Tree",
      "Lemon live",
      "Lemon piano",
      "Lemonade",
    ]);
    // Results that match nothing still wait for the ones that do.
    const other = wrap(item("Unrelated"));
    expect(titles(rankResults("lemon kenshi", [youtube, other])).at(-1)).toBe(
      "Unrelated",
    );
  });

  test("takes turns on a link or when nothing matches", () => {
    const a = wrap(item("a1"), item("a2"));
    const b = wrap(item("b1"));
    const link = "https://music.example.com/x";
    expect(titles(rankResults(link, [a, b]))).toEqual(["a1", "b1", "a2"]);
    expect(titles(rankResults("zzz", [a, b]))).toEqual(["a1", "b1", "a2"]);
  });
});
