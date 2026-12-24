import { afterEach, describe, expect, test } from "bun:test";
import { mkdtempSync, rmSync, writeFileSync } from "node:fs";
import os from "node:os";
import path from "node:path";
import {
  AccountFile,
  accountHeaders,
  readAccount,
} from "../plugins/ytmusic/src/account";
import { Client } from "../plugins/ytmusic/src/client";
import {
  type Item,
  item,
  parseItem,
  parseQueue,
  parseShelves,
  seconds,
} from "../plugins/ytmusic/src/parse";
import { type RadioSource, Radios } from "../plugins/ytmusic/src/radio";

const run = (text: string, browseId?: string, page?: string) => ({
  text,
  ...(browseId
    ? {
        navigationEndpoint: {
          browseEndpoint: {
            browseId,
            browseEndpointContextSupportedConfigs: {
              browseEndpointContextMusicConfig: {
                pageType: `MUSIC_PAGE_TYPE_${page}`,
              },
            },
          },
        },
      }
    : {}),
});
const dot = run(" • ");
const row = (
  videoId: string,
  title: string,
  line: unknown[],
  extra: object = {},
) => ({
  musicResponsiveListItemRenderer: {
    flexColumns: [[run(title)], line].map((runs) => ({
      musicResponsiveListItemFlexColumnRenderer: { text: { runs } },
    })),
    playlistItemData: { videoId },
    ...extra,
  },
});
const tile = (
  title: string,
  id: string,
  page: string,
  subtitle: unknown[],
  playlistId?: string,
) => ({
  musicTwoRowItemRenderer: {
    title: { runs: [run(title, id, page)] },
    subtitle: { runs: subtitle },
    navigationEndpoint: run("", id, page).navigationEndpoint,
    thumbnailOverlay: {
      playNavigationEndpoint: { watchPlaylistEndpoint: { playlistId } },
    },
    thumbnailRenderer: {
      thumbnails: [
        { url: "https://lh3.googleusercontent.com/a=w60-h60" },
        { url: "https://lh3.googleusercontent.com/a=w226-h226-l90" },
      ],
    },
  },
});

describe("YouTube Music items", () => {
  test("tells artist, album and length apart by links, not words", () => {
    const parsed = parseItem(
      row("4D7u5KF7SP8", "Get Lucky", [
        run("Daft Punk", "UC1", "ARTIST"),
        run(" & "),
        run("Nile Rodgers"),
        dot,
        run("Random Access Memories", "MPREb_1", "ALBUM"),
        dot,
        run("6:10"),
      ]),
    );
    expect(parsed).toMatchObject({
      externalId: "4D7u5KF7SP8",
      type: "track",
      artist: "Daft Punk & Nile Rodgers",
      artistId: "UC1",
      album: "Random Access Memories",
      albumId: "MPREb_1",
      durationSec: 370,
      sourceUrl: "https://music.youtube.com/watch?v=4D7u5KF7SP8",
    });
    expect(
      parseItem(row("4D7u5KF7SP8", "A", [run("Sia"), dot, run("1B plays")])),
    ).toMatchObject({ artist: "Sia", durationSec: null });
  });

  test("reads albums, playlists and artists, and drops other pages", () => {
    expect(
      parseItem(
        tile(
          "Exit",
          "MPREb_2",
          "ALBUM",
          [run("Single"), dot, run("Someone")],
          "OLAK5uy_x",
        ),
      ),
    ).toMatchObject({
      type: "album",
      artist: "Someone",
      artworkUrl: "https://lh3.googleusercontent.com/a=w544-h544-l90-rj",
      sourceUrl: "https://music.youtube.com/playlist?list=OLAK5uy_x",
    });
    // The year is written differently in other languages.
    expect(
      parseItem(
        tile("R", "MPREb_3", "ALBUM", [run("アルバム"), dot, run("2013年")]),
      ),
    ).toMatchObject({ artist: null, releaseDate: "2013" });
    expect(
      parseItem(tile("Hits", "VLRDCLAK5uy_y", "PLAYLIST", [run("A, B")])),
    ).toMatchObject({ type: "playlist", externalId: "RDCLAK5uy_y" });
    expect(
      parseItem(tile("Pod", "MPSP1", "PODCAST_SHOW_DETAIL_PAGE", [])),
    ).toBeNull();
  });

  test("keeps shelves with items, numbered ones as charts", () => {
    const shelf = (title: string, contents: unknown[]) => ({
      musicCarouselShelfRenderer: {
        header: {
          musicCarouselShelfBasicHeaderRenderer: {
            title: { runs: [run(title, "VLOLAK5uy_z", "PLAYLIST")] },
          },
        },
        contents,
      },
    });
    const shelves = parseShelves({
      sectionListRenderer: {
        contents: [
          shelf("Empty", [{ musicNavigationButtonRenderer: {} }]),
          shelf("Trending", [
            row("aaaaaaaaaaa", "One", [run("A")], { customIndexColumn: {} }),
            row("aaaaaaaaaaa", "One", [run("A")], { customIndexColumn: {} }),
          ]),
        ],
      },
    });
    expect(shelves).toHaveLength(1);
    expect(shelves[0]).toMatchObject({
      title: "Trending",
      layout: "chart",
      link: { browseId: "VLOLAK5uy_z" },
    });
    expect(shelves[0].items).toHaveLength(1);
  });

  test("a queue leaves out the music videos of its songs", () => {
    const song = (videoId: string) => ({
      playlistPanelVideoRenderer: {
        videoId,
        title: { runs: [run("T")] },
        longBylineText: { runs: [run("A")] },
        lengthText: { runs: [run("1:02:03")] },
      },
    });
    const page = parseQueue({
      contents: [
        {
          playlistPanelVideoWrapperRenderer: {
            primaryRenderer: song("aaaaaaaaaaa"),
            counterpart: [{ counterpartRenderer: song("bbbbbbbbbbb") }],
          },
        },
      ],
      continuations: [{ nextRadioContinuationData: { continuation: "n" } }],
    });
    expect(page.tracks.map((track) => track.externalId)).toEqual([
      "aaaaaaaaaaa",
    ]);
    expect(page.tracks[0].durationSec).toBe(3723);
    expect(page.next).toBe("n");
  });

  test("reads lengths only", () => {
    expect(seconds("3:45")).toBe(225);
    expect(seconds("1.2B plays")).toBeNull();
    expect(seconds("2013")).toBeNull();
  });
});

