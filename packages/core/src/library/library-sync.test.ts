import {
  DatabaseSync,
  type SQLInputValue,
  type SQLOutputValue,
} from "node:sqlite";
import {
  jsonFrameSerialization,
  layerDuplexProtocol,
  type RpcFrame,
  type RpcFrameTransport,
} from "@aonsoku/core-protocol";
import { Context, Deferred, Effect, Fiber, Layer, Stream } from "effect";
import { RpcClient, RpcServer } from "effect/rpc";
import { TestClock } from "effect/testing";
import { describe, expect, it } from "vitest";
import { validateContract } from "../../../rpc-codegen/src/index.ts";
import {
  HostCoreRpcs,
  HostError,
  HostHttp,
  type HostHttpResponse,
  HostPhase2Rpcs,
  HostSecureStorage,
  HostSql,
  type SqlStatement,
  type SqlValue,
} from "../host/index.ts";
import type { QueueSong } from "../queue/models.ts";
import { SessionScope } from "../session/session-scope.ts";
import { SubsonicService } from "../subsonic/subsonic-service.ts";
import contract, { layerLibrary, layerPhase2Core } from "./contract.ts";
import { HomeCarousel } from "./home-carousel.ts";
import { HOME_SNAPSHOT_KEY, LibraryService } from "./library-service.ts";
import { FAVORITE_SONGS_ID } from "./models.ts";
import { LibraryRpcs, SyncRpcs } from "./rpcs.ts";
import { migrateLibrarySchema } from "./schema.ts";
import { CoreSqlClient, statement } from "./sql-client.ts";
import { SyncService, syncProgressStream } from "./sync-service.ts";

const account = {
  primaryServerUrl: "https://music.test/library",
  username: "listener",
};
const login = { ...account, password: "test password" };

function binding(value: SqlValue): SQLInputValue {
  if (value._tag === "null") return null;
  if (value._tag === "int") return BigInt(value.value);
  return value._tag === "blobBase64"
    ? Buffer.from(value.value, "base64")
    : value.value;
}

function cell(value: SQLOutputValue): SqlValue {
  if (value === null) return { _tag: "null" };
  if (typeof value === "string") return { _tag: "text", value };
  if (typeof value === "bigint") return { _tag: "int", value: String(value) };
  if (typeof value !== "number")
    return { _tag: "blobBase64", value: Buffer.from(value).toString("base64") };
  return Number.isSafeInteger(value)
    ? { _tag: "int", value: String(value) }
    : { _tag: "real", value };
}

function sqliteHost(db: DatabaseSync): HostSql["Service"] {
  function run({ sql, params }: SqlStatement) {
    const result = db.prepare(sql).run(...params.map(binding));
    return {
      rowsAffected: Number(result.changes),
      lastInsertRowId: result.lastInsertRowid
        ? String(result.lastInsertRowid)
        : null,
    };
  }
  function safely<A>(action: () => A) {
    return Effect.try({
      try: action,
      catch: (cause) => {
        // Keep an actionable SQLite error if a statement in the test is invalid.
        console.error(cause);
        return new HostError({ kind: "other" });
      },
    });
  }
  return {
    execute: (request) => safely(() => run(request)),
    query: ({ sql, params }) =>
      safely(() => {
        const query = db.prepare(sql);
        const columns = query.columns().map(({ name }) => name);
        return {
          columns,
          rows: query
            .all(...params.map(binding))
            .map((row) => columns.map((name) => cell(row[name]))),
        };
      }),
    withTransaction: (requests) =>
      safely(() => {
        db.exec("BEGIN");
        try {
          const results = requests.map(run);
          db.exec("COMMIT");
          return results;
        } catch (error) {
          db.exec("ROLLBACK");
          throw error;
        }
      }),
  };
}

function ok(payload: Readonly<Record<string, unknown>> = {}) {
  return Effect.succeed({
    status: 200,
    headers: {},
    body: JSON.stringify({
      "subsonic-response": {
        status: "ok",
        version: "1.16.1",
        type: "navidrome",
        ...payload,
      },
    }),
  });
}

const sampleAlbums = [
  {
    id: "a1",
    name: "Élan",
    artist: "Björk",
    artistId: "ar1",
    genre: "Rock",
    songCount: 2,
  },
  {
    id: "a2",
    name: "北京",
    artist: "王菲",
    artistId: "ar2",
    genre: "Pop",
    playCount: 3,
  },
];
const sampleArtists = [
  { id: "ar1", name: "Björk", sortName: "Bjork" },
  { id: "ar2", name: "王菲" },
];
const sampleSongs = [
  {
    id: "s1",
    title: "Élan %_ live",
    artist: "Björk",
    artistId: "ar1",
    album: "Élan",
    albumId: "a1",
    duration: 3,
  },
  {
    id: "s2",
    title: "北京",
    artist: "王菲",
    artistId: "ar2",
    album: "北京",
    albumId: "a2",
    duration: 4,
  },
  {
    id: "s3",
    title: "7 days",
    artist: "Björk",
    artistId: "ar1",
    album: "Élan",
    albumId: "a1",
  },
];
const stars = ["2025-04-01T00:00:00Z", "2025-05-01T00:00:00Z"];
const playlists = [
  { id: "p1", name: "A mix", songCount: 3 },
  { id: "p2", name: "B mix" },
];

type MockResponse = Effect.Effect<HostHttpResponse, HostError>;
type Override = (endpoint: string, url: URL) => MockResponse | undefined;

