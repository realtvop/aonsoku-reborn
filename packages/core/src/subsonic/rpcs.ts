import { Effect, Schema } from "effect";
import { Rpc, RpcGroup } from "effect/rpc";
import { HostHttp } from "../host/index.ts";
import { probeServer } from "./client.ts";
import { SessionScope } from "../session/session-scope.ts";
import {
  AlbumListOptions,
  SearchOptions,
  RadioStation,
  RadioStationInput,
  RandomSongsOptions,
  SongsByGenreOptions,
  StarTarget,
  TopSongsOptions,
  SubsonicAlbumInfo,
  SubsonicArtistInfo,
  SubsonicPlaylist,
  SubsonicScanStatus,
  SubsonicUser,
  SubsonicAlbum,
  SubsonicAlbumDetail,
  SubsonicArtist,
  SubsonicGenre,
  SubsonicSong,
  SubsonicArtistDetail,
  SubsonicError,
  SubsonicPlaylistDetail,
  SubsonicSearchResult,
  SubsonicServerInfo,
} from "./models.ts";
import { SubsonicService } from "./subsonic-service.ts";

const ID = { id: Schema.String };
const error = SubsonicError;

export const SubsonicRpcs = RpcGroup.make(
  Rpc.make("Subsonic.ping", { success: SubsonicServerInfo, error }),
  Rpc.make("Subsonic.getAlbumList", {
    payload: AlbumListOptions,
    success: Schema.Array(SubsonicAlbum),
    error,
  }),
  Rpc.make("Subsonic.getAlbumPage", {
    payload: AlbumListOptions,
    success: Schema.Struct({
      albums: Schema.Array(SubsonicAlbum),
      total: Schema.Int,
    }),
    error,
  }),
  Rpc.make("Subsonic.getAlbum", {
    payload: ID,
    success: SubsonicAlbumDetail,
    error,
  }),
  Rpc.make("Subsonic.getArtist", {
    payload: ID,
    success: SubsonicArtistDetail,
    error,
  }),
  Rpc.make("Subsonic.getPlaylist", {
    payload: ID,
    success: SubsonicPlaylistDetail,
    error,
  }),
  Rpc.make("Subsonic.search3", {
    payload: SearchOptions,
    success: SubsonicSearchResult,
    error,
  }),
  Rpc.make("Subsonic.probeServer", {
    payload: { url: Schema.String },
    success: SubsonicServerInfo,
    error,
  }),
  Rpc.make("Subsonic.getArtists", {
    success: Schema.Array(SubsonicArtist),
    error,
  }),
  Rpc.make("Subsonic.getGenres", {
    success: Schema.Array(SubsonicGenre),
    error,
  }),
  Rpc.make("Subsonic.getSong", { payload: ID, success: SubsonicSong, error }),
  Rpc.make("Subsonic.getRadios", {
    success: Schema.Array(RadioStation),
    error,
  }),
  Rpc.make("Subsonic.createRadio", { payload: RadioStationInput, error }),
  Rpc.make("Subsonic.updateRadio", { payload: RadioStation, error }),
  Rpc.make("Subsonic.deleteRadio", { payload: ID, error }),
  Rpc.make("Subsonic.setRating", {
    payload: { id: Schema.String, rating: Schema.Int },
    error,
  }),
  Rpc.make("Subsonic.getAlbumInfo", {
    payload: ID,
    success: SubsonicAlbumInfo,
    error,
  }),
  Rpc.make("Subsonic.getArtistInfo", {
    payload: ID,
    success: SubsonicArtistInfo,
    error,
  }),
  Rpc.make("Subsonic.getTopSongs", {
    payload: TopSongsOptions,
    success: Schema.Array(SubsonicSong),
    error,
  }),
  Rpc.make("Subsonic.getRandomSongs", {
    payload: RandomSongsOptions,
    success: Schema.Array(SubsonicSong),
    error,
  }),
  Rpc.make("Subsonic.getSongsByGenre", {
    payload: SongsByGenreOptions,
    success: Schema.Array(SubsonicSong),
    error,
  }),
  Rpc.make("Subsonic.getStarred", { success: SubsonicSearchResult, error }),
  Rpc.make("Subsonic.getPlaylists", {
    success: Schema.Array(SubsonicPlaylist),
    error,
  }),
  Rpc.make("Subsonic.getUser", {
    payload: { username: Schema.String },
    success: SubsonicUser,
    error,
  }),
  Rpc.make("Subsonic.getScanStatus", { success: SubsonicScanStatus, error }),
  Rpc.make("Subsonic.startScan", { success: SubsonicScanStatus, error }),
  Rpc.make("Subsonic.star", { payload: StarTarget, error }),
  Rpc.make("Subsonic.unstar", { payload: StarTarget, error }),
);

