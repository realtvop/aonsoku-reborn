import { scrobbleQuery } from "./shared.ts";
import { Context, Effect, Layer } from "effect";
import { HostHttp } from "../host/index.ts";
import { authParams, type SubsonicCredentials } from "./auth.ts";
import {
  buildRestUrl,
  type Query,
  queryParams,
  request,
  requestWithHeaders,
} from "./client.ts";
import {
  type AlbumListOptions,
  type SearchOptions,
  type RadioStation,
  type RadioStationInput,
  type RandomSongsOptions,
  type StarTarget,
  SubsonicError,
} from "./models.ts";
import {
  album,
  albumInfo,
  artist,
  artistInfo,
  collection,
  genre,
  items,
  type JsonObject,
  object,
  playlist,
  radio,
  scanStatus,
  searchResult,
  serverInfo,
  song,
  user,
} from "./response.ts";
import { isServerAnswer, serverURLFallback } from "./server-url-fallback.ts";

/** How long each address may take to answer `isReachable`. */
const REACHABILITY_TIMEOUT_MS = 6_000;

interface SessionRouting {
  readonly credentials: () => SubsonicCredentials;
  readonly activate: (
    url: string,
    original: SubsonicCredentials,
  ) => Effect.Effect<void, SubsonicError>;
}