function server(override?: Override, paged = false) {
  const requests: Array<{ endpoint: string; url: URL }> = [];
  const values = new Map<string, string>();
  const http: HostHttp["Service"] = {
    downloadToFile: () => Stream.empty,
    httpRequest: (request) =>
      Effect.suspend(() => {
        const url = new URL(request.url);
        const endpoint = url.pathname.split("/").at(-1) ?? "";
        requests.push({ endpoint, url });
        const overridden = override?.(endpoint, url);
        if (overridden) return overridden;
        switch (endpoint) {
          case "getGenres.view":
            return ok({
              genres: {
                genre: [{ value: "Rock", songCount: 2 }, { value: "Pop" }],
              },
            });
          case "getPlaylists.view":
            return ok({ playlists: { playlist: playlists } });
          case "getPlaylist.view": {
            const playlist = playlists.find(
              ({ id }) => id === url.searchParams.get("id"),
            );
            return ok({
              playlist: {
                ...playlist,
                entry:
                  playlist?.id === "p1"
                    ? [sampleSongs[1], sampleSongs[0], sampleSongs[1]]
                    : [],
              },
            });
          }
          case "getStarred2.view":
            return ok({
              starred2: {
                song: sampleSongs
                  .slice(0, 2)
                  .map((song, i) => ({ ...song, starred: stars[i] })),
                album: [{ ...sampleAlbums[1], starred: stars[1] }],
                artist: [{ ...sampleArtists[0], starred: stars[0] }],
              },
            });
          case "getArtists.view":
            return ok({
              artists: { index: [{ name: "B", artist: sampleArtists }] },
            });
          case "getAlbumList2.view":
            if (paged && url.searchParams.get("offset") === "0")
              return ok({
                albumList2: {
                  album: Array.from({ length: 500 }, (_, i) => ({
                    id: "extra-album-" + i,
                    name: "Extra " + i,
                  })),
                },
              });
            return ok({ albumList2: { album: sampleAlbums } });
          case "search3.view":
            if (paged && url.searchParams.get("songOffset") === "0")
              return ok({
                searchResult3: {
                  song: Array.from({ length: 500 }, (_, i) => ({
                    id: "extra-song-" + i,
                    title: "Extra " + i,
                  })),
                },
              });
            return ok({ searchResult3: { song: sampleSongs } });
          default:
            return ok();
        }
      }),
  };
  const storage: HostSecureStorage["Service"] = {
    get: (key) => Effect.sync(() => values.get(key) ?? null),
    set: (key, value) =>
      Effect.sync(() => {
        values.set(key, value);
      }),
    delete: (key) =>
      Effect.sync(() => {
        values.delete(key);
      }),
  };
  const ports = Layer.merge(
    Layer.succeed(HostHttp, http),
    Layer.succeed(HostSecureStorage, storage),
  );
  return { http, storage, ports, requests };
}

const sessionOptions = { eraseAccountData: () => Effect.void };
type Domain =
  | LibraryService
  | HomeCarousel
  | SyncService
  | CoreSqlClient
  | SessionScope;

function runDomain<A, E>(
  db: DatabaseSync,
  mock: ReturnType<typeof server>,
  effect: Effect.Effect<A, E, Domain>,
) {
  return Effect.runPromise(
    effect.pipe(
      Effect.provide(
        Layer.merge(
          layerLibrary.pipe(
            Layer.provide(Layer.succeed(HostSql, sqliteHost(db))),
          ),
          SessionScope.layer(sessionOptions).pipe(Layer.provide(mock.ports)),
        ),
      ),
      Effect.provide(TestClock.layer()),
    ),
  );
}

it("clears authenticated queues and updates existing watchers without initializing Playback", async () => {
  const db = new DatabaseSync(":memory:");
  const mock = server();
  const track = (id: string): QueueSong => ({
    id, title: id, artist: "Artist", album: "Album", duration: 60,
    streamUrl: `https://music.test/rest/stream?token=${id}`,
  });
  try {
    await runDomain(db, mock, Effect.gen(function* () {
      const session = yield* SessionScope;
      yield* session.withQueue((queue) => queue.setContextQueue({ songs: [track("guest")], currentIndex: 0 }));
      yield* session.signIn(login);
      expect(yield* session.withQueue((queue) => queue.getState)).toMatchObject({ currentSongId: null });

      const observedAccountA = yield* Deferred.make<void>();
      const observedClear = yield* Deferred.make<void>();
      const observedAccountB = yield* Deferred.make<void>();
      let sawAccountA = false;
      const watcher = yield* Effect.forkChild(Stream.runForEach(session.watchQueue, (state) => {
        if (state.currentSongId === "account-a") {
          sawAccountA = true;
          return Deferred.succeed(observedAccountA, undefined);
        }
        if (sawAccountA && state.currentSongId === null) return Deferred.succeed(observedClear, undefined);
        if (state.currentSongId === "account-b") return Deferred.succeed(observedAccountB, undefined);
        return Effect.void;
      }));
      yield* session.withQueue((queue) => queue.setContextQueue({ songs: [track("account-a")], currentIndex: 0 }));
      yield* Deferred.await(observedAccountA);
      yield* session.signOut();
      yield* Deferred.await(observedClear);
      expect(yield* session.withQueue((queue) => queue.getState)).toMatchObject({
        currentSongId: null, contextQueue: { songs: [] }, userQueue: [],
      });
      yield* session.signIn(login);
      yield* session.withQueue((queue) => queue.addToUserQueue([track("will-erase")], "last"));
      expect(yield* session.signIn({ ...login, username: "second" })).toMatchObject({ _tag: "pendingSwitch" });
      yield* session.resolveAccountSwitch("erase");
      expect(yield* session.withQueue((queue) => queue.getState)).toMatchObject({
        currentSongId: null, contextQueue: { songs: [] }, userQueue: [],
      });
      yield* session.withQueue((queue) => queue.setContextQueue({ songs: [track("account-b")], currentIndex: 0 }));
      yield* Deferred.await(observedAccountB);
      yield* Fiber.interrupt(watcher);
    }));
  } finally {
    db.close();
  }
});

