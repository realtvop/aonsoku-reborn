import { Effect, Schema } from "effect";
import { Rpc, RpcGroup } from "effect/rpc";
import { SessionScope } from "../session/session-scope.ts";
import {
  AlbumListOptions,
  SearchOptions,
  StarTarget,
  SubsonicAlbum,
  SubsonicAlbumDetail,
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
      const run = <A, R>(
        request: (
          client: SubsonicService["Service"],
        ) => Effect.Effect<A, SubsonicError, R>,
      ) => session.run(Effect.flatMap(SubsonicService, request));
      return {
        "Subsonic.ping": () => run((client) => client.ping()),
        "Subsonic.getAlbumList": (options) =>
          run((client) => client.getAlbums(options)),
        "Subsonic.getAlbum": ({ id }) => run((client) => client.getAlbum(id)),
        "Subsonic.getArtist": ({ id }) => run((client) => client.getArtist(id)),
        "Subsonic.getPlaylist": ({ id }) =>
          run((client) => client.getPlaylist(id)),
        "Subsonic.search3": (options) =>
          run((client) => client.search3(options)),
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
