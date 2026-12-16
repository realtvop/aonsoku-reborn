import { Clock, Context, Effect, Layer, Schema, Semaphore } from "effect";
import { erasePreferenceDocuments } from "../coordination/preference-store.ts";
import type { AccountScope } from "../session/account.ts";
import {
  type StarTarget,
  SubsonicError,
  type SubsonicPlaylistDetail,
  type SubsonicSong,
} from "../subsonic/models.ts";
import { object, song, timestamp } from "../subsonic/response.ts";
import type { SubsonicService } from "../subsonic/subsonic-service.ts";
import { libraryLetter } from "./letter-index.ts";
import {
  type AlbumQuery,
  AlbumRow,
  type ArtistQuery,
  ArtistRow,
  FAVORITE_SONGS_ID,
  FAVORITE_SONGS_NAME,
  type GenreQuery,
  GenreRow,
  LibraryError,
  type LibrarySearch,
  type PlaylistCreate,
  type PlaylistQuery,
  type PlaylistReorder,
  PlaylistRow,
  type PlaylistSongsQuery,
  type PlaylistUpdate,
  type SongQuery,
  SongRow,
} from "./models.ts";
import { writePlaylistOrder } from "./playlist-reorder.ts";
import {
  eraseSearchKeys,
  isLatinSearch,
  makeSearchIndex,
  type SqlFilter,
  searchFilters,
} from "./search-index.ts";
import { CoreSqlClient, statement } from "./sql-client.ts";
import {
  insertSongIfAbsent,
  removePlaylist,
  saveAlbum,
  saveArtist,
  savePlaylist,
  savePlaylistDetail,
  saveSong,
  replaceFavorites,
} from "./writes.ts";

type Options = typeof ArtistQuery.Type;
type Filter = SqlFilter;

function idFilter(options: Options): Filter[] {
  if (options.ids === undefined) return [];
  if (options.ids.length === 0) return [["0 = 1"]];
  return [
    ["id IN (" + options.ids.map(() => "?").join(", ") + ")", ...options.ids],
  ];
}

function page({ wholeList, limit, offset }: Options) {
  return wholeList
    ? [-1, 0]
    : [limit === undefined ? -1 : Math.max(0, limit), Math.max(0, offset ?? 0)];
}

function select(
  source: string,
  filters: readonly Filter[],
  order: string,
  options: Options,
  first?: Filter,
) {
  const where = filters.length
    ? " WHERE " + filters.map(([clause]) => clause).join(" AND ")
    : "";
  return statement(
    source +
      where +
      " ORDER BY " +
      (first ? "CASE WHEN " + first[0] + " THEN 0 ELSE 1 END, " : "") +
      order +
      " LIMIT ? OFFSET ?",
    ...filters.flatMap(([, ...params]) => params),
    ...(first?.slice(1) ?? []),
    ...page(options),
  );
}

/** In a ranked search, names as typed come before their pinyin or romaji. */
function typedFirst(
  query: string | undefined,
  columns: readonly string[],
): Filter | undefined {
  if (!isLatinSearch(query)) return undefined;
  const filters = searchFilters(query, columns, false);
  return [
    filters.map(([condition]) => condition).join(" AND "),
    ...filters.flatMap(([, ...params]) => params),
  ];
}

const albumColumns = ["name", "artist", "genre"];
const artistColumns = ["name", "sortName"];
const songColumns = ["title", "artist", "album", "sortName"];

function orderBy(column: string, ascending: boolean, secondary: string) {
  return column + (ascending ? " ASC, " : " DESC, ") + secondary;
}

function withLetter<A>(item: A, name: string): A & { readonly letter: string } {
  return { ...item, letter: libraryLetter(name) };
}

export function libraryAlbum(album: typeof AlbumRow.Type) {
  return withLetter(album, album.name);
}