const sync = (mode: "full" | "incremental") =>
  Stream.unwrap(
    Effect.gen(function* () {
      const service = yield* SyncService;
      const session = yield* SessionScope;
      return syncProgressStream((emit) => session.run(service.run(mode, emit)));
    }),
  );

function installNativeTables(db: DatabaseSync) {
  const album = `(
    id TEXT PRIMARY KEY, name TEXT NOT NULL, artist TEXT NOT NULL,
    artistId TEXT, coverArt TEXT, songCount INTEGER NOT NULL DEFAULT 0,
    duration INTEGER NOT NULL DEFAULT 0, year INTEGER, genre TEXT, created TEXT,
    played TEXT, playCount INTEGER, starred TEXT, starredAt INTEGER
  )`;
  db.exec("CREATE TABLE album " + album + "; CREATE TABLE albums " + album);
  db.exec(`
    CREATE TABLE playlistDetail (
      id TEXT PRIMARY KEY, name TEXT NOT NULL, comment TEXT, songCount INTEGER NOT NULL,
      duration INTEGER NOT NULL, isPublic INTEGER NOT NULL, owner TEXT, created TEXT,
      changed TEXT, coverArt TEXT, starred TEXT, starredAt INTEGER, entriesJson TEXT NOT NULL
    );
    CREATE TABLE lyrics (
      songId TEXT PRIMARY KEY, content TEXT NOT NULL, synced INTEGER,
      cachedAt INTEGER NOT NULL, lastAccessedAt INTEGER NOT NULL
    );
    CREATE TABLE preferences (key TEXT PRIMARY KEY, value TEXT NOT NULL, updatedAt INTEGER NOT NULL);
  `);
  const insert = db.prepare(
    "INSERT INTO album (id, name, artist) VALUES (?, ?, ?)",
  );
  insert.run("legacy", "Native album", "");
  insert.run("retained", "Native duplicate", "");
  db.prepare("INSERT INTO albums (id, name, artist) VALUES (?, ?, ?)").run(
    "retained",
    "Unified album",
    "",
  );
  db.prepare(`INSERT INTO playlistDetail (id, name, songCount, duration, isPublic, entriesJson)
    VALUES (?, ?, ?, ?, ?, ?)`).run(
    "native-playlist",
    "Native playlist",
    3,
    9,
    0,
    JSON.stringify([sampleSongs[0], sampleSongs[1], sampleSongs[0]]),
  );
  db.prepare(
    "INSERT INTO lyrics (songId, content, cachedAt, lastAccessedAt) VALUES (?, ?, ?, ?)",
  ).run("s1", "Existing lyrics", 1, 2);
  const accountKey = `${Buffer.byteLength(account.primaryServerUrl)}:${account.primaryServerUrl}${account.username}`;
  db.prepare(
    "INSERT INTO preferences (key, value, updatedAt) VALUES (?, ?, ?)",
  ).run(
    HOME_SNAPSHOT_KEY,
    JSON.stringify({
      accountKey,
      carousel: [{ id: "legacy-home", name: "Cached selection" }],
      sections: {},
    }),
    1,
  );
}

