import { describe, expect, test } from "bun:test";
import {
  type LibraryArtist,
  type LibrarySong,
  matchAlbumTracks,
  pickAlbum,
  pickArtist,
  type SourceRelease,
} from "../src/catalog/identity";

const release = (extra: Partial<SourceRelease> = {}): SourceRelease => ({
  externalId: "r",
  durationSec: 200,
  artistIds: [],
  albumId: null,
  albumTitle: null,
  albumTrackCount: null,
  ...extra,
});
const artist = (id: string, name = id): LibraryArtist => ({ id, name });
const by = (artists: LibraryArtist[], ...artistIds: string[]) => ({
  song: { artists },
  releases: [release({ artistIds })],
});

describe("pickArtist", () => {
  const a = artist("a", "Artist");

  test("goes by the songs, not by the names", () => {
    expect(pickArtist("a", [by([a], "1"), by([a], "1")])).toBe("1");
    expect(pickArtist("a", [by([a], "1")])).toBe("1");
  });

  test("says nothing when the songs disagree", () => {
    expect(pickArtist("a", [by([a], "1"), by([a], "2")])).toBeNull();
    expect(pickArtist("a", [])).toBeNull();
  });

  test("a single song with others does not tell who is who", () => {
    expect(pickArtist("a", [by([a, artist("b")], "1", "2")])).toBeNull();
    expect(pickArtist("a", [by([a], "1", "2")])).toBeNull();
  });

  test("several artists written as one are none of them", () => {
    const both = artist("a", "One & Two");
    expect(
      pickArtist("a", [by([both], "1", "2"), by([both], "1", "2")]),
    ).toBeNull();
  });

  test("a guest is told from the main artist by the place", () => {
    const b = artist("b");
    const songs = [by([a, b], "1", "2"), by([a, b], "1", "2")];
    expect(pickArtist("a", songs)).toBe("1");
    expect(pickArtist("b", songs)).toBe("2");
  });
});

describe("pickAlbum", () => {
  const on = (...albums: [string, string, number][]) => ({
    releases: albums.map(([albumId, albumTitle, albumTrackCount]) =>
      release({ albumId, albumTitle, albumTrackCount }),
    ),
  });

  test("takes the release with the most songs, then the shortest", () => {
    const single: [string, string, number] = ["s", "Song - Single", 1];
    const plain: [string, string, number] = ["p", "Album", 2];
    const deluxe: [string, string, number] = ["d", "Album", 5];
    const songs = [on(single, deluxe, plain), on(deluxe, plain)];
    expect(pickAlbum("Album", songs)).toBe("p");
    expect(pickAlbum("Album", [...songs, on(deluxe)])).toBe("d");
  });

  test("without the name it needs enough songs", () => {
    const album: [string, string, number] = ["x", "Translated", 10];
    expect(pickAlbum("原題", [on(album)])).toBeNull();
    expect(pickAlbum("原題", [on(album), on(album), on(album)])).toBe("x");
    // A compilation of songs from everywhere is none of their albums.
    const mixed = ["1", "2", "3", "4"].map((id) => on([id, `Album ${id}`, 9]));
    expect(pickAlbum("Hits", mixed)).toBeNull();
  });
});

test("matchAlbumTracks goes by code, name, then place and length", () => {
  const song = (id: string, extra: Partial<LibrarySong>): LibrarySong => ({
    id,
    key: null,
    duration: 200,
    albumId: "al",
    albumKey: "album",
    artists: [],
    track: null,
    disc: null,
    isrcs: [],
    ...extra,
  });
  const track = (externalId: string, trackNumber: number, isrc?: string) => ({
    externalId,
    title: externalId,
    artist: "Tester",
    durationSec: 200,
    trackNumber,
    isrc,
  });
  const found = matchAlbumTracks(
    [track("t1", 1, "FAKE00000001"), track("t2", 2), track("t3", 3)],
    [
      song("place", { track: 2 }),
      song("code", { track: 9, isrcs: ["FAKE00000001"] }),
      // The right place with another length is another song.
      song("other", { track: 3, duration: 100 }),
    ],
  );
  expect([...found]).toEqual([
    ["t1", "code"],
    ["t2", "place"],
  ]);
});