function grouped<A extends { readonly letter: string }>(
  rows: A[],
  options: Options,
  byName: boolean,
  ascending: boolean,
) {
  if (
    !byName ||
    options.search?.trim() ||
    (!options.wholeList && (options.limit !== undefined || options.offset))
  )
    return rows;
  const rank = (letter: string) => (letter === "#" ? 91 : letter.charCodeAt(0));
  return rows.sort(
    (a, b) => (rank(a.letter) - rank(b.letter)) * (ascending ? 1 : -1),
  );
}

const albumOrders = {
  name: ["name COLLATE NOCASE", true],
  artist: ["artist COLLATE NOCASE", true],
  recentlyAdded: ["created", false],
  recentlyPlayed: ["played", false],
  mostPlayed: ["COALESCE(playCount, 0)", false],
  starred: ["starredAt", false],
  yearNewest: ["COALESCE(year, 0)", false],
  yearOldest: ["COALESCE(year, 0)", true],
  random: ["RANDOM()", true],
} as const;

const songOrders = {
  title: ["title COLLATE NOCASE", true, "artist COLLATE NOCASE ASC, id ASC"],
  artist: ["artist COLLATE NOCASE", true, "title COLLATE NOCASE ASC, id ASC"],
  album: ["album COLLATE NOCASE", true, "discNumber ASC, track ASC, id ASC"],
  genre: [
    "genre COLLATE NOCASE",
    true,
    "artist COLLATE NOCASE ASC, title COLLATE NOCASE ASC, id ASC",
  ],
  lastAdded: ["created", false, "title COLLATE NOCASE ASC, id ASC"],
  duration: ["duration", true, "title COLLATE NOCASE ASC, id ASC"],
  playCount: [
    "COALESCE(playCount, 0)",
    false,
    "title COLLATE NOCASE ASC, id ASC",
  ],
  starred: ["starredAt", false, "id ASC"],
  albumOrder: [
    "COALESCE(discNumber, 0)",
    true,
    "COALESCE(track, 0) ASC, id ASC",
  ],
} as const;

const playlistOrders = {
  name: ["name COLLATE NOCASE", true],
  created: ["created", false],
  changed: ["changed", false],
  songCount: ["songCount", false],
  duration: ["duration", false],
  starred: ["starredAt", false],
} as const;

const genreOrders = {
  name: ["value COLLATE NOCASE", true],
  songCount: ["songCount", false],
  albumCount: ["albumCount", false],
} as const;

function sqlError<A, E, R>(effect: Effect.Effect<A, E, R>) {
  return Effect.mapError(effect, () => new LibraryError({ kind: "storage" }));
}

