import { describe, expect, test } from "vitest";
import {
  isMissingSong,
  mergeAlbumSongs,
  mergeArtistAlbums,
} from "./library-page.ts";
import type { CompanionDiscoveryResult, CompanionItemPage } from "./models.ts";

const result = (
  externalId: string,
  extra: Partial<CompanionDiscoveryResult> = {},
) =>
  ({
    provider: "fake",
    externalId,
    type: "track",
    title: externalId,
    inLibrary: false,
    ...extra,
  }) as CompanionDiscoveryResult;

const album = (id: string, year: number, libraryId: string | null = null) =>
  result(id, { type: "album", releaseDate: `${year}-01-01`, libraryId });

const page = (sections: Record<string, CompanionDiscoveryResult[]>) =>
  ({
    provider: "fake",
    item: result("ar", { type: "artist" }),
    sections: Object.entries(sections).map(([role, items]) => ({
      id: role,
      role,
      items,
    })),
  }) as unknown as CompanionItemPage;

const ids = (
  list: readonly {
    album?: { id: string } | null;
    song?: { id: string } | null;
    result: CompanionDiscoveryResult | null;
  }[],
) =>
  list.map((entry) => [
    (entry.album ?? entry.song)?.id ?? null,
    entry.result?.externalId ?? null,
  ]);

describe("mergeArtistAlbums", () => {
  test("lists each album once, newest first", () => {
    const merged = mergeArtistAlbums(
      page({
        singles: [album("s1", 2023, "own-single"), album("s2", 2024)],
        albums: [
          album("a1", 2020, "own-1"),
          album("a1-deluxe", 2021, "own-1"),
          album("a2", 2022),
        ],
        "similar-artists": [album("x", 2025)],
      }),
      [
        { id: "own-1", year: 2020 },
        { id: "own-single", year: 2023 },
        { id: "own-only", year: 2021 },
      ],
    );
    expect(ids(merged.albums)).toEqual([
      [null, "a2"],
      ["own-only", null],
      ["own-1", "a1"],
    ]);
    expect(ids(merged.singles)).toEqual([
      [null, "s2"],
      ["own-single", "s1"],
    ]);
    expect(merged.live).toEqual([]);
  });
});

describe("mergeAlbumSongs", () => {
  test("fills the gaps and keeps songs the source lacks", () => {
    const merged = mergeAlbumSongs(
      [
        result("t1", { trackNumber: 1, librarySongId: "one" }),
        result("t2", { trackNumber: 2 }),
        result("t4", { trackNumber: 4, librarySongId: "elsewhere" }),
        result("d2", { trackNumber: 1, discNumber: 2 }),
      ],
      [
        { id: "one", track: 9 },
        { id: "three", track: 3 },
        { id: "unnumbered", track: 0 },
      ],
    );
    expect(ids(merged)).toEqual([
      ["one", "t1"],
      [null, "t2"],
      ["three", null],
      [null, "t4"],
      ["unnumbered", null],
      [null, "d2"],
    ]);
    // The library has t4 on another album.
    expect(
      merged.filter(isMissingSong).map(({ result }) => result?.externalId),
    ).toEqual(["t2", "d2"]);
  });
});