describe("Library schema and queries", () => {
  it("imports large legacy playlists in bounded replies and resumes before marking completion", async () => {
    using db = new DatabaseSync(":memory:");
    installNativeTables(db);
    const insert =
      db.prepare(`INSERT INTO playlistDetail (id, name, songCount, duration, isPublic, entriesJson)
      VALUES (?, ?, ?, 0, 0, ?)`);
    const songs = Array.from({ length: 270 }, (_, index) => ({
      id: String(index),
      title: '🎵[,] "quote" \\'.repeat(450),
      extra: { array: [index, null, { text: "]" }] },
    }));
    const entries = [songs[0], null, ...songs.slice(1), songs[0]];
    const json = JSON.stringify(entries);
    expect(Buffer.byteLength(json) * 6).toBeGreaterThan(8 * 1024 * 1024);
    for (const id of ["large-one", "large-two"])
      insert.run(id, id, entries.length, json);
    insert.run("broken", "broken", entries.length, json.slice(0, -1));

    const host = sqliteHost(db);
    const count = (id: string) =>
      db
        .prepare(
          "SELECT COUNT(*) AS count FROM playlist_songs WHERE playlistId = ?",
        )
        .get(id)?.count;
    let replies = 0;
    let failOnce = true;
    let sawStreamingWrite = false;
    const migrate = migrateLibrarySchema.pipe(
      Effect.provide(CoreSqlClient.layer),
      Effect.provideService(HostSql, {
        ...host,
        query: (request) =>
          host.query(request).pipe(
            Effect.flatMap((reply) => {
              const bytes = reply.rows
                .flat()
                .reduce(
                  (sum, cell) =>
                    sum +
                    66 +
                    (cell._tag === "text"
                      ? 6 * Buffer.byteLength(cell.value)
                      : 0),
                  0,
                );
              expect(bytes).toBeLessThan(1_024 * 1_024);
              if (request.sql.startsWith("SELECT substr(entriesJson")) {
                replies++;
                if (failOnce && replies === 10) {
                  failOnce = false;
                  expect(count("large-one")).toBe(0);
                  return Effect.fail(new HostError({ kind: "other" }));
                }
              }
              return Effect.succeed(reply);
            }),
          ),
        withTransaction: (requests) => {
          const entries = requests.filter(({ sql }) =>
            sql.startsWith("INSERT INTO legacy_playlist_entries"),
          );
          if (entries.length) {
            if (replies < 10) sawStreamingWrite = true;
            expect(entries.length).toBeLessThanOrEqual(128);
            expect(Buffer.byteLength(JSON.stringify(requests))).toBeLessThan(
              1_024 * 1_024,
            );
          }
          return host.withTransaction(requests);
        },
      }),
    );
    expect((await Effect.runPromise(Effect.result(migrate)))._tag).toBe(
      "Failure",
    );
    expect(sawStreamingWrite).toBe(true);
    expect(
      db.prepare("SELECT COUNT(*) AS count FROM legacy_playlist_entries").get()
        ?.count,
    ).toBeGreaterThan(0);
    const marker = db.prepare(
      "SELECT key FROM kv_snapshots WHERE key = 'migration.native-library.v1'",
    );
    expect(marker.get()).toBeUndefined();

    await Effect.runPromise(migrate);
    expect(marker.get()?.key).toBe("migration.native-library.v1");
    expect(count("large-one")).toBe(entries.length - 1);
    expect(count("large-two")).toBe(entries.length - 1);
    expect(count("broken")).toBe(0);
    const stored = db
      .prepare(
        "SELECT position, songJson FROM playlist_songs WHERE playlistId = 'large-two' ORDER BY position",
      )
      .all();
    expect(stored).toEqual(
      entries.flatMap((song, position) =>
        song === null ? [] : [{ position, songJson: JSON.stringify(song) }],
      ),
    );
  });

  it("imports native rows once while preserving both native and unified data", async () => {
    using db = new DatabaseSync(":memory:");
    installNativeTables(db);

    await runDomain(
      db,
      server(),
      Effect.gen(function* () {
        const library = yield* LibraryService;
        const home = yield* HomeCarousel;
        const session = yield* SessionScope;
        const ids = (yield* library.queryAlbums()).map(({ id }) => id);
        expect(ids).toEqual(["legacy", "retained"]);
        expect(
          db.prepare("SELECT name FROM albums WHERE id = ?").get("retained")
            ?.name,
        ).toBe("Unified album");
        expect(
          db.prepare("SELECT name FROM album WHERE id = ?").get("retained")
            ?.name,
        ).toBe("Native duplicate");
        expect(
          db.prepare("SELECT content FROM lyrics WHERE songId = ?").get("s1")
            ?.content,
        ).toBe("Existing lyrics");
        expect(
          (yield* library.queryPlaylistSongs({ id: "native-playlist" })).map(
            ({ id }) => id,
          ),
        ).toEqual(["s1", "s2", "s1"]);

        yield* session.signIn(login);
        const snapshot = yield* session.run(
          Effect.flatMap(SubsonicService, (client) =>
            home.get(account, client, { offline: true }),
          ),
        );
        expect(snapshot.carousel.map(({ id }) => id)).toEqual(["legacy-home"]);
        expect(snapshot.carouselUpdatedAt).toBe(0);

        const sql = yield* CoreSqlClient;
        yield* sql.execute(
          statement("DELETE FROM albums WHERE id = ?", "legacy"),
        );
        yield* migrateLibrarySchema;
        expect((yield* library.queryAlbums()).map(({ id }) => id)).toEqual([
          "retained",
        ]);
        expect(
          db.prepare("SELECT count(*) AS count FROM album").get()?.count,
        ).toBe(2);
        expect(
          db.prepare("SELECT count(*) AS count FROM playlist_songs").get()
            ?.count,
        ).toBe(3);
      }),
    );
  });

  it("binds search and filters, sorts and groups records, and pages whole lists", async () => {
    using db = new DatabaseSync(":memory:");
    await runDomain(
      db,
      server(),
      Effect.gen(function* () {
        const session = yield* SessionScope;
        const library = yield* LibraryService;
        yield* session.signIn(login);
        yield* Stream.runDrain(sync("full"));
        expect(yield* library.queryAlbums({ sort: "name" })).toMatchObject([
          { id: "a2", letter: "B" },
          { id: "a1", letter: "E" },
        ]);
        expect(
          yield* library.queryAlbums({ sort: "artist", favoritesOnly: true }),
        ).toMatchObject([{ id: "a2", letter: "W" }]);
        expect(yield* library.queryAlbums({ artistId: "ar1' --" })).toEqual([]);
        expect(
          yield* library.queryAlbums({ sort: "mostPlayed" }),
        ).toMatchObject([{ id: "a2" }]);
        expect(yield* library.queryArtists({ ascending: false })).toMatchObject(
          [
            { id: "ar2", letter: "W" },
            { id: "ar1", letter: "B" },
          ],
        );
        expect(
          yield* library.queryArtists({ favoritesOnly: true }),
        ).toMatchObject([{ id: "ar1" }]);
        expect(
          yield* library.querySongs({
            sort: "title",
            wholeList: true,
            limit: 1,
          }),
        ).toMatchObject([
          { id: "s2", letter: "B" },
          { id: "s1", letter: "E" },
          { id: "s3", letter: "#" },
        ]);
        expect(
          yield* library.querySongs({
            sort: "duration",
            ascending: false,
            limit: 1,
            offset: 1,
          }),
        ).toMatchObject([{ id: "s1" }]);
        expect(
          yield* library.querySongs({ search: "%_", albumId: "a1" }),
        ).toMatchObject([{ id: "s1" }]);
        expect(
          yield* library.querySongs({
            search: "live Björk",
            favoritesOnly: true,
          }),
        ).toMatchObject([{ id: "s1" }]);
        expect(yield* library.search({ query: "Élan" })).toMatchObject({
          albums: [{ id: "a1" }],
          artists: [],
          songs: [{ id: "s3" }, { id: "s1" }],
        });
        expect(yield* library.search({ query: "Élan' --" })).toEqual({
          albums: [],
          artists: [],
          songs: [],
        });
        expect(
          yield* library.queryGenres({ favoritesOnly: true }),
        ).toMatchObject([{ value: "Pop" }]);
        expect(
          db.prepare("SELECT COUNT(*) AS count FROM songs").get()?.count,
        ).toBe(3);
      }),
    );
  });

  it("pins Favorite Songs and rejects changes before calling the server", async () => {
    using db = new DatabaseSync(":memory:");
    const mock = server();
    await runDomain(
      db,
      mock,
      Effect.gen(function* () {
        const session = yield* SessionScope;
        const library = yield* LibraryService;
        yield* session.signIn(login);
        yield* Stream.runDrain(sync("full"));

        expect(
          yield* library.queryPlaylists({ sort: "name", ascending: true }),
        ).toMatchObject([
          {
            id: FAVORITE_SONGS_ID,
            name: "Favorite Songs",
            songCount: 2,
            duration: 7,
          },
          { id: "p1" },
          { id: "p2" },
        ]);
        expect(
          yield* library.queryPlaylists({ limit: 1, offset: 1 }),
        ).toMatchObject([{ id: "p1" }]);
        expect(
          yield* library.queryPlaylistSongs({ id: FAVORITE_SONGS_ID }),
        ).toMatchObject([{ id: "s2" }, { id: "s1" }]);

        const requestCount = mock.requests.length;
        yield* session.run(
          Effect.gen(function* () {
            const client = yield* SubsonicService;
            expect(
              yield* Effect.flip(
                library.updatePlaylist(client, {
                  id: FAVORITE_SONGS_ID,
                  songIdsToAdd: ["s3"],
                }),
              ),
            ).toMatchObject({ kind: "readOnlyPlaylist" });
            expect(
              yield* Effect.flip(
                library.deletePlaylist(client, FAVORITE_SONGS_ID),
              ),
            ).toMatchObject({ kind: "readOnlyPlaylist" });
          }),
        );
        expect(mock.requests).toHaveLength(requestCount);
      }),
    );
  });
});