function makeSubsonicService(routing: SessionRouting) {
  return Effect.gen(function* () {
    const http = yield* HostHttp;
    function sendWithHeaders(
      endpoint: string,
      query: Query,
      readOnly: boolean,
      method?: string,
    ) {
      return Effect.gen(function* () {
        const credentials = routing.credentials();
        const { account, activeUrl, fallbackUrl, authType, secret, server } =
          credentials;
        const signed = authParams(
          account.username,
          secret,
          authType,
          server.protocolVersion,
        );
        const result = yield* serverURLFallback(
          { ...account, fallbackUrl, activeUrl },
          readOnly,
          (url, timeoutMs) =>
            requestWithHeaders(
              http,
              url,
              endpoint,
              signed,
              query,
              timeoutMs,
              readOnly,
              method,
            ),
          () => routing.credentials() === credentials,
        );
        if (result.activeUrl !== activeUrl) {
          yield* routing.activate(result.activeUrl, credentials);
        }
        return result.value;
      });
    }

    function send(
      endpoint: string,
      query: Query = [],
      readOnly = true,
      method?: string,
    ) {
      return sendWithHeaders(endpoint, query, readOnly, method).pipe(
        Effect.map(({ body }) => body),
      );
    }

    function getAlbumPage({
      type,
      size = 10,
      offset = 0,
      fromYear,
      toYear,
      genre,
    }: AlbumListOptions) {
      return Effect.flatMap(
        sendWithHeaders(
          "getAlbumList2",
          queryParams({
            type,
            size,
            offset,
            fromYear: type === "byYear" ? fromYear : undefined,
            toYear: type === "byYear" ? toYear : undefined,
            genre: type === "byGenre" ? genre : undefined,
          }),
          true,
        ),
        ({ body, headers }) => {
          const total = Number(
            Object.entries(headers).find(
              ([name]) => name.toLowerCase() === "x-total-count",
            )?.[1],
          );
          return readContainer(body, "albumList2", (list) => ({
            albums: collection(list.album, album),
            total: Number.isSafeInteger(total) && total > 0 ? total : 0,
          }));
        },
      );
    }

    function annotate(endpoint: "star" | "unstar", target: StarTarget) {
      const query: Query = [
        ...(target.songIds ?? []).map((id) => ["id", id] as const),
        ...(target.albumIds ?? []).map((id) => ["albumId", id] as const),
        ...(target.artistIds ?? []).map((id) => ["artistId", id] as const),
      ];
      return query.length
        ? Effect.asVoid(send(endpoint, query, false))
        : Effect.void;
    }

    function playlistDetail(payload: JsonObject, read = collection) {
      const summary = playlist(payload);
      return summary
        ? { playlist: summary, songs: read(payload.entry, song) }
        : null;
    }

    function decode<A>(read: () => A) {
      return Effect.try({
        try: read,
        catch: () => new SubsonicError({ kind: "invalidResponse" }),
      });
    }

    function readContainer<A>(
      response: JsonObject,
      key: string,
      read: (payload: JsonObject) => A,
    ) {
      const payload = response[key];
      return payload && typeof payload === "object" && !Array.isArray(payload)
        ? decode(() => read(object(payload)))
        : Effect.fail(new SubsonicError({ kind: "invalidResponse" }));
    }

    return {
      getAccount: () => routing.credentials().account,
      getServerInfo: () => routing.credentials().server,
      buildStreamUrl: (
        songId: string,
        options: {
          readonly format: string | null;
          readonly maxBitRate: number | null;
        },
      ) =>
        Effect.suspend(() => {
          const { account, activeUrl, authType, secret, server } =
            routing.credentials();
          return buildRestUrl(
            activeUrl,
            "stream",
            authParams(
              account.username,
              secret,
              authType,
              server.protocolVersion,
            ),
            queryParams({
              id: songId,
              estimateContentLength: true,
              format: options.format ?? undefined,
              maxBitRate: options.maxBitRate ?? undefined,
            }),
          );
        }),
      ping: () => Effect.map(send("ping"), serverInfo),
      /**
       * Whether the server answers at any of its addresses, all asked at once.
       * When only another one than the active address answers, it becomes the
       * active one, for streams too.
       */
      isReachable: () =>
        Effect.gen(function* () {
          const credentials = routing.credentials();
          const { account, activeUrl, authType, fallbackUrl, secret, server } =
            credentials;
          const signed = authParams(
            account.username,
            secret,
            authType,
            server.protocolVersion,
          );
          const urls = [
            ...new Set([activeUrl, account.primaryServerUrl, fallbackUrl]),
          ].filter((url) => url !== null);
          const answers = yield* Effect.all(
            urls.map((url) =>
              request(
                http,
                url,
                "ping",
                signed,
                [],
                REACHABILITY_TIMEOUT_MS,
              ).pipe(
                Effect.as(true),
                Effect.catch((error) => Effect.succeed(isServerAnswer(error))),
              ),
            ),
            { concurrency: "unbounded" },
          );
          const answering = urls[answers.indexOf(true)];
          if (answering === undefined) return false;
          if (answering !== activeUrl) {
            yield* Effect.ignore(routing.activate(answering, credentials));
          }
          return true;
        }),
      getSong: (id: string) =>
        Effect.flatMap(send("getSong", [["id", id]]), (response) =>
          readContainer(response, "song", (value) => {
            const result = song(value);
            if (result?.id !== id)
              throw new SubsonicError({ kind: "invalidResponse" });
            return result;
          }),
        ),
      getRadios: () =>
        Effect.flatMap(send("getInternetRadioStations"), (response) =>
          readContainer(response, "internetRadioStations", (stations) =>
            items(stations.internetRadioStation, radio),
          ),
        ),
      createRadio: ({
        name,
        streamUrl,
        homePageUrl,
      }: typeof RadioStationInput.Type) =>
        Effect.asVoid(
          send(
            "createInternetRadioStation",
            queryParams({ name, streamUrl, homepageUrl: homePageUrl ?? "" }),
            false,
            "POST",
          ),
        ),
      updateRadio: ({
        id,
        name,
        streamUrl,
        homePageUrl,
      }: typeof RadioStation.Type) =>
        Effect.asVoid(
          send(
            "updateInternetRadioStation",
            queryParams({
              id,
              name,
              streamUrl,
              homepageUrl: homePageUrl ?? "",
            }),
            false,
          ),
        ),
      deleteRadio: (id: string) =>
        Effect.asVoid(send("deleteInternetRadioStation", [["id", id]], false)),
      setRating: (id: string, rating: number) =>
        rating < 0 || rating > 5
          ? Effect.fail(new SubsonicError({ kind: "invalidRequest" }))
          : Effect.asVoid(
              send("setRating", queryParams({ id, rating }), false),
            ),
      getAlbumInfo: (id: string) =>
        Effect.flatMap(send("getAlbumInfo2", [["id", id]]), (response) =>
          readContainer(response, "albumInfo", albumInfo),
        ),
      getArtistInfo: (id: string) =>
        Effect.flatMap(
          send("getArtistInfo2", queryParams({ id, includeNotPresent: false })),
          (response) => readContainer(response, "artistInfo2", artistInfo),
        ),
      getTopSongs: (artistName: string, count: number) =>
        Effect.flatMap(
          send("getTopSongs", queryParams({ artist: artistName, count })),
          (response) =>
            readContainer(response, "topSongs", (top) =>
              collection(top.song, song),
            ),
        ),
      getRandomSongs: ({
        size = 10,
        genre,
        fromYear,
        toYear,
      }: RandomSongsOptions) =>
        Effect.flatMap(
          send(
            "getRandomSongs",
            queryParams({ size, genre, fromYear, toYear }),
          ),
          (response) =>
            readContainer(response, "randomSongs", (random) =>
              collection(random.song, song),
            ),
        ),
      getSongsByGenre: (genreName: string, count: number, offset: number) =>
        Effect.flatMap(
          send(
            "getSongsByGenre",
            queryParams({ genre: genreName, count, offset }),
          ),
          (response) =>
            readContainer(response, "songsByGenre", (byGenre) =>
              collection(byGenre.song, song),
            ),
        ),
      getUser: (username: string) =>
        Effect.flatMap(send("getUser", [["username", username]]), (response) =>
          decode(() => {
            const result = user(object(response.user));
            if (result === null)
              throw new SubsonicError({ kind: "invalidResponse" });
            return result;
          }),
        ),
      getScanStatus: () =>
        Effect.flatMap(send("getScanStatus"), (response) =>
          readContainer(response, "scanStatus", scanStatus),
        ),
      startScan: () =>
        Effect.flatMap(send("startScan", [], false), (response) =>
          readContainer(response, "scanStatus", scanStatus),
        ),
      getStarred2: () =>
        Effect.flatMap(send("getStarred2"), (response) =>
          readContainer(response, "starred2", searchResult),
        ),
      getAlbumPage,
      getAlbums: (options: AlbumListOptions) =>
        Effect.map(getAlbumPage(options), ({ albums }) => albums),
      getAlbum: (id: string) =>
        Effect.flatMap(send("getAlbum", [["id", id]]), (response) => {
          const payload = object(response.album);
          const summary = album(payload);
          return summary?.id === id
            ? decode(() => ({
                album: summary,
                songs: collection(payload.song, song),
              }))
            : Effect.fail(new SubsonicError({ kind: "invalidResponse" }));
        }),
      getArtists: () =>
        Effect.flatMap(send("getArtists"), (response) =>
          readContainer(response, "artists", (artists) =>
            collection(artists.index, (index) =>
              collection(index.artist, artist),
            ).flat(),
          ),
        ),
      getArtist: (id: string) =>
        Effect.flatMap(send("getArtist", [["id", id]]), (response) => {
          const payload = object(response.artist);
          const summary = artist(payload);
          return summary?.id === id
            ? decode(() => ({
                artist: summary,
                albums: collection(payload.album, album),
              }))
            : Effect.fail(new SubsonicError({ kind: "invalidResponse" }));
        }),
      getPlaylists: () =>
        Effect.flatMap(send("getPlaylists"), (response) =>
          readContainer(response, "playlists", (playlists) =>
            collection(playlists.playlist, playlist),
          ),
        ),
      getPlaylist: (id: string) =>
        Effect.flatMap(send("getPlaylist", [["id", id]]), (response) =>
          decode(() => {
            const detail = playlistDetail(object(response.playlist));
            if (detail?.playlist.id !== id)
              throw new SubsonicError({ kind: "invalidResponse" });
            return detail;
          }),
        ),
      createPlaylist: (name: string, songIds: readonly string[]) =>
        Effect.map(
          send(
            "createPlaylist",
            [["name", name], ...songIds.map((id) => ["songId", id] as const)],
            false,
          ),
          (response) => playlistDetail(object(response.playlist), items),
        ),
      replacePlaylistSongs: (id: string, songIds: readonly string[]) =>
        Effect.map(
          send(
            "createPlaylist",
            [
              ["playlistId", id],
              ...songIds.map((songId) => ["songId", songId] as const),
            ],
            false,
          ),
          (response) => playlistDetail(object(response.playlist), items),
        ),
      updatePlaylist: (
        id: string,
        changes: {
          readonly name?: string;
          readonly comment?: string;
          readonly isPublic?: boolean;
          readonly songIdsToAdd?: readonly string[];
          readonly songIndexesToRemove?: readonly number[];
        },
      ) => {
        const query: Query = [
          ...queryParams({
            name: changes.name,
            comment: changes.comment,
            public: changes.isPublic,
          }),
          ...(changes.songIdsToAdd ?? []).map(
            (id) => ["songIdToAdd", id] as const,
          ),
          ...(changes.songIndexesToRemove ?? []).map(
            (index) => ["songIndexToRemove", String(index)] as const,
          ),
        ];
        return query.length
          ? Effect.asVoid(
              send("updatePlaylist", [["playlistId", id], ...query], false),
            )
          : Effect.void;
      },
      deletePlaylist: (id: string) =>
        Effect.asVoid(send("deletePlaylist", [["id", id]], false)),
      getGenres: () =>
        Effect.flatMap(send("getGenres"), (response) =>
          readContainer(response, "genres", (genres) =>
            collection(genres.genre, genre),
          ),
        ),
      search3: (options: SearchOptions) =>
        Effect.flatMap(
          send(
            "search3",
            queryParams({
              ...options,
              query:
                options.query ||
                (routing.credentials().server.serverType === "navidrome"
                  ? '""'
                  : ""),
            }),
          ),
          (response) => readContainer(response, "searchResult3", searchResult),
        ),
      star: (target: StarTarget) => annotate("star", target),
      unstar: (target: StarTarget) => annotate("unstar", target),
      scrobble: ({
        songId,
        timeMs,
        submission,
      }: {
        readonly songId: string;
        readonly timeMs: number | null;
        readonly submission: boolean;
      }) =>
        Effect.asVoid(
          send(
            "scrobble",
            queryParams(scrobbleQuery(songId, submission, timeMs)),
            false,
          ),
        ),
    };
  });
}

export class SubsonicService extends Context.Service<
  SubsonicService,
  Effect.Success<ReturnType<typeof makeSubsonicService>>
>()("@aonsoku/core/SubsonicService") {
  static layer(routing: SessionRouting) {
    return Layer.effect(SubsonicService, makeSubsonicService(routing));
  }
}
