import {
  jsonFrameSerialization,
  layerDuplexProtocol,
  type RpcFrame,
  type RpcFrameTransport,
} from "@aonsoku/core-protocol";
import { Context, Effect, Layer } from "effect";
import { RpcClient, RpcServer } from "effect/rpc";
import { TestClock } from "effect/testing";
import { describe, expect, it } from "vitest";
import { validateContract } from "../../../rpc-codegen/src/index.ts";
import {
  HostHttp,
  type HostHttpRequest,
  type HostHttpResponse,
  HostLyricsRpcs,
  HostLyricsStorage,
  layerLyricsHostBridge,
} from "./host.ts";
import { LyricsService, MAX_CHOICES } from "./lyrics-service.ts";
import {
  type LyricsChoice,
  LyricsError,
  type LyricsSettingsInput,
  type LyricsSongQuery,
  type LyricsText,
  type StructuredLyricsTrack,
  songKey,
} from "./models.ts";
import { LyricsParser } from "./parser.ts";
import { contract, LyricsRpcHandlers, LyricsRpcs } from "./rpcs.ts";

const song: LyricsSongQuery = {
  id: "track-1",
  title: "Song & 月",
  artist: "First Artist, Second Artist",
  album: "Album",
  durationSeconds: 62.4,
  path: "Artist/Disc + 1/track.flac",
};
const settings: LyricsSettingsInput = {
  sourcePriority: ["subsonic", "lrclib", "custom"],
  lrcLibEnabled: true,
  customServerUrl: "https://lyrics.example/api?tenant=library",
  customServerAuth: "",
  showTranslation: true,
  serverType: null,
};
const subsonic = {
  baseUrl: "https://music.example/library/",
  query: { u: "test user", t: "test-token", s: "salt", f: "xml" },
};

const translationTrack: StructuredLyricsTrack = {
  lang: "en",
  synced: true,
  line: [{ start: 1_000, value: "Moon" }],
};
const timedTrack: StructuredLyricsTrack = {
  lang: "ja",
  synced: true,
  line: [{ start: 1_000, value: "月" }],
};
const plainTrack: StructuredLyricsTrack = {
  lang: "ja",
  synced: false,
  line: [{ start: null, value: "Untimed" }],
};
const lrcText = { value: "[00:01]Fallback", romaji: null };
const emptyChoice = {
  disabled: false,
  offsetMs: 0,
  customKey: null,
  customBody: null,
};
const missing = { status: 404, headers: {}, body: "" };

function plain(...lines: string[]) {
  return { _tag: "plain", lines, translations: [] };
}

function json(value: unknown): HostHttpResponse {
  return {
    status: 200,
    headers: { "Content-Type": "application/json; charset=utf-8" },
    body: JSON.stringify(value),
  };
}

function subsonicJson(value: Record<string, unknown>) {
  return json({ "subsonic-response": { status: "ok", ...value } });
}

function mockHost(
  respond: (request: HostHttpRequest) => HostHttpResponse = () => missing,
) {
  const requests: HostHttpRequest[] = [];
  const structured = new Map<string, readonly StructuredLyricsTrack[]>();
  const text = new Map<string, Map<string, LyricsText>>();
  const choices = new Map<string, LyricsChoice>();
  const http: HostHttp["Service"] = {
    httpRequest: (request) =>
      Effect.sync(() => {
        requests.push(request);
        return respond(request);
      }),
  };
  const storage: HostLyricsStorage["Service"] = {
    getStructured: ({ songId }) =>
      Effect.sync(() => structured.get(songId) ?? []),
    saveStructured: ({ songId, tracks }) =>
      Effect.sync(() => {
        structured.set(songId, tracks);
      }),
    getCachedText: ({ songKey, cacheKey }) =>
      Effect.sync(() => text.get(songKey)?.get(cacheKey) ?? null),
    saveCachedText: ({ songKey, cacheKey, text: lyrics }) =>
      Effect.sync(() => {
        const entries = text.get(songKey) ?? new Map();
        entries.set(cacheKey, lyrics);
        text.set(songKey, entries);
      }),
    getChoice: ({ songKey }) => Effect.sync(() => choices.get(songKey) ?? null),
    saveChoice: ({ songKey, choice, maxChoices }) =>
      Effect.sync(() => {
        choices.delete(songKey);
        if (choice) choices.set(songKey, choice);
        const oldestFirst = [...choices].sort(
          ([, a], [, b]) => a.updatedAtMs - b.updatedAtMs,
        );
        for (const [key] of oldestFirst.slice(
          0,
          Math.max(0, choices.size - maxChoices),
        )) {
          choices.delete(key);
        }
      }),
    clearSongData: ({ songId, songKey }) =>
      Effect.sync(() => {
        structured.delete(songId);
        text.delete(songKey);
      }),
  };
  const layer = Layer.merge(
    Layer.succeed(HostHttp, http),
    Layer.succeed(HostLyricsStorage, storage),
  );
  return { requests, structured, text, choices, http, storage, layer };
}

