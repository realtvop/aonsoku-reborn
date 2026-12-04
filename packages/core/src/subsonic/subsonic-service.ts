import { Context, Effect, Layer } from "effect";
import { HostHttp } from "../host/index.ts";
import { authParams, type SubsonicCredentials } from "./auth.ts";
import { type Query, queryParams, request } from "./client.ts";
import {
  type AlbumListOptions,
  type SearchOptions,
  type StarTarget,
  SubsonicError,
} from "./models.ts";
import {
  album,
  artist,
  genre,
  items,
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
            request(http, url, endpoint, signed, query, timeoutMs),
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

    return {
      ping: () => Effect.map(send("ping"), serverInfo),
      getStarred2: () =>
        Effect.map(send("getStarred2"), (response) =>
          searchResult(object(response.starred2)),
        ),
      getAlbums: ({
        type,
        size = 10,
        offset = 0,
        fromYear,
        toYear,
        genre,
      }: AlbumListOptions) =>
        Effect.map(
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
          (response) => items(object(response.albumList2).album, album),
        ),
      getAlbum: (id: string) =>
        Effect.flatMap(send("getAlbum", [["id", id]]), (response) => {
          const payload = object(response.album);
          const summary = album(payload);
          return summary
            ? Effect.succeed({
                album: summary,
                songs: items(payload.song, song),
              })
            : Effect.fail(new SubsonicError({ kind: "invalidResponse" }));
        }),
      getArtists: () =>
        Effect.map(send("getArtists"), (response) =>
          items(object(response.artists).index, (index) =>
            items(index.artist, artist),
          ).flat(),
        ),
      getArtist: (id: string) =>
        Effect.flatMap(send("getArtist", [["id", id]]), (response) => {
          const payload = object(response.artist);
          const summary = artist(payload);
          return summary
            ? Effect.succeed({
                artist: summary,
                albums: items(payload.album, album),
              })
            : Effect.fail(new SubsonicError({ kind: "invalidResponse" }));
        }),
      getPlaylists: () =>
        Effect.map(send("getPlaylists"), (response) =>
          items(object(response.playlists).playlist, playlist),
        ),
      getPlaylist: (id: string) =>
        Effect.flatMap(send("getPlaylist", [["id", id]]), (response) => {
          const payload = object(response.playlist);
          const summary = playlist(payload);
          return summary
            ? Effect.succeed({
                playlist: summary,
                songs: items(payload.entry, song),
              })
            : Effect.fail(new SubsonicError({ kind: "invalidResponse" }));
        }),
      getGenres: () =>
        Effect.map(send("getGenres"), (response) =>
          items(object(response.genres).genre, genre),
        ),
      search3: (options: SearchOptions) =>
        Effect.map(send("search3", queryParams(options)), (response) =>
          searchResult(object(response.searchResult3)),
        ),
      star: (target: StarTarget) => annotate("star", target),
      unstar: (target: StarTarget) => annotate("unstar", target),
      scrobble: (songId: string, submission: boolean, timeMs?: number) =>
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
