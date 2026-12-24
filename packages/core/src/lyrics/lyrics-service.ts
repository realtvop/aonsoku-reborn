import { Clock, Context, Effect, Layer, Schema } from "effect";
import { isCompanionPreviewId } from "../companion/preview-song.ts";
import { HostHttp, type HostHttpResponse, HostLyricsStorage } from "./host.ts";
import {
  type LyricsChoice,
  type LyricsData,
  LyricsError,
  type LyricsSettingsInput,
  type LyricsSongQuery,
  type LyricsSourceKind,
  type StructuredLyricsTrack,
  songKey,
} from "./models.ts";
import {
  getCustomLyricsCandidateKey,
  isCreditsOnlyLyrics,
  LyricsParser,
  lyricsText,
  nonemptyLyricsText,
  normalizeLyricsCandidates,
  resolveLyricsSourceOrder,
  selectLyricsCandidate,
} from "./shared.ts";
import { readSubsonicResponse, stripTrailingSlashes } from "../subsonic/shared.ts";

export const MAX_CHOICES = 50;
const negativeTtlMs = 300_000;
const negativeCapacity = 128;
const timeoutMs = 10_000;
const defaultLrcLibUrl = "https://lrclib.net/api/get";

export const SubsonicLyricsParams = Schema.Struct({
  baseUrl: Schema.String,
  // Authentication and signing belong to the caller's Subsonic session.
  query: Schema.Record(Schema.String, Schema.String),
});
type SubsonicLyricsParams = typeof SubsonicLyricsParams.Type;

type LoadOptions = {
  readonly song: LyricsSongQuery;
  readonly settings: LyricsSettingsInput;
  readonly subsonic?: SubsonicLyricsParams | null;
  readonly includeData?: boolean;
  readonly cacheOnly?: boolean;
  readonly lrcLibUrl?: string;
};

type CustomSearch = {
  readonly artist: string;
  readonly title: string;
  readonly settings: LyricsSettingsInput;
};

function record(value: unknown): Record<string, unknown> | undefined {
  return value && typeof value === "object" && !Array.isArray(value)
    ? (value as Record<string, unknown>)
    : undefined;
}

function list(value: unknown): readonly unknown[] {
  return Array.isArray(value) ? value : record(value) ? [value] : [];
}

function integer(value: unknown): number | null {
  return typeof value === "number" && Number.isSafeInteger(value)
    ? value
    : null;
}

function readStructured(value: unknown): StructuredLyricsTrack[] {
  return list(value).flatMap((item) => {
    const track = record(item);
    if (!track) return [];
    const offset = integer(track.offset) ?? 0;
    const line = list(track.line).flatMap((item) => {
      const line = record(item);
      if (!line || typeof line.value !== "string") return [];
      const start = integer(line.start);
      return [
        {
          value: line.value,
          start:
            start === null || offset === 0
              ? start
              : integer(Math.max(0, start + offset)),
        },
      ];
    });
    return [
      {
        lang: typeof track.lang === "string" ? track.lang : "",
        synced: track.synced === true,
        line,
      },
    ];
  });
}

function formatDuration(song: LyricsSongQuery): string | undefined {
  return Number.isFinite(song.durationSeconds) && song.durationSeconds > 0
    ? String(Math.round(song.durationSeconds))
    : undefined;
}

function durationMillis(song: LyricsSongQuery): number | null {
  return song.durationSeconds > 0
    ? integer(Math.trunc(song.durationSeconds * 1_000))
    : null;
}

function queryKey(field: string): string {
  const key = field.split("=", 1)[0];
  try {
    return decodeURIComponent(key.replaceAll("+", " "));
  } catch {
    return key;
  }
}

// QuickJS has encodeURIComponent but no browser URL or URLSearchParams globals.
function requestUrl(
  base: string,
  query: Readonly<Record<string, string | undefined>>,
): string {
  const [endpoint, search] = base.split("#", 1)[0].split(/\?(.*)/s);
  if (!/^https?:\/\/[^/?\s]+/i.test(endpoint)) {
    throw new LyricsError({ message: "Expected an HTTP lyrics endpoint" });
  }
  const params = (search ?? "")
    .split("&")
    .filter((field) => field && !Object.hasOwn(query, queryKey(field)));
  for (const [key, value] of Object.entries(query)) {
    if (value !== undefined) {
      params.push(`${encodeURIComponent(key)}=${encodeURIComponent(value)}`);
    }
  }
  return params.length ? `${endpoint}?${params.join("&")}` : endpoint;
}