function run<A, E>(
  host: ReturnType<typeof mockHost>,
  test: Effect.Effect<A, E, LyricsService>,
) {
  return Effect.runPromise(
    test.pipe(
      Effect.provide(LyricsService.layer.pipe(Layer.provide(host.layer))),
      Effect.provide(TestClock.layer()),
    ),
  );
}

describe("LyricsParser", () => {
  it("matches unshifted romanization by source cue even when main cues clamp together", () => {
    const value = "[offset:-2000]\n[00:01]月\n[00:02]星\n[00:03]空";
    const romaji = "[00:01]tsuki\n[00:02]hoshi\n[00:03]sora";
    expect(LyricsParser.parseLrc(value, null, romaji)).toMatchObject([
      { startMs: 0, roman: "tsuki" },
      { startMs: 0, roman: "hoshi" },
      { startMs: 1000, roman: "sora" },
    ]);
    expect(LyricsParser.parseLrc(value, null, `[offset:0]\n${romaji}`)).toMatchObject([
      { startMs: 0, roman: "" },
      { startMs: 0, roman: "" },
      { startMs: 1000, roman: "tsuki" },
    ]);
  });

  it("applies the last valid file offset and matches independently offset romanization", () => {
    const value = [
      "[offset:500]",
      "[00:01]月",
      "[00:01.000]Moon",
      "[OFFSET:+1500]",
      "[offset:invalid]",
    ].join("\n");
    const romaji = "[offset:-500]\n[00:03.000]tsuki";

    expect(
      LyricsParser.resolve({ structured: [], text: { value, romaji } }),
    ).toMatchObject({
      _tag: "synced",
      hasRoman: true,
      lines: [
        { startMs: 2500, text: "月", translation: "Moon", roman: "tsuki" },
      ],
    });
  });

  it("clamps negative timestamps and preserves separate blank cues", () => {
    const value = "[00:01]  \n[00:02]Moon\n[00:04]Stars\n[offset:-2500]";
    expect(LyricsParser.parseLrc(value)).toMatchObject([
      { startMs: 0, endMs: 0, text: "", translation: "" },
      { startMs: 0, endMs: 1500, text: "Moon", translation: "" },
      { startMs: 1500, text: "Stars", translation: "" },
    ]);
    expect(LyricsParser.parseLrc("[00:01] \n[00:02]<00:02.001> ")).toBeNull();
  });

  it("orders all LRC timestamp forms and matches translation and romanization", () => {
    const value = [
      "[ti:Title]",
      "[ar:Artist]",
      "[al:Album]",
      "[by:Credit]",
      "[offset:00]",
      "[re:Editor]",
      "[ve:Version]",
      "[length:03:45]",
      "[00:03.456]last",
      "[00:01][00:02:25]<00:01.02>月 <00:01.20>光",
      "[00:01.000][00:02.250]Moonlight",
      "[00:02.3]Bridge",
      "[00:02.45]Outro",
    ].join("\r\n");
    const romaji = "[00:02.25]tsuki hikari\n[00:01:00]tsuki\n[00:10]unmatched";
    const data = { structured: [], text: { value, romaji } };

    expect(LyricsParser.resolve(data, true, 4_125)).toEqual({
      _tag: "synced",
      hasRoman: true,
      lines: [
        {
          startMs: 1_000,
          endMs: 2_250,
          text: "月 光",
          translation: "Moonlight",
          roman: "tsuki",
        },
        {
          startMs: 2_250,
          endMs: 2_300,
          text: "月 光",
          translation: "Moonlight",
          roman: "tsuki hikari",
        },
        {
          startMs: 2_300,
          endMs: 2_450,
          text: "Bridge",
          translation: "",
          roman: "",
        },
        {
          startMs: 2_450,
          endMs: 3_456,
          text: "Outro",
          translation: "",
          roman: "",
        },
        {
          startMs: 3_456,
          endMs: 4_125,
          text: "last",
          translation: "",
          roman: "",
        },
      ],
    });
    expect(LyricsParser.resolve(data, false)).toMatchObject({
      hasRoman: true,
      lines: [
        { translation: "", roman: "tsuki" },
        { translation: "", roman: "tsuki hikari" },
        { translation: "" },
        { translation: "" },
        { translation: "", endMs: 8_456 },
      ],
    });
  });

  it("prefers structured tracks and follows their translation timing or index", () => {
    expect(
      LyricsParser.resolve({
        structured: [plainTrack, timedTrack, translationTrack],
        text: lrcText,
      }),
    ).toEqual({
      _tag: "synced",
      hasRoman: false,
      lines: [
        {
          startMs: 1_000,
          endMs: 6_000,
          text: "月",
          translation: "Moon",
          roman: "",
        },
      ],
    });
    expect(
      LyricsParser.resolve({
        structured: [
          plainTrack,
          { ...plainTrack, line: [{ start: null, value: "Translated" }] },
        ],
        text: lrcText,
      }),
    ).toEqual({ ...plain("Untimed"), translations: ["Translated"] });
    expect(
      LyricsParser.resolve({ structured: [], text: lrcText }),
    ).toMatchObject({ _tag: "synced", lines: [{ text: "Fallback" }] });
  });

  it("strips metadata and blank lines from plain lyrics", () => {
    expect(
      LyricsParser.resolve({
        structured: [{ ...timedTrack, line: [{ start: 0, value: " " }] }],
        text: {
          value: " [TI:Metadata]\r\n\n Verse \r<00:00.00> Chorus ",
          romaji: null,
        },
      }),
    ).toEqual(plain("Verse", "Chorus"));
    expect(
      LyricsParser.resolve({
        structured: [],
        text: { value: "[by:Credit]\n   ", romaji: null },
      }),
    ).toEqual({ _tag: "none" });
    expect(songKey(song)).toBe(
      "Artist/Disc + 1/track.flac\u001fFirst Artist, Second Artist\u001fSong & 月\u001fAlbum",
    );
  });
});