const makeLibrary = Effect.gen(function* () {
  const sql = yield* CoreSqlClient;
  const writeLock = yield* Semaphore.make(1);
  const searchIndex = yield* makeSearchIndex(sql);

  function albumFilters(options: typeof AlbumQuery.Type) {
    const sort = options.sort;
    const filters = searchFilters(options.search, albumColumns);
    if (options.artistId !== undefined)
      filters.push(["artistId = ?", options.artistId]);
    if (options.genre !== undefined) filters.push(["genre = ?", options.genre]);
    if (options.favoritesOnly || sort === "starred")
      filters.push(["starredAt IS NOT NULL"]);
    if (options.playedOnly || sort === "recentlyPlayed")
      filters.push(["played IS NOT NULL AND played != ''"]);
    if (sort === "mostPlayed") filters.push(["COALESCE(playCount, 0) > 0"]);

    return [...filters, ...idFilter(options)];
  }

  function queryAlbums(
    options: typeof AlbumQuery.Type = {},
    ranked = false,
  ) {
    const sort = options.sort ?? "name";
    const [column, defaultAscending] = albumOrders[sort];
    const ascending = options.ascending ?? defaultAscending;
    const filters = albumFilters(options);
    return sqlError(
      sql.query(
        select(
          "SELECT * FROM albums",
          filters,
          orderBy(column, ascending, "name COLLATE NOCASE ASC, id ASC"),
          options,
          ranked ? typedFirst(options.search, albumColumns) : undefined,
        ),
        AlbumRow,
      ),
    ).pipe(
      Effect.map((rows) =>
        grouped(
          rows.map((album) =>
            withLetter(album, sort === "artist" ? album.artist : album.name),
          ),
          options,
          sort === "name" || sort === "artist",
          ascending,
        ),
      ),
    );
  }

  function queryArtists(
    options: typeof ArtistQuery.Type = {},
    ranked = false,
  ) {
    const ascending = options.ascending ?? true;
    const filters = [
      ...searchFilters(options.search, artistColumns),
      ...idFilter(options),
    ];
    if (options.favoritesOnly) filters.push(["starredAt IS NOT NULL"]);
    return sqlError(
      sql.query(
        select(
          "SELECT * FROM artists",
          filters,
          orderBy("name COLLATE NOCASE", ascending, "id ASC"),
          options,
          ranked ? typedFirst(options.search, artistColumns) : undefined,
        ),
        ArtistRow,
      ),
    ).pipe(
      Effect.map((rows) =>
        grouped(
          rows.map((artist) => withLetter(artist, artist.name)),
          options,
          true,
          ascending,
        ),
      ),
    );
  }

  function songFilters(options: typeof SongQuery.Type) {
    const sort = options.sort;
    const filters = searchFilters(options.search, songColumns);
    if (options.artistId !== undefined)
      filters.push(["artistId = ?", options.artistId]);
    if (options.albumId !== undefined)
      filters.push(["albumId = ?", options.albumId]);
    if (options.genre !== undefined) filters.push(["genre = ?", options.genre]);
    if (options.favoritesOnly || sort === "starred")
      filters.push(["starredAt IS NOT NULL"]);
    return [...filters, ...idFilter(options)];
  }

  function querySongs(options: typeof SongQuery.Type = {}, ranked = false) {
    const sort = options.sort ?? "title";
    const [column, defaultAscending, secondary] = songOrders[sort];
    const ascending = options.ascending ?? defaultAscending;
    const filters = songFilters(options);
    return sqlError(
      sql.query(
        select(
          "SELECT * FROM songs",
          filters,
          orderBy(column, ascending, secondary),
          options,
          ranked ? typedFirst(options.search, songColumns) : undefined,
        ),
        SongRow,
      ),
    ).pipe(
      Effect.map((rows) =>
        grouped(
          rows.map((song) =>
            withLetter(
              song,
              (sort === "artist" || sort === "album" || sort === "genre"
                ? song[sort]
                : song.title) ?? "",
            ),
          ),
          options,
          sort === "title" ||
            sort === "artist" ||
            sort === "album" ||
            sort === "genre",
          ascending,
        ),
      ),
    );
  }

  function queryPlaylists(options: typeof PlaylistQuery.Type = {}) {
    const sort = options.sort ?? "name";
    const [column, defaultAscending] = playlistOrders[sort];
    const filters = [
      ...searchFilters(options.search, ["name"]),
      ...idFilter(options),
    ];
    if (options.favoritesOnly || sort === "starred")
      filters.push(["(pinned = 1 OR starredAt IS NOT NULL)"]);
    const list = select(
      "SELECT * FROM available",
      filters,
      "pinned DESC, " +
        orderBy(
          column,
          options.ascending ?? defaultAscending,
          "name COLLATE NOCASE ASC, id ASC",
        ),
      options,
    );
    return sqlError(
      sql.query(
        {
          sql:
            `WITH available AS (
        SELECT id, name, comment, songCount, duration, isPublic, owner, created, changed,
          coverArt, starred, starredAt, 0 AS pinned FROM playlists WHERE id != ?
        UNION ALL SELECT ?, ?, NULL, COUNT(*), COALESCE(SUM(duration), 0), 0,
          NULL, NULL, NULL, NULL, NULL, NULL, 1 FROM songs WHERE starredAt IS NOT NULL
       ) ` + list.sql,
          params: [
            ...statement(
              "",
              FAVORITE_SONGS_ID,
              FAVORITE_SONGS_ID,
              FAVORITE_SONGS_NAME,
            ).params,
            ...list.params,
          ],
        },
        PlaylistRow,
      ),
    ).pipe(
      Effect.map((rows) =>
        rows.map((playlist) =>
          withLetter(
            { ...playlist, isPublic: playlist.isPublic !== 0 },
            playlist.name,
          ),
        ),
      ),
    );
  }

  function queryPlaylistSongs(options: typeof PlaylistSongsQuery.Type) {
    if (options.id === FAVORITE_SONGS_ID) {
      return querySongs({ ...options, sort: "starred", ascending: false });
    }
    return sqlError(
      sql
        .query(
          statement(
            "SELECT songJson FROM playlist_songs WHERE playlistId = ? ORDER BY position LIMIT ? OFFSET ?",
            options.id,
            ...page(options),
          ),
          Schema.Struct({ songJson: Schema.String }),
        )
        .pipe(
          Effect.flatMap((rows) =>
            Effect.try(() =>
              rows.flatMap(({ songJson }) => {
                const parsed = song(object(JSON.parse(songJson)));
                return parsed
                  ? [
                      withLetter(
                        { ...parsed, starredAt: timestamp(parsed.starred) },
                        parsed.title,
                      ),
                    ]
                  : [];
              }),
            ),
          ),
        ),
    );
  }

  function queryGenres(options: typeof GenreQuery.Type = {}) {
    const [column, defaultAscending] = genreOrders[options.sort ?? "name"];
    const filters = searchFilters(options.search, ["value"]);
    if (options.favoritesOnly)
      filters.push([
        `(
      EXISTS (SELECT 1 FROM songs WHERE songs.genre = genres.value AND songs.starredAt IS NOT NULL)
      OR EXISTS (SELECT 1 FROM albums WHERE albums.genre = genres.value AND albums.starredAt IS NOT NULL)
    )`,
      ]);
    return sqlError(
      sql.query(
        select(
          "SELECT * FROM genres",
          filters,
          orderBy(
            column,
            options.ascending ?? defaultAscending,
            "value COLLATE NOCASE ASC",
          ),
          options,
        ),
        GenreRow,
      ),
    ).pipe(
      Effect.map((rows) => rows.map((genre) => withLetter(genre, genre.value))),
    );
  }

  function search({ query, ...options }: typeof LibrarySearch.Type) {
    const filters = { ...options, search: query };
    return Effect.all({
      albums: queryAlbums(filters, true),
      artists: queryArtists(filters, true),
      songs: querySongs(filters, true),
    });
  }

  function indexed<A, E, R>(
    query: string | undefined,
    effect: Effect.Effect<A, E, R>,
  ) {
    return Effect.andThen(searchIndex.prepare(query), effect);
  }

  function count(table: "songs" | "albums", filters: Filter[]) {
    const where = filters.length
      ? " WHERE " + filters.map(([clause]) => clause).join(" AND ")
      : "";
    return sqlError(
      sql.query(
        statement(
          "SELECT COUNT(*) AS total FROM " + table + where,
          ...filters.flatMap(([, ...params]) => params),
        ),
        Schema.Struct({ total: Schema.Int }),
      ),
    ).pipe(Effect.map(([row]) => row.total));
  }

  function rememberSongs(songs: readonly SubsonicSong[]) {
    return write(songs.map(insertSongIfAbsent));
  }

  function write(statements: Parameters<typeof sql.transaction>[0]) {
    return sqlError(Effect.asVoid(sql.transaction(statements))).pipe(
      Effect.tap(() => Effect.sync(searchIndex.changed)),
    );
  }

  function refreshFavorites(client: SubsonicService["Service"]) {
    return writeLock.withPermit(
      Effect.flatMap(client.getStarred2(), (favorites) =>
        write(replaceFavorites(favorites)),
      ),
    );
  }

  function refreshPlaylists(client: SubsonicService["Service"]) {
    return writeLock.withPermit(
      Effect.gen(function* () {
        const playlists = (yield* client.getPlaylists()).filter(
          ({ id }) => id !== FAVORITE_SONGS_ID,
        );
        const ids = new Set(playlists.map(({ id }) => id));
        const local = yield* sqlError(
          sql.query(
            statement("SELECT id FROM playlists"),
            Schema.Struct({ id: Schema.String }),
          ),
        );
        yield* write([
          ...playlists.flatMap(savePlaylist),
          ...local
            .filter(({ id }) => !ids.has(id))
            .flatMap(({ id }) => removePlaylist(id)),
        ]);
        return playlists;
      }),
    );
  }

  function refreshAlbum(client: SubsonicService["Service"], id: string) {
    return Effect.gen(function* () {
      const result = yield* client.getAlbum(id);
      yield* write([
        ...saveAlbum(result.album),
        ...result.songs.flatMap((song) => saveSong(song)),
      ]);
      return result;
    });
  }

  function refreshArtist(client: SubsonicService["Service"], id: string) {
    return Effect.gen(function* () {
      const result = yield* client.getArtist(id);
      yield* write([
        ...saveArtist(result.artist),
        ...result.albums.flatMap((album) => saveAlbum(album)),
      ]);
      return result;
    });
  }

  function refreshPlaylist(client: SubsonicService["Service"], id: string) {
    return writeLock.withPermit(
      Effect.gen(function* () {
        yield* writable(id);
        const result = yield* client.getPlaylist(id);
        yield* putPlaylist(result);
        return result;
      }),
    );
  }

  function writable(id: string) {
    return id === FAVORITE_SONGS_ID
      ? Effect.fail(new LibraryError({ kind: "readOnlyPlaylist" }))
      : Effect.void;
  }

  function putPlaylist(detail: SubsonicPlaylistDetail) {
    return write(savePlaylistDetail(detail));
  }

  function createPlaylist(
    client: SubsonicService["Service"],
    options: typeof PlaylistCreate.Type,
  ) {
    return writeLock.withPermit(
      Effect.gen(function* () {
        const detail = yield* client.createPlaylist(
          options.name,
          options.songIds ?? [],
        );
        if (!detail) return null;
        yield* writable(detail.playlist.id);
        yield* putPlaylist(detail);
        return detail.playlist.id;
      }),
    );
  }

  function updatePlaylist(
    client: SubsonicService["Service"],
    options: typeof PlaylistUpdate.Type,
  ) {
    return writeLock.withPermit(
      Effect.gen(function* () {
        yield* writable(options.id);
        yield* client.updatePlaylist(options.id, options);
        yield* putPlaylist(yield* client.getPlaylist(options.id));
      }),
    );
  }

  function reorderPlaylist(
    client: SubsonicService["Service"],
    options: typeof PlaylistReorder.Type,
  ) {
    return writeLock.withPermit(
      Effect.andThen(
        writable(options.id),
        writePlaylistOrder(client, options, putPlaylist),
      ),
    );
  }

  function deletePlaylist(client: SubsonicService["Service"], id: string) {
    return writeLock.withPermit(
      Effect.gen(function* () {
        yield* writable(id);
        yield* client.deletePlaylist(id);
        yield* sqlError(sql.transaction(removePlaylist(id)));
      }),
    );
  }

  function annotateFavorites(
    client: SubsonicService["Service"],
    target: StarTarget,
    starred: boolean,
  ) {
    return writeLock.withPermit(
      Effect.gen(function* () {
        yield* starred ? client.star(target) : client.unstar(target);
        const now = starred ? yield* Clock.currentTimeMillis : null;
        const date = now === null ? null : new Date(now).toISOString();
        const changes = [
          ["songs", target.songIds],
          ["albums", target.albumIds],
          ["artists", target.artistIds],
        ] as const;
        const updates = changes.flatMap(([table, ids]) =>
          (ids ?? []).map((id) =>
            statement(
              `UPDATE ${table} SET starred = ?, starredAt = ? WHERE id = ?`,
              date,
              now,
              id,
            ),
          ),
        );
        if (!updates.length) return;
        const invalidate = Effect.asVoid(
          sql.execute(
            statement(
              "DELETE FROM sync_state WHERE key = ?",
              FAVORITES_CHECKPOINT,
            ),
          ),
        );
        yield* sql.transaction(updates).pipe(
          Effect.tap((results) =>
            starred && results.some(({ rowsAffected }) => rowsAffected === 0)
              ? invalidate
              : Effect.void,
          ),
          Effect.tapError(() => Effect.ignore(invalidate)),
          Effect.mapError(() => new SubsonicError({ kind: "storage" })),
        );
      }),
    );
  }

  return {
    countAlbums: (options: typeof AlbumQuery.Type) =>
      indexed(options.search, count("albums", albumFilters(options))),
    countSongs: (options: typeof SongQuery.Type) =>
      indexed(options.search, count("songs", songFilters(options))),
    rememberSongs,
    refreshFavorites,
    refreshPlaylists,
    refreshAlbum,
    refreshArtist,
    refreshPlaylist,
    annotateFavorites,
    queryAlbums: (options: typeof AlbumQuery.Type = {}) =>
      indexed(options.search, queryAlbums(options)),
    queryArtists: (options: typeof ArtistQuery.Type = {}) =>
      indexed(options.search, queryArtists(options)),
    querySongs: (options: typeof SongQuery.Type = {}) =>
      indexed(options.search, querySongs(options)),
    queryPlaylists: (options: typeof PlaylistQuery.Type = {}) =>
      indexed(options.search, queryPlaylists(options)),
    queryPlaylistSongs,
    queryGenres: (options: typeof GenreQuery.Type = {}) =>
      indexed(options.search, queryGenres(options)),
    search: (options: typeof LibrarySearch.Type) =>
      indexed(options.query, search(options)),
    searchIndex,
    createPlaylist,
    updatePlaylist,
    reorderPlaylist,
    deletePlaylist,
    withWriteLock: writeLock.withPermit,
  };
});