describe("Library sync", () => {
  it("streams full paginated sync and refreshes only stale incremental tiers", async () => {
    using db = new DatabaseSync(":memory:");
    let removeStars = false;
    const mock = server(
      (endpoint) =>
        removeStars && endpoint === "getStarred2.view"
          ? ok({ starred2: {} })
          : undefined,
      true,
    );

    await runDomain(
      db,
      mock,
      Effect.gen(function* () {
        const session = yield* SessionScope;
        const library = yield* LibraryService;
        yield* session.signIn(login);
        const events = yield* Stream.runCollect(sync("full"));
        expect([...new Set(events.map(({ phase }) => phase))]).toEqual([
          "idle",
          "genres",
          "playlists",
          "favorites",
          "artists",
          "albums",
          "songs",
          "done",
        ]);
        expect(events).toContainEqual({
          phase: "albums",
          tier: "t2",
          isSyncing: true,
          processedItems: 502,
          totalItems: 502,
          progress: 100,
        });
        expect(events).toContainEqual({
          phase: "songs",
          tier: "t3",
          isSyncing: true,
          processedItems: 503,
          totalItems: 503,
          progress: 100,
        });
        expect(
          mock.requests
            .filter(({ endpoint }) => endpoint === "getAlbumList2.view")
            .map(({ url }) => url.searchParams.get("offset")),
        ).toEqual(["0", "500"]);
        expect(
          mock.requests
            .filter(({ endpoint }) => endpoint === "search3.view")
            .map(({ url }) => [
              url.searchParams.get("songOffset"),
              url.searchParams.get("query"),
            ]),
        ).toEqual([
          ["0", '""'],
          ["500", '""'],
        ]);
        expect(
          db
            .prepare("SELECT lastSyncedAt FROM sync_state WHERE key = ?")
            .get("full-sync")?.lastSyncedAt,
        ).toBe(0);
        expect(
          (yield* library.queryPlaylistSongs({ id: "p1" })).map(({ id }) => id),
        ).toEqual(["s2", "s1", "s2"]);
        expect(
          (yield* library.querySongs({ favoritesOnly: true })).map(
            ({ id }) => id,
          ),
        ).toEqual(["s2", "s1"]);

        const previous = mock.requests.length;
        expect(
          (yield* Stream.runCollect(sync("incremental"))).map(
            ({ phase }) => phase,
          ),
        ).toEqual(["idle", "done"]);
        expect(mock.requests).toHaveLength(previous);
        removeStars = true;
        yield* TestClock.adjust(300_000);
        const incremental = yield* Stream.runCollect(sync("incremental"));
        expect([...new Set(incremental.map(({ phase }) => phase))]).toEqual([
          "idle",
          "genres",
          "playlists",
          "favorites",
          "done",
        ]);
        expect(yield* library.querySongs({ favoritesOnly: true })).toEqual([]);
        expect(yield* library.queryAlbums({ favoritesOnly: true })).toEqual([]);
        expect(yield* library.queryArtists({ favoritesOnly: true })).toEqual(
          [],
        );
        expect(
          db
            .prepare("SELECT lastSyncedAt FROM sync_state WHERE key = ?")
            .get("tier:t1")?.lastSyncedAt,
        ).toBe(300_000);
        expect(
          db
            .prepare("SELECT lastSyncedAt FROM sync_state WHERE key = ?")
            .get("tier:t2")?.lastSyncedAt,
        ).toBe(0);
      }),
    );
  });

  it.each(["network", "authentication"] as const)(
    "aborts the playlist stage immediately on %s failure",
    async (kind) => {
      using db = new DatabaseSync(":memory:");
      const mock = server((endpoint) =>
        endpoint !== "getPlaylist.view"
          ? undefined
          : kind === "network"
            ? Effect.fail(new HostError({ kind }))
            : Effect.succeed({ status: 401, headers: {}, body: "" }),
      );

      await runDomain(
        db,
        mock,
        Effect.gen(function* () {
          const session = yield* SessionScope;
          yield* session.signIn(login);
          expect(
            yield* Effect.flip(Stream.runDrain(sync("full"))),
          ).toMatchObject({ kind });
          expect(mock.requests.map(({ endpoint }) => endpoint)).toEqual([
            "ping.view",
            "getGenres.view",
            "getPlaylists.view",
            "getPlaylist.view",
          ]);
          expect(
            db
              .prepare("SELECT key FROM sync_state WHERE key = ?")
              .get("tier:t1"),
          ).toBeUndefined();
          expect(
            db
              .prepare("SELECT key FROM sync_state WHERE key = ?")
              .get("full-sync"),
          ).toBeUndefined();
        }),
      );
    },
  );

  it("keeps cached albums and the prior checkpoint after a malformed page", async () => {
    using db = new DatabaseSync(":memory:");
    let malformed = false;
    const mock = server((endpoint) =>
      malformed && endpoint === "getAlbumList2.view"
        ? ok({
            albumList2: { album: [sampleAlbums[0], { name: "missing ID" }] },
          })
        : undefined,
    );
    await runDomain(
      db,
      mock,
      Effect.gen(function* () {
        const session = yield* SessionScope;
        const library = yield* LibraryService;
        yield* session.signIn(login);
        yield* Stream.runDrain(sync("full"));
        malformed = true;
        yield* TestClock.adjust(1_800_000);
        expect(
          yield* Effect.flip(Stream.runDrain(sync("incremental"))),
        ).toMatchObject({
          kind: "invalidResponse",
        });
        expect((yield* library.queryAlbums({})).map(({ id }) => id)).toEqual(
          expect.arrayContaining(["a1", "a2"]),
        );
        expect(
          db
            .prepare(
              "SELECT lastSyncedAt FROM sync_state WHERE key = 'tier:t2'",
            )
            .get(),
        ).toEqual({ lastSyncedAt: 0 });
      }),
    );
  });

  it("emits cancellation behind a full progress buffer after sign-out", async () => {
    using db = new DatabaseSync(":memory:");
    await runDomain(
      db,
      server(),
      Effect.scoped(
        Effect.gen(function* () {
          const session = yield* SessionScope;
          const consumed = yield* Deferred.make<void>();
          const resume = yield* Deferred.make<void>();
          const full = yield* Deferred.make<void>();
          const progress = {
            phase: "albums",
            tier: "t2",
            processedItems: 0,
            totalItems: 0,
            isSyncing: true,
            progress: 0,
          } as const;
          yield* session.signIn(login);
          const events = syncProgressStream((emit) =>
            session.run(
              Effect.gen(function* () {
                yield* emit(progress);
                yield* Deferred.await(consumed);
                for (let i = 0; i < 16; ++i) yield* emit(progress);
                yield* Deferred.succeed(full, undefined);
                yield* emit(progress);
              }),
            ),
          );
          const consumer = yield* Effect.forkChild(
            Stream.runCollect(
              events.pipe(
                Stream.tap(() =>
                  Effect.andThen(
                    Deferred.succeed(consumed, undefined),
                    Deferred.await(resume),
                  ),
                ),
              ),
            ),
          );
          yield* Deferred.await(full);
          yield* session.signOut();
          yield* Deferred.succeed(resume, undefined);
          expect((yield* Fiber.join(consumer)).at(-1)).toMatchObject({
            phase: "cancelled",
            isSyncing: false,
          });
        }),
      ),
    );
  });

  it("interrupts in-flight sync on sign-out before another request can start", async () => {
    using db = new DatabaseSync(":memory:");
    await Effect.runPromise(
      Effect.gen(function* () {
        const started = yield* Deferred.make<void>();
        const stopped = yield* Deferred.make<void>();
        const mock = server((endpoint) =>
          endpoint === "getPlaylist.view"
            ? Deferred.succeed(started, undefined).pipe(
                Effect.andThen(Effect.never),
                Effect.onInterrupt(() => Deferred.succeed(stopped, undefined)),
              )
            : undefined,
        );

        yield* Effect.promise(() =>
          runDomain(
            db,
            mock,
            Effect.gen(function* () {
              const session = yield* SessionScope;
              yield* session.signIn(login);
              const fiber = yield* Effect.forkChild(
                Stream.runCollect(sync("full")),
              );
              yield* Deferred.await(started);
              yield* session.signOut();
              yield* Deferred.await(stopped);
              const events = yield* Fiber.join(fiber);
              expect(events.at(-1)).toMatchObject({
                phase: "cancelled",
                isSyncing: false,
              });
              expect(mock.requests.map(({ endpoint }) => endpoint)).toEqual([
                "ping.view",
                "getGenres.view",
                "getPlaylists.view",
                "getPlaylist.view",
              ]);
              expect(
                db
                  .prepare("SELECT key FROM sync_state WHERE key = ?")
                  .get("full-sync"),
              ).toBeUndefined();
            }),
          ),
        );
      }),
    );
  });
});

