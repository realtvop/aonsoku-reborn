import { Context, Effect, Layer } from "effect";
import { HostHttp } from "../host/index.ts";
import { authParams, type SubsonicCredentials } from "./auth.ts";
import { buildRestUrl, type Query, queryParams, request } from "./client.ts";
import {
  type AlbumListOptions,
  type SearchOptions,
  type StarTarget,
  SubsonicError,
} from "./models.ts";
import {
  album,
  artist,
  collection,
  genre,
  items,
  type JsonObject,
  object,
  playlist,
  searchResult,
  serverInfo,
  song,
} from "./response.ts";
import { serverURLFallback } from "./server-url-fallback.ts";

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
    function send(endpoint: string, query: Query = [], readOnly = true) {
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
            request(http, url, endpoint, signed, query, timeoutMs, readOnly),
          () => routing.credentials() === credentials,
        );
        if (result.activeUrl !== activeUrl) {
          yield* routing.activate(result.activeUrl, credentials);
        }
        return result.value;
      });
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
        options: { readonly format: string | null; readonly maxBitRate: number | null },
      ) =>
        Effect.suspend(() => {
          const { account, activeUrl, authType, secret, server } = routing.credentials();
          return buildRestUrl(
            activeUrl,
            "stream",
            authParams(account.username, secret, authType, server.protocolVersion),
            queryParams({
              id: songId,
              estimateContentLength: true,
              format: options.format ?? undefined,
              maxBitRate: options.maxBitRate ?? undefined,
            }),
          );
        }),
      ping: () => Effect.map(send("ping"), serverInfo),
      getStarred2: () =>
        Effect.flatMap(send("getStarred2"), (response) =>
          readContainer(response, "starred2", searchResult),
        ),
      getAlbums: ({
        type,
        size = 10,
        offset = 0,
        fromYear,
        toYear,
        genre,
      }: AlbumListOptions) =>
        Effect.flatMap(
          send(
            "getAlbumList2",
            queryParams({
              type,
              size,
              offset,
              fromYear: type === "byYear" ? fromYear : undefined,
              toYear: type === "byYear" ? toYear : undefined,
              genre: type === "byGenre" ? genre : undefined,
            }),
          ),
          (response) =>
            readContainer(response, "albumList2", (list) =>
              collection(list.album, album),
            ),
        ),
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
        Effect.flatMap(send("search3", queryParams(options)), (response) =>
          readContainer(response, "searchResult3", searchResult),
        ),
      star: (target: StarTarget) => annotate("star", target),
      unstar: (target: StarTarget) => annotate("unstar", target),
      scrobble: ({ songId, timeMs, submission }: {
        readonly songId: string;
        readonly timeMs: number | null;
        readonly submission: boolean;
      }) =>
        Effect.asVoid(
          send(
            "scrobble",
            queryParams({ id: songId, submission, time: timeMs }),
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