describe("YouTube Music radios", () => {
  const song = (id: string): Item =>
    item({ externalId: id, type: "track", title: id });
  const ids = (from: number, to: number) =>
    Array.from({ length: to - from }, (_, index) => song(`s${from + index}`));
  const signal = new AbortController().signal;

  function radios() {
    const calls: string[] = [];
    const source: RadioSource = {
      start: async () => {
        calls.push("start");
        return { tracks: ids(0, 10), next: "p2" };
      },
      more: async (token) => {
        calls.push(token);
        // Pages repeat songs of earlier ones.
        return { tracks: ids(5, 15), next: null };
      },
      songRadio: async (videoId) => {
        calls.push(`song:${videoId}`);
        return { tracks: ids(15, 40), next: null };
      },
    };
    return { calls, radios: new Radios(source) };
  }

  test("offers every song once and goes on past the radio's end", async () => {
    const { calls, radios: subject } = radios();
    const played: string[] = [];
    let session: string | null = null;
    for (let round = 0; round < 6; round++) {
      const answer = await subject.next({
        stationId: "artist:x",
        session,
        history: played,
        limit: 4,
        signal,
      });
      session = answer.session;
      const taken = answer.tracks.slice(0, 4).map((t) => t.externalId);
      expect(taken).toHaveLength(4);
      played.push(...taken);
    }
    expect(new Set(played).size).toBe(24);
    expect(played.slice(0, 15)).toEqual(ids(0, 15).map((t) => t.externalId));
    expect(calls.slice(0, 2)).toEqual(["start", "p2"]);
    expect(calls[2]).toStartWith("song:");
  });

  test("does not offer again what the server left out", async () => {
    const { radios: subject } = radios();
    const ask = (session: string | null, history: string[]) =>
      subject.next({ stationId: "x", session, history, limit: 4, signal });
    const first = await ask(null, []);
    // It read the whole answer and wanted only two songs of it.
    const second = await ask(first.session, ["s1", "s7"]);
    const offered = new Set(first.tracks.map((t) => t.externalId));
    expect(second.tracks.some((t) => offered.has(t.externalId))).toBe(false);
    expect(second.tracks.length).toBeGreaterThan(0);
  });
});