describe("Home carousel", () => {
  it("adopts untimed seeds, rerolls locally, and scopes snapshots without extending the TTL on section refresh", async () => {
    using db = new DatabaseSync(":memory:");
    const mock = server();
    await runDomain(
      db,
      mock,
      Effect.gen(function* () {
        const sql = yield* CoreSqlClient;
        const session = yield* SessionScope;
        const library = yield* LibraryService;
        const home = yield* HomeCarousel;
        yield* session.signIn(login);

        function replaceLocal(ids: readonly string[]) {
          return sql.transaction([
            statement("DELETE FROM albums"),
            ...ids.map((id) =>
              statement(
                "INSERT INTO albums (id, name, artist) VALUES (?, ?, ?)",
                id,
                id,
                "",
              ),
            ),
          ]);
        }

        yield* replaceLocal(["seed"]);
        const seed = yield* library.queryAlbums();
        const seedAccount = (username: string) =>
          statement(
            "INSERT INTO kv_snapshots (key, primaryServerUrl, username, value, updatedAt) VALUES (?, ?, ?, ?, ?)",
            HOME_SNAPSHOT_KEY,
            account.primaryServerUrl,
            username,
            JSON.stringify({ carousel: seed, sections: {} }),
            0,
          );
        yield* sql.execute(seedAccount(account.username));
        yield* replaceLocal(["next"]);

        const get = (owner = account, manual = false) =>
          session.run(
            Effect.flatMap(SubsonicService, (client) =>
              home.get(owner, client, { offline: true, manual }),
            ),
          );
        const initial = yield* get();
        expect(initial.carousel.map(({ id }) => id)).toEqual(["seed"]);
        expect(initial.carouselUpdatedAt).toBe(0);

        const oneHour = 3_600_000;
        yield* TestClock.adjust(oneHour);
        const section = yield* session.run(
          Effect.flatMap(SubsonicService, (client) =>
            home.refreshSection(account, client, "recentlyAdded"),
          ),
        );
        expect(section.map(({ id }) => id)).toEqual(["a1", "a2"]);

        yield* TestClock.adjust(23 * oneHour - 1);
        const fresh = yield* get();
        expect(fresh.carousel).toEqual(initial.carousel);
        expect(fresh.sections.recentlyAdded).toEqual(section);
        expect(fresh.carouselUpdatedAt).toBe(0);

        yield* TestClock.adjust(1);
        const expired = yield* get();
        expect(expired.carousel.map(({ id }) => id)).toEqual(["next"]);
        expect(expired.carouselUpdatedAt).toBe(86_400_000);

        yield* replaceLocal(Array.from({ length: 12 }, (_, i) => "local-" + i));
        yield* TestClock.adjust(1);
        const manual = yield* get(account, true);
        expect(manual.carousel).toHaveLength(10);
        expect(new Set(manual.carousel.map(({ id }) => id)).size).toBe(10);
        expect(manual.carousel.every(({ id }) => id.startsWith("local-"))).toBe(
          true,
        );
        expect(manual.carouselUpdatedAt).toBe(86_400_001);

        yield* replaceLocal([]);
        const otherUser = yield* get({ ...account, username: "other" });
        const otherServer = yield* get({
          ...account,
          primaryServerUrl: "https://other.test",
        });
        for (const snapshot of [otherUser, otherServer]) {
          expect(snapshot).toEqual({
            carousel: [],
            carouselUpdatedAt: null,
            sections: {},
          });
        }
        expect((yield* get()).carousel).toEqual(manual.carousel);
        expect(mock.requests.map(({ endpoint }) => endpoint)).toEqual([
          "ping.view",
          "getAlbumList2.view",
        ]);
      }),
    );
  });
});