export class LibraryService extends Context.Service<
  LibraryService,
  Effect.Success<typeof makeLibrary>
>()("@aonsoku/core/LibraryService") {
  static readonly layer = Layer.effect(LibraryService, makeLibrary);
}

export const FAVORITES_CHECKPOINT = "tier:t1";

export const HOME_SNAPSHOT_KEY = "home.snapshot.v1";
export const LEGACY_HOME_SNAPSHOT_KEY = "home.snapshot.v1.legacy";

export function eraseLibraryAccount(account: AccountScope) {
  return Effect.gen(function* () {
    const sql = yield* CoreSqlClient;
    yield* sqlError(
      sql.transaction([
        statement("DELETE FROM playlist_songs"),
        statement("DELETE FROM playlists"),
        statement("DELETE FROM songs"),
        statement("DELETE FROM albums"),
        statement("DELETE FROM artists"),
        statement("DELETE FROM genres"),
        eraseSearchKeys,
        statement("DELETE FROM lyrics"),
        statement("DELETE FROM cache_meta"),
        statement("DELETE FROM sync_state"),
        statement(
          "DELETE FROM kv_snapshots WHERE key = ? AND primaryServerUrl = ? AND username = ?",
          HOME_SNAPSHOT_KEY,
          account.primaryServerUrl,
          account.username,
        ),
        statement(
          "DELETE FROM kv_snapshots WHERE key = ? AND primaryServerUrl = '' AND username = ''",
          LEGACY_HOME_SNAPSHOT_KEY,
        ),
        erasePreferenceDocuments(account),
      ]),
    );
  });
}