export function makeSubsonicRpcHandlers<R = never>(
  annotate?: (
    client: SubsonicService["Service"],
    target: typeof StarTarget.Type,
    starred: boolean,
  ) => Effect.Effect<void, SubsonicError, R>,
) {
  return SubsonicRpcs.toLayer(
    Effect.gen(function* () {
      const session = yield* SessionScope;
      const http = yield* HostHttp;
      const run = <A, R>(
        request: (
          client: SubsonicService["Service"],
        ) => Effect.Effect<A, SubsonicError, R>,
      ) => session.run(Effect.flatMap(SubsonicService, request));
      return {
        "Subsonic.ping": () => run((client) => client.ping()),
        "Subsonic.getAlbumList": (options) =>
          run((client) => client.getAlbums(options)),
        "Subsonic.getAlbumPage": (options) =>
          run((client) => client.getAlbumPage(options)),
        "Subsonic.getAlbum": ({ id }) => run((client) => client.getAlbum(id)),
        "Subsonic.getArtist": ({ id }) => run((client) => client.getArtist(id)),
        "Subsonic.getPlaylist": ({ id }) =>
          run((client) => client.getPlaylist(id)),
        "Subsonic.search3": (options) =>
          run((client) => client.search3(options)),
        "Subsonic.probeServer": ({ url }) => probeServer(http, url),
        "Subsonic.getArtists": () => run((client) => client.getArtists()),
        "Subsonic.getGenres": () => run((client) => client.getGenres()),
        "Subsonic.getSong": ({ id }) => run((client) => client.getSong(id)),
        "Subsonic.getRadios": () => run((client) => client.getRadios()),
        "Subsonic.createRadio": (input) =>
          run((client) => client.createRadio(input)),
        "Subsonic.updateRadio": (input) =>
          run((client) => client.updateRadio(input)),
        "Subsonic.deleteRadio": ({ id }) =>
          run((client) => client.deleteRadio(id)),
        "Subsonic.setRating": ({ id, rating }) =>
          run((client) => client.setRating(id, rating)),
        "Subsonic.getAlbumInfo": ({ id }) =>
          run((client) => client.getAlbumInfo(id)),
        "Subsonic.getArtistInfo": ({ id }) =>
          run((client) => client.getArtistInfo(id)),
        "Subsonic.getTopSongs": ({ artist, count }) =>
          run((client) => client.getTopSongs(artist, count ?? 50)),
        "Subsonic.getRandomSongs": (options) =>
          run((client) => client.getRandomSongs(options)),
        "Subsonic.getSongsByGenre": ({ genre, count, offset }) =>
          run((client) =>
            client.getSongsByGenre(genre, count ?? 10, offset ?? 0),
          ),
        "Subsonic.getStarred": () => run((client) => client.getStarred2()),
        "Subsonic.getPlaylists": () => run((client) => client.getPlaylists()),
        "Subsonic.getUser": ({ username }) =>
          run((client) => client.getUser(username)),
        "Subsonic.getScanStatus": () => run((client) => client.getScanStatus()),
        "Subsonic.startScan": () => run((client) => client.startScan()),
        "Subsonic.star": (target) =>
          run(
            (client) => annotate?.(client, target, true) ?? client.star(target),
          ),
        "Subsonic.unstar": (target) =>
          run(
            (client) =>
              annotate?.(client, target, false) ?? client.unstar(target),
          ),
      };
    }),
  );
}

export const SubsonicRpcHandlers = makeSubsonicRpcHandlers();