describe("YouTube Music sign-in", () => {
  const line = (domain: string, name: string, value: string, expires = 0) =>
    [domain, "TRUE", "/", "TRUE", expires, name, value].join("\t");
  const file = [
    "# Netscape HTTP Cookie File",
    line("#HttpOnly_.youtube.com", "SID", "sid"),
    line(".youtube.com", "SAPISID", "secret"),
    line(".youtube.com", "OLD", "gone", 1),
    line(".google.com", "NID", "other-site"),
    line(".notyoutube.com", "BAD", "other-site"),
  ].join("\r\n");
  const account = readAccount(file);
  const realFetch = globalThis.fetch;
  afterEach(() => {
    globalThis.fetch = realFetch;
  });

  /** Answers like YouTube; `accepts` is what it makes of the account. */
  function client(accepts: "yes" | "ignored" | "refused") {
    const calls: { path: string; cookie: string | null }[] = [];
    globalThis.fetch = (async (url: string, init: RequestInit) => {
      const cookie = new Headers(init.headers).get("cookie");
      calls.push({ path: new URL(url).pathname.split("/v1/")[1], cookie });
      if (cookie && accepts === "refused") {
        return new Response("{}", { status: 401 });
      }
      const value = cookie && accepts === "yes" ? "1" : "0";
      return Response.json({
        responseContext: {
          serviceTrackingParams: [{ params: [{ key: "logged_in", value }] }],
        },
      });
    }) as unknown as typeof fetch;
    const subject = new Client({
      region: "US",
      language: "en",
      proxy: null,
      account: { get: async () => account } as AccountFile,
    });
    return { calls, subject };
  }

  test("takes only YouTube's cookies that are still valid", () => {
    expect(account).toEqual({
      secret: "secret",
      cookie: "SID=sid; SAPISID=secret",
    });
    expect(readAccount(line(".youtube.com", "SID", "sid"))).toBeNull();
    expect(readAccount("not a cookie file")).toBeNull();
  });

  test("reads the file again when it changes, not while it is written", async () => {
    const dir = mkdtempSync(path.join(os.tmpdir(), "ytmusic-"));
    const cookies = path.join(dir, "cookies");
    const secret = async () => (await subject.get())?.secret;
    writeFileSync(cookies, line(".youtube.com", "SAPISID", "one"));
    const subject = new AccountFile(cookies);
    expect(await secret()).toBe("one");
    writeFileSync(cookies, "");
    expect(await secret()).toBe("one");
    writeFileSync(cookies, line(".youtube.com", "SAPISID", "second"));
    expect(await secret()).toBe("second");
    rmSync(dir, { recursive: true });
  });

  test("signs requests like YouTube's own pages", () => {
    const headers = accountHeaders(
      { secret: "secret", cookie: "SAPISID=secret" },
      "https://music.youtube.com",
      1_700_000_000_999,
    );
    const hash = new Bun.CryptoHasher("sha1")
      .update("1700000000 secret https://music.youtube.com")
      .digest("hex");
    expect(headers.authorization).toBe(`SAPISIDHASH 1700000000_${hash}`);
  });

  test("asks for pages as the account, but never searches as it", async () => {
    const { calls, subject } = client("yes");
    await subject.browse("FEmusic_home", null);
    expect(subject.signedIn).toBe(true);
    await subject.search("q", "p");
    await subject.charts();
    await subject.queue(["aaaaaaaaaaa"]);
    expect(calls.map(({ cookie }) => cookie !== null)).toEqual([
      true,
      false,
      false,
      false,
    ]);
    // Calls without the account say nothing about it.
    expect(subject.signedIn).toBe(true);
  });

  test("notices cookies that YouTube silently ignores", async () => {
    const { subject } = client("ignored");
    await subject.browse("FEmusic_home", null);
    expect(subject.signedIn).toBe(false);
  });

  test("goes on without an account that is refused", async () => {
    const { calls, subject } = client("refused");
    await subject.browse("FEmusic_home", null);
    await subject.browse("FEmusic_explore", null);
    expect(subject.signedIn).toBe(false);
    expect(calls.map(({ cookie }) => cookie !== null)).toEqual([
      true,
      false,
      false,
    ]);
  });
});