describe("Phase 2 library contract", () => {
  it("accepts every Library and Sync schema in the native code generator", () => {
    const validated = validateContract(
      { core: LibraryRpcs.merge(SyncRpcs), host: HostCoreRpcs },
      "Library",
      true,
    );
    expect(validated.core.groups.map(({ rpcs }) => rpcs.length)).toEqual([
      21, 1,
    ]);
    expect(() => validateContract(contract, "Phase2", true)).not.toThrow();
  });

  it("round-trips streamed sync and SQL over duplex RPC and erases the former account's Home snapshot", async () => {
    using db = new DatabaseSync(":memory:");
    const frames: RpcFrame[] = [];
    const handlers = new Map<string, (frame: string) => void>();
    function transport(side: string, peer: string): RpcFrameTransport {
      return {
        sendFrame: (frame) => {
          frames.push(jsonFrameSerialization.decode(frame));
          handlers.get(peer)?.(frame);
        },
        onFrame: (receive) => {
          handlers.set(side, receive);
          return () => {
            handlers.delete(side);
          };
        },
      };
    }

    const mock = server();
    const sql = sqliteHost(db);
    const hostHandlers = HostPhase2Rpcs.toLayer({
      "Host.httpRequest": mock.http.httpRequest,
      "Host.downloadToFile": mock.http.downloadToFile,
      "Host.cancelDownload": () => Effect.void,
      "Host.wsConnect": () => Stream.empty,
      "Host.wsSend": () => Effect.void,
      "Host.wsClose": () => Effect.void,
      "Host.secureGet": ({ key }) => mock.storage.get(key),
      "Host.secureSet": ({ key, value }) => mock.storage.set(key, value),
      "Host.secureDelete": ({ key }) => mock.storage.delete(key),
      "Host.sqlExecute": sql.execute,
      "Host.sqlQuery": sql.query,
      "Host.sqlTransaction": ({ statements }) =>
        sql.withTransaction(statements),
    });

    await Effect.runPromise(
      Effect.scoped(
        Effect.gen(function* () {
          const core = yield* Layer.build(
            layerDuplexProtocol(transport("core", "host"), "core"),
          );
          const host = yield* Layer.build(
            layerDuplexProtocol(transport("host", "core"), "host"),
          );
          yield* RpcServer.make(HostPhase2Rpcs).pipe(
            Effect.provide(hostHandlers),
            Effect.provideService(
              RpcServer.Protocol,
              Context.get(host, RpcServer.Protocol),
            ),
            Effect.forkScoped,
          );
          yield* RpcServer.make(contract.core, {
            disableFatalDefects: true,
          }).pipe(
            Effect.provide(layerPhase2Core(sessionOptions)),
            Effect.provide(core),
            Effect.forkScoped,
          );
          const client = yield* RpcClient.make(contract.core).pipe(
            Effect.provide(host),
          );
          yield* client["Session.signIn"](login);
          const events = yield* Stream.runCollect(
            client["Sync.run"]({ mode: "full" }),
          );
          expect(events.at(-1)).toMatchObject({ phase: "done", progress: 100 });
          expect(
            yield* client["Library.queryAlbums"]({ search: "北京" }),
          ).toMatchObject([{ id: "a2" }]);
          expect(
            yield* client["Library.queryPlaylistSongs"]({
              id: FAVORITE_SONGS_ID,
            }),
          ).toMatchObject([{ id: "s2" }, { id: "s1" }]);
          yield* client["Subsonic.unstar"]({ songIds: ["s1"] });
          yield* client["Subsonic.star"]({ songIds: ["s3"] });
          expect(
            (yield* client["Library.queryPlaylistSongs"]({
              id: FAVORITE_SONGS_ID,
            }))
              .map(({ id }) => id)
              .sort(),
          ).toEqual(["s2", "s3"]);
          expect(
            yield* Effect.flip(
              client["Library.deletePlaylist"]({ id: FAVORITE_SONGS_ID }),
            ),
          ).toMatchObject({ _tag: "LibraryError", kind: "readOnlyPlaylist" });
          expect(
            (yield* client["Library.getHome"]({ offline: true })).carousel,
          ).toHaveLength(2);

          const snapshot = db.prepare(
            "SELECT value FROM kv_snapshots WHERE key = ? AND primaryServerUrl = ? AND username = ?",
          );
          expect(
            snapshot.get(
              HOME_SNAPSHOT_KEY,
              account.primaryServerUrl,
              account.username,
            ),
          ).toBeDefined();
          expect(
            yield* client["Session.signIn"]({ ...login, username: "other" }),
          ).toMatchObject({ _tag: "pendingSwitch" });
          expect(
            yield* client["Session.resolveAccountSwitch"]({
              decision: "erase",
            }),
          ).toMatchObject({ _tag: "signedIn" });
          expect(
            snapshot.get(
              HOME_SNAPSHOT_KEY,
              account.primaryServerUrl,
              account.username,
            ),
          ).toBeUndefined();
          expect(yield* client["Library.queryAlbums"]({})).toEqual([]);
          expect(
            (yield* client["Library.getHome"]({ offline: true })).carousel,
          ).toEqual([]);
          expect(frames.some(({ c, m }) => c === 0 && m._tag === "Chunk")).toBe(
            true,
          );
          expect(
            frames.some(
              ({ c, m }) =>
                c === 1 &&
                m._tag === "Request" &&
                m.tag === "Host.sqlTransaction",
            ),
          ).toBe(true);
          expect(
            frames.some(
              ({ c, m }) =>
                c === 1 && m._tag === "Request" && m.tag === "Host.sqlQuery",
            ),
          ).toBe(true);
        }),
      ).pipe(Effect.provide(TestClock.layer())),
    );
  });
});