function subsonicServerKey(baseUrl: string): string {
  return stripTrailingSlashes(baseUrl.trim().split(/[?#]/, 1)[0]);
}

function parseJson(body: string) {
  return Effect.try({
    try: (): unknown => JSON.parse(body),
    catch: () => new LyricsError({ message: "Invalid lyrics JSON response" }),
  });
}

function subsonicResponse(response: HostHttpResponse | null) {
  return Effect.gen(function* () {
    if (!response) return undefined;
    const data = readSubsonicResponse(yield* parseJson(response.body));
    if (!data)
      return yield* new LyricsError({
        message: "Invalid Subsonic lyrics response",
      });
    if (data.status !== "failed") return data;
    const code = record(data.error)?.code;
    // Older servers may report an unknown endpoint or no matching song this way.
    if (code === 0 || code === 70) return undefined;
    return yield* new LyricsError({
      message: "Subsonic lyrics request failed",
    });
  });
}

function makeLyricsService() {
  return Effect.gen(function* () {
    const http = yield* HostHttp;
    const storage = yield* HostLyricsStorage;
    let misses = new Map<string, number>();

    function fetch(
      base: string,
      query: Readonly<Record<string, string | undefined>>,
      headers: Readonly<Record<string, string>> = {},
    ) {
      return Effect.gen(function* () {
        const url = yield* Effect.try({
          try: () => requestUrl(base, query),
          catch: () =>
            new LyricsError({ message: "Invalid lyrics request URL" }),
        });
        const response = yield* http.httpRequest({
          method: "GET",
          url,
          headers,
          body: null,
          timeoutMs,
        });
        if (response.status === 404 || response.status === 204) return null;
        if (response.status >= 200 && response.status < 300) return response;
        return yield* new LyricsError({
          message: `Lyrics server returned HTTP ${response.status}`,
        });
      });
    }

    function fetchSubsonic(
      params: SubsonicLyricsParams | null | undefined,
      endpoint: string,
      query: Readonly<Record<string, string>>,
    ) {
      if (!params) return Effect.succeed(undefined);
      return fetch(`${subsonicServerKey(params.baseUrl)}/rest/${endpoint}`, {
        ...params.query,
        ...query,
        f: "json",
      }).pipe(Effect.flatMap(subsonicResponse));
    }

    function fetchCustom(
      settings: LyricsSettingsInput,
      artist: string,
      title: string,
      song?: LyricsSongQuery,
    ) {
      const url = settings.customServerUrl.trim();
      if (!url) return Effect.succeed([]);
      return Effect.gen(function* () {
        const response = yield* fetch(
          url,
          {
            title: title || undefined,
            artist: artist || undefined,
            ...(song && {
              album: song.album || undefined,
              duration: formatDuration(song),
              path: song.path || undefined,
              offset: "0",
              limit: "10",
            }),
          },
          settings.customServerAuth
            ? { Authorization: settings.customServerAuth }
            : {},
        );
        if (!response) return [];
        const contentType = Object.entries(response.headers)
          .find(([key]) => key.toLowerCase() === "content-type")?.[1]
          .toLowerCase();
        const mediaType = contentType?.split(";", 1)[0].trim();
        if (mediaType?.endsWith("/json") || mediaType?.endsWith("+json")) {
          return normalizeLyricsCandidates(yield* parseJson(response.body));
        }
        if (!contentType) {
          const json = yield* parseJson(response.body).pipe(
            Effect.orElseSucceed(() => null),
          );
          if (Array.isArray(json) || record(json)) return normalizeLyricsCandidates(json);
        }
        const text = nonemptyLyricsText(response.body);
        return text && !isCreditsOnlyLyrics(text, { title, artist })
          ? [
              {
                id: getCustomLyricsCandidateKey({ artist, title }, 0),
                artist,
                title,
                lyrics: text,
                romaji: null,
              },
            ]
          : [];
      });
    }

    function fetchText(
      source: LyricsSourceKind,
      song: LyricsSongQuery,
      settings: LyricsSettingsInput,
      subsonic: LoadOptions["subsonic"],
      artist: string,
      selectedKey: string | null | undefined,
      lrcLibUrl: string,
    ) {
      switch (source) {
        case "subsonic":
          return fetchSubsonic(subsonic, "getLyrics", {
            artist,
            title: song.title,
          }).pipe(
            Effect.map((data) => lyricsText(record(data?.lyrics)?.value)),
          );
        case "lrclib":
          return fetch(
            lrcLibUrl,
            {
              artist_name: artist,
              track_name: song.title,
              album_name: song.album || undefined,
              duration: formatDuration(song),
            },
            {
              "Lrclib-Client":
                "Aonsoku (https://github.com/realtvop/aonsoku-reborn)",
            },
          ).pipe(
            Effect.flatMap((response) =>
              response ? parseJson(response.body) : Effect.succeed(null),
            ),
            Effect.map(
              (data) =>
                lyricsText(record(data)?.syncedLyrics) ??
                lyricsText(record(data)?.plainLyrics),
            ),
          );
        case "custom":
          return fetchCustom(settings, artist, song.title, song).pipe(
            Effect.map((candidates) => {
              const candidate = selectLyricsCandidate(
                candidates, selectedKey, ({ id }) => id, false,
              );
              const text = lyricsText(candidate?.lyrics, candidate?.romaji);
              return text && { ...text, title: candidate?.title ?? "" };
            }),
          );
      }
    }

    // Transient failures leave the lookup eligible for retry. Cache expiry starts
    // when the host answers, and an explicit clear replaces the map in flight.
    function lookup<A>(
      key: string,
      cached: Effect.Effect<A, LyricsError>,
      request: Effect.Effect<A, LyricsError>,
      save: (value: A) => Effect.Effect<void, LyricsError>,
      found: (value: A) => boolean,
      empty: A,
      cacheOnly: boolean,
      // A usable cached value worth asking for again; it stays the answer
      // when the request brings nothing better.
      outdated: (value: A) => boolean = () => false,
    ) {
      return Effect.gen(function* () {
        const currentMisses = misses;
        const local = yield* cached.pipe(Effect.orElseSucceed(() => empty));
        const known = found(local);
        if (known && (cacheOnly || !outdated(local))) return local;
        if (cacheOnly) return empty;
        const fallback = known ? local : empty;

        const now = yield* Clock.currentTimeMillis;
        const expiresAt = currentMisses.get(key);
        if (expiresAt !== undefined && now < expiresAt) return fallback;
        currentMisses.delete(key);

        const answer = yield* Effect.result(request);
        if (answer._tag === "Failure" && !known) return empty;
        if (answer._tag === "Success" && found(answer.success)) {
          yield* save(answer.success).pipe(Effect.ignore);
          return answer.success;
        }
        const answeredAt = yield* Clock.currentTimeMillis;
        if (currentMisses.size >= negativeCapacity) {
          const oldest = currentMisses.keys().next();
          if (!oldest.done) currentMisses.delete(oldest.value);
        }
        currentMisses.set(key, answeredAt + negativeTtlMs);
        return fallback;
      });
    }

    function load({
      song,
      settings,
      subsonic,
      includeData = false,
      cacheOnly = false,
      lrcLibUrl = defaultLrcLibUrl,
    }: LoadOptions) {
      return Effect.gen(function* () {
        const key = songKey(song);
        const choice = yield* storage.getChoice({ songKey: key });
        const offsetMs = choice?.offsetMs ?? 0;
        const resolve = (data: LyricsData) =>
          LyricsParser.resolve(
            data,
            settings.showTranslation,
            durationMillis(song),
          );
        const response = (data: LyricsData) => ({
          result: resolve(data),
          offsetMs,
          ...(includeData && { data }),
        });
        const empty = { structured: [], text: null };
        if (choice?.disabled) return response(empty);

        const songId = { songId: song.id };
        const accountScope = subsonic
          ? [subsonicServerKey(subsonic.baseUrl), subsonic.query.u ?? null]
          : null;
        // A Companion preview is not on the server, so only the sources that
        // go by its title and artist are asked.
        const structured = isCompanionPreviewId(song.id)
          ? []
          : yield* lookup(
            JSON.stringify(["structured", accountScope, song.id]),
            storage.getStructured(songId),
            fetchSubsonic(subsonic, "getLyricsBySongId", { id: song.id }).pipe(
              Effect.map((data) =>
                readStructured(record(data?.lyricsList)?.structuredLyrics),
              ),
            ),
            (tracks) => storage.saveStructured({ ...songId, tracks }),
            (tracks) =>
              resolve({ structured: tracks, text: null })._tag !== "none",
            [],
            cacheOnly,
          );
        if (structured.length) return response({ structured, text: null });

        const sources = resolveLyricsSourceOrder(
          settings.sourcePriority,
          ["subsonic", "lrclib", "custom"],
          (source) => source !== "lrclib" || settings.lrcLibEnabled,
        );
        for (const source of sources) {
          const selectedKey = source === "custom" ? choice?.customKey : null;
          if (selectedKey && choice?.customBody) {
            const loaded = response({
              structured: [],
              text: choice.customBody,
            });
            if (loaded.result._tag !== "none") return loaded;
          }
          const artist =
            source === "lrclib" && settings.serverType?.toLowerCase() === "lms"
              ? song.artist.split(",", 1)[0].trim()
              : song.artist;
          const sourceUrl =
            source === "custom"
              ? settings.customServerUrl.trim()
              : source === "lrclib" && lrcLibUrl !== defaultLrcLibUrl
                ? lrcLibUrl
                : "";
          if (source === "custom" && !sourceUrl) continue;

          const cacheKey = JSON.stringify([
            source,
            song.id,
            artist,
            formatDuration(song),
            sourceUrl,
          ]);
          const cacheEntry = { songKey: key, cacheKey };
          // Selected lyrics live in the choice itself, and the key does not
          // tell them from the automatic match. The authorization value is a
          // credential, not part of the answer, so it stays out of the key.
          const persist = !selectedKey;
          const missKey = JSON.stringify([
            key,
            cacheKey,
            selectedKey,
            source === "custom" ? settings.customServerAuth : null,
            accountScope,
          ]);
          const text = yield* lookup(
            missKey,
            persist ? storage.getCachedText(cacheEntry) : Effect.succeed(null),
            fetchText(
              source,
              song,
              settings,
              subsonic,
              artist,
              selectedKey,
              lrcLibUrl,
            ),
            (text) =>
              persist && text
                ? storage.saveCachedText({ ...cacheEntry, text })
                : Effect.void,
            // Answers cached before may hold only the song's title and artist.
            (text) =>
              !(
                source === "custom" &&
                text &&
                isCreditsOnlyLyrics(text.value, song)
              ) && resolve({ structured: [], text })._tag !== "none",
            null,
            cacheOnly,
            // Older cache entries do not keep the title naming the provider.
            (text) => source === "custom" && text?.title == null,
          );
          const loaded = response({ structured: [], text });
          if (loaded.result._tag !== "none") return loaded;
        }
        return response(empty);
      });
    }

    return {
      load,
      searchCustom: ({ settings, artist, title }: CustomSearch) =>
        fetchCustom(settings, artist.trim(), title.trim()),
      setChoice: (
        song: LyricsSongQuery,
        input: Omit<LyricsChoice, "updatedAtMs"> | null,
      ) =>
        Effect.gen(function* () {
          const key = songKey(song);
          const choice = input
            ? { ...input, updatedAtMs: yield* Clock.currentTimeMillis }
            : null;
          yield* storage.saveChoice({
            songKey: key,
            choice,
            maxChoices: MAX_CHOICES,
          });
          // Copying keeps in-flight lookups from reinstating this song's old misses.
          const prefix = JSON.stringify([key]).slice(0, -1) + ",";
          misses = new Map(
            [...misses].filter(([entry]) => !entry.startsWith(prefix)),
          );
        }),
      clearNegativeCache: Effect.sync(() => {
        misses = new Map();
      }),
    };
  });
}

export class LyricsService extends Context.Service<
  LyricsService,
  Effect.Success<ReturnType<typeof makeLyricsService>>
>()("@aonsoku/core/LyricsService") {
  static readonly layer = Layer.effect(LyricsService, makeLyricsService());
}