describe("LyricsService", () => {
  it("uses the OpenSubsonic song endpoint and retains the structured result for offline loads", async () => {
    const host = mockHost(() =>
      subsonicJson({
        lyricsList: {
          structuredLyrics: [
            { ...timedTrack, line: timedTrack.line[0] },
            translationTrack,
          ],
        },
      }),
    );
    await run(
      host,
      Effect.gen(function* () {
        const lyrics = yield* LyricsService;
        const found = yield* lyrics.load({ song, settings, subsonic });
        expect(found).toMatchObject({
          offsetMs: 0,
          result: {
            _tag: "synced",
            lines: [{ text: "月", translation: "Moon", endMs: 62_400 }],
          },
        });
        expect(host.structured.get(song.id)).toEqual([
          timedTrack,
          translationTrack,
        ]);
        expect(yield* lyrics.load({ song, settings })).toEqual(found);
        const urls = host.requests.map(({ url }) => new URL(url));
        expect(urls).toHaveLength(1);
        expect(urls[0].pathname).toBe("/library/rest/getLyricsBySongId");
        expect(Object.fromEntries(urls[0].searchParams)).toEqual({
          u: "test user",
          t: "test-token",
          s: "salt",
          f: "json",
          id: song.id,
        });
      }),
    );
  });

  it("honors source order, skips LRCLIB when disabled, and normalizes only LMS artists", async () => {
    const host = mockHost(({ url }) => {
      if (url.startsWith("https://lrclib.net")) {
        return json({
          plainLyrics: "LRCLIB",
          syncedLyrics: "[00:01]LRCLIB synced",
        });
      }
      if (url.includes("/getLyrics?"))
        return subsonicJson({ lyrics: { value: "Subsonic" } });
      return missing;
    });

    await run(
      host,
      Effect.gen(function* () {
        const lyrics = yield* LyricsService;
        const ordered: LyricsSettingsInput = {
          ...settings,
          sourcePriority: ["lrclib", "subsonic", "custom"],
          serverType: "LMS",
        };
        expect(
          yield* lyrics.load({ song, settings: ordered, subsonic }),
        ).toMatchObject({
          result: { _tag: "synced", lines: [{ text: "LRCLIB synced" }] },
        });
        const [, lrclib] = host.requests;
        expect(lrclib.headers["Lrclib-Client"]).toMatch(/^Aonsoku/);
        expect(Object.fromEntries(new URL(lrclib.url).searchParams)).toEqual({
          artist_name: "First Artist",
          track_name: song.title,
          album_name: song.album,
          duration: "62",
        });
        expect(host.requests).toHaveLength(2);

        expect(
          yield* lyrics.load({
            song,
            settings: { ...ordered, lrcLibEnabled: false },
            subsonic,
          }),
        ).toEqual({
          result: plain("Subsonic"),
          offsetMs: 0,
        });
        const subsonicText = new URL(host.requests[2].url);
        expect(subsonicText.pathname).toBe("/library/rest/getLyrics");
        expect(subsonicText.searchParams.get("artist")).toBe(song.artist);
        expect(subsonicText.searchParams.get("title")).toBe(song.title);
        expect(host.requests).toHaveLength(3);

        yield* lyrics.load({
          song,
          settings: { ...ordered, serverType: "navidrome" },
          subsonic,
        });
        const normalArtist = new URL(host.requests[3].url).searchParams.get(
          "artist_name",
        );
        expect(normalArtist).toBe(song.artist);
        expect(host.requests).toHaveLength(4);
      }),
    );
  });

  it("asks for a Companion preview by title and artist only", async () => {
    const host = mockHost(() => missing);
    await run(
      host,
      Effect.gen(function* () {
        const lyrics = yield* LyricsService;
        const preview = {
          ...song,
          id: "companion-preview:/v1/discovery/preview?provider=a&externalId=b",
          path: "",
        };
        yield* lyrics.load({ song: preview, settings, subsonic });
        expect(host.requests.map(({ url }) => new URL(url).pathname)).toEqual([
          "/library/rest/getLyrics",
          "/api/get",
          "/api",
        ]);
        expect(host.requests.map(({ url }) => url).join()).not.toContain(
          "companion",
        );
      }),
    );
  });

  it("searches custom arrays, single JSON objects, and plain text", async () => {
    const host = mockHost(({ url }) => {
      switch (new URL(url).searchParams.get("title")) {
        case "Array":
          return json([
            { id: "blank", lyrics: " " },
            {
              id: 42,
              title: "Array",
              artist: "歌手",
              lyrics: "[00:01]月",
              romaji: "[00:01]tsuki",
            },
          ]);
        case "Object":
          return json({ lyrics: "One" });
        default:
          return {
            status: 200,
            headers: { "Content-Type": "text/plain" },
            body: " First \r\nSecond ",
          };
      }
    });
    await run(
      host,
      Effect.gen(function* () {
        const lyrics = yield* LyricsService;
        const selected = { ...settings, customServerAuth: "Bearer test" };
        const search = (title: string) =>
          lyrics.searchCustom({ title, artist: " 歌手 ", settings: selected });
        expect(yield* search(" Array ")).toEqual([
          {
            id: "42",
            title: "Array",
            artist: "歌手",
            lyrics: "[00:01]月",
            romaji: "[00:01]tsuki",
          },
        ]);
        expect(yield* search("Object")).toEqual([
          { id: "0::", title: "", artist: "", lyrics: "One", romaji: null },
        ]);
        expect(yield* search("Plain")).toEqual([
          {
            id: "0:歌手:Plain",
            title: "Plain",
            artist: "歌手",
            lyrics: "First \nSecond",
            romaji: null,
          },
        ]);
        expect(
          host.requests.every(
            (request) => request.headers.Authorization === "Bearer test",
          ),
        ).toBe(true);
        expect(
          Object.fromEntries(new URL(host.requests[0].url).searchParams),
        ).toEqual({
          tenant: "library",
          title: "Array",
          artist: "歌手",
        });
      }),
    );
  });

  it("keeps the provider a custom title names and drops credits-only answers", async () => {
    const credits = {
      id: 1,
      title: song.title,
      artist: song.artist,
      lyrics: `[00:00]${song.title}\n[00:01]${song.artist}`,
    };
    const named = {
      id: 2,
      title: `${song.title} (酷狗音乐)`,
      artist: "Other",
      lyrics: "[00:01]月",
    };
    const host = mockHost(() => json([credits, named]));
    await run(host,
      Effect.gen(function* () {
        const lyrics = yield* LyricsService;
        const custom = {
          song,
          settings: { ...settings, sourcePriority: ["custom"] as const },
        };
        const found = yield* lyrics.searchCustom({
          settings,
          artist: song.artist,
          title: song.title,
        });
        expect(found.map(({ id }) => id)).toEqual(["2"]);

        for (let round = 0; round < 2; round++) {
          expect(yield* lyrics.load(custom)).toMatchObject({
            result: { _tag: "synced", provider: "酷狗音乐" },
          });
        }
        expect(host.requests).toHaveLength(2);
      }),
    );
  });

  it("asks again for custom answers cached without a title", async () => {
    let answer: HostHttpResponse = missing;
    const host = mockHost(() => answer);
    const custom = {
      song,
      settings: { ...settings, sourcePriority: ["custom"] as const },
    };
    const store = (value: string) => {
      const cacheKey = JSON.stringify([
        "custom",
        song.id,
        song.artist,
        "62",
        settings.customServerUrl,
      ]);
      host.text.set(
        songKey(song),
        new Map([[cacheKey, { value, romaji: null }]]),
      );
    };
    await run(host,
      Effect.gen(function* () {
        const lyrics = yield* LyricsService;
        store("[00:01]Old");
        expect(yield* lyrics.load(custom)).toMatchObject({
          result: { lines: [{ text: "Old" }] },
        });
        store(`${song.title}\n${song.artist}`);
        expect(yield* lyrics.load(custom)).toMatchObject({
          result: { _tag: "none" },
        });
        yield* lyrics.clearNegativeCache;
        answer = json([{ title: "Song (Remix)", lyrics: "[00:01]New" }]);
        const { result } = yield* lyrics.load(custom);
        expect(result).toMatchObject({ lines: [{ text: "New" }] });
        expect(result).not.toHaveProperty("provider");
      }),
    );
  });

  it("retains an authenticated custom answer without its credential", async () => {
    const host = mockHost(() => json([{ id: "first", lyrics: "[00:01]月" }]));
    await run(
      host,
      Effect.gen(function* () {
        const lyrics = yield* LyricsService;
        const authenticated = {
          ...settings,
          sourcePriority: ["custom"] as const,
          customServerAuth: "Bearer secret",
        };
        const found = yield* lyrics.load({ song, settings: authenticated });
        expect(found.result._tag).toBe("synced");
        expect(
          yield* lyrics.load({
            song,
            settings: authenticated,
            cacheOnly: true,
          }),
        ).toEqual(found);
        expect(host.requests).toHaveLength(1);
        const keys = [...host.text.values()].flatMap((entries) => [
          ...entries.keys(),
        ]);
        expect(keys).toHaveLength(1);
        expect(keys[0]).not.toContain("secret");
      }),
    );
  });

  it("applies disabled, offsets, and selected lyrics in the custom source's turn", async () => {
    const host = mockHost(({ url }) => {
      if (url.includes("/getLyrics?"))
        return subsonicJson({ lyrics: { value: "Subsonic" } });
      if (url.startsWith(settings.customServerUrl)) {
        return json([
          { id: "first", lyrics: "First" },
          { id: "selected", lyrics: "Remote selected" },
        ]);
      }
      return missing;
    });
    await run(
      host,
      Effect.gen(function* () {
        const lyrics = yield* LyricsService;
        const online = { song, settings, subsonic };
        yield* lyrics.setChoice(song, { ...emptyChoice, disabled: true });
        expect(yield* lyrics.load(online)).toEqual({
          result: { _tag: "none" },
          offsetMs: 0,
        });
        expect(host.requests).toHaveLength(0);

        const choice = {
          ...emptyChoice,
          offsetMs: -225,
          customKey: "selected",
        };
        yield* lyrics.setChoice(song, {
          ...choice,
          customBody: { value: "[00:01]選択", romaji: "[00:01]sentaku" },
        });
        expect(yield* lyrics.load(online)).toEqual({
          result: plain("Subsonic"),
          offsetMs: -225,
        });
        const customFirst = {
          ...online,
          settings: {
            ...settings,
            sourcePriority: ["custom", "subsonic"] as const,
          },
        };
        expect(yield* lyrics.load(customFirst)).toMatchObject({
          offsetMs: -225,
          result: {
            _tag: "synced",
            hasRoman: true,
            lines: [{ startMs: 1_000, text: "選択", roman: "sentaku" }],
          },
        });
        expect(host.requests).toHaveLength(2);

        yield* lyrics.setChoice(song, choice);
        expect(yield* lyrics.load(customFirst)).toEqual({
          result: plain("Remote selected"),
          offsetMs: -225,
        });
        expect(
          Object.fromEntries(new URL(host.requests[2].url).searchParams),
        ).toEqual({
          tenant: "library",
          title: song.title,
          artist: song.artist,
          album: song.album,
          path: song.path,
          duration: "62",
          offset: "0",
          limit: "10",
        });
        yield* lyrics.setChoice(song, null);
        expect(yield* lyrics.load(customFirst)).toEqual({
          result: plain("First"),
          offsetMs: 0,
        });
      }),
    );
  });

  it("signals atomic pruning with a clock timestamp and a limit of 50 choices", async () => {
    const host = mockHost();
    await run(
      host,
      Effect.gen(function* () {
        const lyrics = yield* LyricsService;
        yield* lyrics.setChoice(song, { ...emptyChoice, offsetMs: 1 });
        yield* TestClock.adjust(1);
        for (let index = 0; index < MAX_CHOICES; index++) {
          yield* lyrics.setChoice(
            { ...song, path: String(index) },
            { ...emptyChoice, offsetMs: 1 },
          );
        }
        expect(host.choices.size).toBe(50);
        expect(host.choices.has(songKey(song))).toBe(false);
        expect(
          host.choices.get(songKey({ ...song, path: "0" }))?.updatedAtMs,
        ).toBe(1);
      }),
    );
  });

  it("continues to the next source when an LRC body contains only blank cues", async () => {
    const host = mockHost(({ url }) => {
      if (url.includes("/getLyrics?")) {
        return subsonicJson({
          lyrics: { value: "[ti:Track]\n[00:01]\n[00:02]<00:02.001> " },
        });
      }
      if (url.startsWith("https://lrclib.net")) {
        return json({ plainLyrics: "Fallback" });
      }
      return missing;
    });

    await run(
      host,
      Effect.gen(function* () {
        const lyrics = yield* LyricsService;
        const options = { song, settings, subsonic };
        expect((yield* lyrics.load(options)).result).toEqual(plain("Fallback"));
        expect((yield* lyrics.load(options)).result).toEqual(plain("Fallback"));
        expect(host.requests).toHaveLength(3);
      }),
    );
  });

  it("scopes both Subsonic misses to the normalized server and username", async () => {
    const host = mockHost(({ url }) => {
      const request = new URL(url);
      return request.searchParams.get("u") === "second user" &&
        request.pathname.endsWith("/getLyrics")
        ? subsonicJson({ lyrics: { value: "Second account" } })
        : missing;
    });

    await run(
      host,
      Effect.gen(function* () {
        const lyrics = yield* LyricsService;
        const options = {
          song,
          settings: { ...settings, sourcePriority: ["subsonic"] as const },
          subsonic,
        };
        expect((yield* lyrics.load(options)).result).toEqual({ _tag: "none" });
        const refreshed = {
          baseUrl: " https://music.example/library ",
          query: { ...subsonic.query, t: "refreshed-token", s: "new-salt" },
        };
        yield* lyrics.load({ ...options, subsonic: refreshed });
        expect(host.requests).toHaveLength(2);

        const second = {
          ...refreshed,
          query: { ...refreshed.query, u: "second user" },
        };
        expect(
          (yield* lyrics.load({ ...options, subsonic: second })).result,
        ).toEqual(plain("Second account"));
        expect(
          host.requests.slice(2).map(({ url }) => new URL(url).pathname),
        ).toEqual([
          "/library/rest/getLyricsBySongId",
          "/library/rest/getLyrics",
        ]);
      }),
    );
  });

  it("expires negative lookups after five minutes and clears them on request", async () => {
    const host = mockHost();
    await run(
      host,
      Effect.gen(function* () {
        const lyrics = yield* LyricsService;
        const options = {
          song,
          settings: { ...settings, sourcePriority: ["subsonic"] as const },
          subsonic,
        };
        expect((yield* lyrics.load(options)).result).toEqual({ _tag: "none" });
        expect(host.requests).toHaveLength(2);
        yield* TestClock.adjust(299_999);
        yield* lyrics.load(options);
        expect(host.requests).toHaveLength(2);
        yield* TestClock.adjust(1);
        yield* lyrics.load(options);
        expect(host.requests).toHaveLength(4);
        yield* lyrics.clearNegativeCache;
        yield* lyrics.load(options);
        expect(host.requests).toHaveLength(6);
      }),
    );
  });

  it("retries transport failures without retaining them as misses", async () => {
    let attempt = 0;
    const host = mockHost(() =>
      ++attempt === 1
        ? { status: 503, headers: {}, body: "" }
        : json({ plainLyrics: "Recovered" }),
    );
    await run(
      host,
      Effect.gen(function* () {
        const lyrics = yield* LyricsService;
        const options = {
          song,
          settings: { ...settings, sourcePriority: ["lrclib"] as const },
        };
        expect((yield* lyrics.load(options)).result).toEqual({ _tag: "none" });
        expect((yield* lyrics.load(options)).result).toEqual(
          plain("Recovered"),
        );
        expect((yield* lyrics.load(options)).result).toEqual(
          plain("Recovered"),
        );
        expect(host.requests).toHaveLength(2);
      }),
    );
  });
});

