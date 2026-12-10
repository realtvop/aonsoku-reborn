import { Effect, Schema } from "effect";
import { Rpc, RpcGroup } from "effect/rpc";
import { SessionScope } from "../session/session-scope.ts";
import {
  SubsonicAlbumDetail,
  SubsonicArtistDetail,
  SubsonicError,
  SubsonicPlaylist,
  SubsonicPlaylistDetail,
  SubsonicSong,
} from "../subsonic/models.ts";
import { SubsonicService } from "../subsonic/subsonic-service.ts";
import { HomeCarousel } from "./home-carousel.ts";
import { LibraryService } from "./library-service.ts";
import {
  AlbumQuery,
  ArtistQuery,
  GenreQuery,
  HomeSection,
  HomeSnapshot,
  LibraryAlbum,
  LibraryArtist,
  LibraryError,
  LibraryGenre,
  LibraryPlaylist,
  LibrarySearch,
  LibrarySearchResult,
  LibrarySong,
  PlaylistCreate,
  PlaylistQuery,
  PlaylistReorder,
  PlaylistSongsQuery,
  PlaylistUpdate,
  SongQuery,
  SyncMode,
  SyncProgress,
} from "./models.ts";
import { SyncService, syncProgressStream } from "./sync-service.ts";

const error = Schema.Union([LibraryError, SubsonicError]);
type DomainError = typeof error.Type;

export const LibraryRpcs = RpcGroup.make(
  Rpc.make("Library.queryAlbums", {
    payload: AlbumQuery,
    success: Schema.Array(LibraryAlbum),
    error,
  }),
  Rpc.make("Library.queryArtists", {
    payload: ArtistQuery,
    success: Schema.Array(LibraryArtist),
    error,
  }),
  Rpc.make("Library.querySongs", {
    payload: SongQuery,
    success: Schema.Array(LibrarySong),
    error,
  }),
  Rpc.make("Library.queryPlaylists", {
    payload: PlaylistQuery,
    success: Schema.Array(LibraryPlaylist),
    error,
  }),
  Rpc.make("Library.queryPlaylistSongs", {
    payload: PlaylistSongsQuery,
    success: Schema.Array(LibrarySong),
    error,
  }),
  Rpc.make("Library.queryGenres", {
    payload: GenreQuery,
    success: Schema.Array(LibraryGenre),
    error,
  }),
  Rpc.make("Library.search", {
    payload: LibrarySearch,
    success: LibrarySearchResult,
    error,
  }),
  Rpc.make("Library.countAlbums", {
    payload: AlbumQuery,
    success: Schema.Int,
    error,
  }),
  Rpc.make("Library.countSongs", {
    payload: SongQuery,
    success: Schema.Int,
    error,
  }),
  Rpc.make("Library.rememberSongs", {
    payload: { songs: Schema.Array(SubsonicSong) },
    error,
  }),
  Rpc.make("Library.refreshFavorites", { error }),
  Rpc.make("Library.refreshPlaylists", {
    success: Schema.Array(SubsonicPlaylist),
    error,
  }),
  Rpc.make("Library.refreshAlbum", {
    payload: { id: Schema.String },
    success: SubsonicAlbumDetail,
    error,
  }),
  Rpc.make("Library.refreshArtist", {
    payload: { id: Schema.String },
    success: SubsonicArtistDetail,
    error,
  }),
  Rpc.make("Library.refreshPlaylist", {
    payload: { id: Schema.String },
    success: SubsonicPlaylistDetail,
    error,
  }),
  Rpc.make("Library.seedHome", { payload: HomeSnapshot, error }),
  Rpc.make("Library.createPlaylist", {
    payload: PlaylistCreate,
    success: Schema.NullOr(Schema.String),
    error,
  }),
  Rpc.make("Library.updatePlaylist", { payload: PlaylistUpdate, error }),
  Rpc.make("Library.reorderPlaylist", { payload: PlaylistReorder, error }),
  Rpc.make("Library.deletePlaylist", { payload: { id: Schema.String }, error }),
  Rpc.make("Library.getHome", {
    payload: {
      manual: Schema.optional(Schema.Boolean),
      offline: Schema.optional(Schema.Boolean),
    },
    success: HomeSnapshot,
    error,
  }),
  Rpc.make("Library.refreshHomeSection", {
    payload: { section: HomeSection, offline: Schema.optional(Schema.Boolean) },
    success: Schema.Array(LibraryAlbum),
    error,
  }),
);

export const SyncRpcs = RpcGroup.make(
  Rpc.make("Sync.run", {
    payload: { mode: SyncMode },
    success: SyncProgress,
    error,
    stream: true,
  }),
);

export const LibraryRpcHandlers = LibraryRpcs.toLayer(
  Effect.gen(function* () {
    const session = yield* SessionScope;
    const library = yield* LibraryService;
    const home = yield* HomeCarousel;
    const withClient = <A>(
      body: (
        client: SubsonicService["Service"],
      ) => Effect.Effect<A, DomainError>,
    ) => session.run(Effect.flatMap(SubsonicService, body));

    return {
      "Library.queryAlbums": (query) => session.run(library.queryAlbums(query)),
      "Library.queryArtists": (query) =>
        session.run(library.queryArtists(query)),
      "Library.querySongs": (query) => session.run(library.querySongs(query)),
      "Library.queryPlaylists": (query) =>
        session.run(library.queryPlaylists(query)),
      "Library.queryPlaylistSongs": (query) =>
        session.run(library.queryPlaylistSongs(query)),
      "Library.queryGenres": (query) => session.run(library.queryGenres(query)),
      "Library.search": (query) => session.run(library.search(query)),
      "Library.countAlbums": (query) => session.run(library.countAlbums(query)),
      "Library.countSongs": (query) => session.run(library.countSongs(query)),
      "Library.rememberSongs": ({ songs }) =>
        session.run(library.rememberSongs(songs)),
      "Library.refreshFavorites": () => withClient(library.refreshFavorites),
      "Library.refreshPlaylists": () => withClient(library.refreshPlaylists),
      "Library.refreshAlbum": ({ id }) =>
        withClient((client) => library.refreshAlbum(client, id)),
      "Library.refreshArtist": ({ id }) =>
        withClient((client) => library.refreshArtist(client, id)),
      "Library.refreshPlaylist": ({ id }) =>
        withClient((client) => library.refreshPlaylist(client, id)),
      "Library.seedHome": (snapshot) =>
        withClient((client) => home.seed(client.getAccount(), snapshot)),
      "Library.createPlaylist": (request) =>
        withClient((client) => library.createPlaylist(client, request)),
      "Library.updatePlaylist": (request) =>
        withClient((client) => library.updatePlaylist(client, request)),
      "Library.reorderPlaylist": (request) =>
        withClient((client) => library.reorderPlaylist(client, request)),
      "Library.deletePlaylist": ({ id }) =>
        withClient((client) => library.deletePlaylist(client, id)),
      "Library.getHome": (options) =>
        withClient((client) => home.get(client.getAccount(), client, options)),
      "Library.refreshHomeSection": ({ section, offline }) =>
        withClient((client) =>
          home.refreshSection(client.getAccount(), client, section, offline),
        ),
    };
  }),
);

export const SyncRpcHandlers = SyncRpcs.toLayer(
  Effect.gen(function* () {
    const session = yield* SessionScope;
    const sync = yield* SyncService;
    return {
      "Sync.run": ({ mode }) =>
        syncProgressStream((emit) => session.run(sync.run(mode, emit))),
    };
  }),
);