it("validates the native code generation whitelist on both channels", () => {
  const validated = validateContract(contract, "Lyrics");
  expect(validated.core.groups[0].rpcs).toHaveLength(5);
  expect(validated.host.groups[0].rpcs).toHaveLength(8);
});

it("serves lyrics across both duplex RPC channels", async () => {
  const frames: RpcFrame[] = [];
  const receivers = new Map<string, (frame: string) => void>();
  function transport(side: string, peer: string): RpcFrameTransport {
    return {
      sendFrame(frame) {
        frames.push(jsonFrameSerialization.decode(frame));
        receivers.get(peer)?.(frame);
      },
      onFrame(handler) {
        receivers.set(side, handler);
        return () => {
          receivers.delete(side);
        };
      },
    };
  }
  const host = mockHost(({ url }) => {
    const request = new URL(url);
    if (request.pathname.endsWith("/getLyricsBySongId")) {
      return subsonicJson({
        lyricsList: { structuredLyrics: [timedTrack, translationTrack] },
      });
    }
    return request.searchParams.get("title") === "Failure"
      ? { status: 503, headers: {}, body: "" }
      : json({ id: "picked", lyrics: "選択" });
  });
  const remoteSettings = { ...settings, sourcePriority: ["custom"] as const };
  const handlers = HostLyricsRpcs.toLayer({
    "Host.httpRequest": host.http.httpRequest,
    "HostLyrics.getStructured": host.storage.getStructured,
    "HostLyrics.saveStructured": host.storage.saveStructured,
    "HostLyrics.getCachedText": host.storage.getCachedText,
    "HostLyrics.saveCachedText": host.storage.saveCachedText,
    "HostLyrics.getChoice": host.storage.getChoice,
    "HostLyrics.saveChoice": host.storage.saveChoice,
    "HostLyrics.clearSongData": host.storage.clearSongData,
  });

  await Effect.runPromise(
    Effect.scoped(
      Effect.gen(function* () {
        const core = yield* Layer.build(
          layerDuplexProtocol(transport("core", "host"), "core"),
        );
        const client = yield* Layer.build(
          layerDuplexProtocol(transport("host", "core"), "host"),
        );
        yield* RpcServer.make(HostLyricsRpcs).pipe(
          Effect.provide(handlers),
          Effect.provideService(
            RpcServer.Protocol,
            Context.get(client, RpcServer.Protocol),
          ),
          Effect.forkScoped,
        );
        const bridge = layerLyricsHostBridge.pipe(
          Layer.provide(
            Layer.succeed(
              RpcClient.Protocol,
              Context.get(core, RpcClient.Protocol),
            ),
          ),
        );
        const service = yield* Layer.build(
          LyricsService.layer.pipe(Layer.provideMerge(bridge)),
        );
        yield* RpcServer.make(LyricsRpcs).pipe(
          Effect.provide(LyricsRpcHandlers),
          Effect.provideService(
            LyricsService,
            Context.get(service, LyricsService),
          ),
          Effect.provideService(
            RpcServer.Protocol,
            Context.get(core, RpcServer.Protocol),
          ),
          Effect.forkScoped,
        );
        const rpc = yield* RpcClient.make(LyricsRpcs).pipe(
          Effect.provideService(
            RpcClient.Protocol,
            Context.get(client, RpcClient.Protocol),
          ),
        );
        const parse = yield* rpc["Lyrics.parse"]({
          data: { structured: [], text: lrcText },
        });
        expect(parse).toMatchObject({
          _tag: "synced",
          lines: [{ text: "Fallback" }],
        });
        const [picked] = yield* rpc["Lyrics.searchCustom"]({
          settings: remoteSettings,
          artist: song.artist,
          title: song.title,
        });
        yield* rpc["Lyrics.setChoice"]({
          song,
          choice: { ...emptyChoice, customKey: picked.id, offsetMs: -100 },
        });
        expect(
          yield* rpc["Lyrics.load"]({ song, settings: remoteSettings }),
        ).toEqual({
          result: plain("選択"),
          offsetMs: -100,
        });
        yield* rpc["Lyrics.setChoice"]({ song, choice: null });
        expect(
          yield* rpc["Lyrics.load"]({ song, settings: remoteSettings }),
        ).toEqual({
          result: plain("選択"),
          offsetMs: 0,
        });
        expect(
          yield* rpc["Lyrics.load"]({ song, settings: remoteSettings }),
        ).toEqual({
          result: plain("選択"),
          offsetMs: 0,
        });
        expect(host.requests).toHaveLength(3);
        expect(
          yield* rpc["Lyrics.searchCustom"]({
            settings: remoteSettings,
            artist: song.artist,
            title: "Failure",
          }).pipe(Effect.flip),
        ).toBeInstanceOf(LyricsError);
        expect(
          yield* rpc["Lyrics.load"]({
            song,
            settings: remoteSettings,
            subsonic,
          }),
        ).toMatchObject({
          result: {
            _tag: "synced",
            lines: [{ text: "月", translation: "Moon" }],
          },
        });
        expect(host.structured.get(song.id)).toEqual([
          timedTrack,
          translationTrack,
        ]);
        yield* Context.get(service, HostLyricsStorage).clearSongData({
          songId: song.id,
          songKey: songKey(song),
        });
        expect(host.structured.has(song.id)).toBe(false);
        yield* rpc["Lyrics.clearNegativeCache"]();
      }),
    ).pipe(Effect.provide(TestClock.layer())),
  );
  const requests = frames.flatMap(({ c, m }) =>
    m._tag === "Request" ? [[c, m.tag]] : [],
  );
  expect(requests).toEqual(
    expect.arrayContaining([
      [0, "Lyrics.parse"],
      [0, "Lyrics.load"],
      [0, "Lyrics.searchCustom"],
      [0, "Lyrics.setChoice"],
      [0, "Lyrics.clearNegativeCache"],
      [1, "Host.httpRequest"],
      [1, "HostLyrics.getStructured"],
      [1, "HostLyrics.saveStructured"],
      [1, "HostLyrics.getCachedText"],
      [1, "HostLyrics.saveCachedText"],
      [1, "HostLyrics.getChoice"],
      [1, "HostLyrics.saveChoice"],
      [1, "HostLyrics.clearSongData"],
    ]),
  );
  expect(receivers.size).toBe(0);
});
