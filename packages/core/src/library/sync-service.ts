import {
  Cause,
  Clock,
  Context,
  Effect,
  Exit,
  Layer,
  Queue,
  Schema,
  Semaphore,
  Stream,
} from "effect";
import type { SqlStatement } from "../host/index.ts";
import { SubsonicError } from "../subsonic/models.ts";
import { SubsonicService } from "../subsonic/subsonic-service.ts";
import { FAVORITES_CHECKPOINT, LibraryService } from "./library-service.ts";
import {
  FAVORITE_SONGS_ID,
  LibraryError,
  type SyncMode,
  type SyncProgress,
} from "./models.ts";
import { CoreSqlClient, statement } from "./sql-client.ts";
import {
  removePlaylist,
  saveAlbum,
  saveArtist,
  savePlaylistDetail,
  saveSong,
} from "./writes.ts";

const PAGE_SIZE = 500;
const TIER_TTL_MS = { t1: 300_000, t2: 1_800_000, t3: 7_200_000 };
const OWNER_KEY = "library-owner.v1";
const IdRow = Schema.Struct({ id: Schema.String });
const SyncStateRow = Schema.Struct({
  lastSyncedAt: Schema.NullOr(Schema.Int),
  checkpointJson: Schema.NullOr(Schema.String),
});

type Tier = keyof typeof TIER_TTL_MS;
const tierKey = (tier: Tier) =>
  tier === "t1" ? FAVORITES_CHECKPOINT : "tier:" + tier;
type SyncError = LibraryError | SubsonicError;
type Emit = (progress: SyncProgress) => Effect.Effect<unknown>;

function syncState(key: string, now: number, checkpoint: string | null = null) {
  return [
    statement(
      "INSERT OR IGNORE INTO sync_state (key, lastSyncedAt, checkpointJson) VALUES (?, ?, ?)",
      key,
      now,
      checkpoint,
    ),
    statement(
      "UPDATE sync_state SET lastSyncedAt = ?, checkpointJson = ? WHERE key = ?",
      now,
      checkpoint,
      key,
    ),
  ];
}

function progress(
  phase: SyncProgress["phase"],
  tier: Tier | null = null,
  processedItems = 0,
  totalItems = 0,
): SyncProgress {
  return {
    phase,
    tier,
    processedItems,
    totalItems,
    isSyncing: phase !== "done" && phase !== "cancelled",
    progress:
      phase === "done"
        ? 100
        : totalItems
          ? Math.floor((processedItems * 100) / totalItems)
          : 0,
  };
}

export function syncProgressStream<R>(
  run: (emit: Emit) => Effect.Effect<void, SyncError, R>,
) {
  const capacity = 16;
  return Stream.unwrap(
    Effect.map(Semaphore.make(capacity), (permits) =>
      Stream.callback<SyncProgress, SyncError, R>(
        (queue) =>
          run((value) =>
            Effect.andThen(permits.take(1), Queue.offer(queue, value)),
          ).pipe(
            Effect.onExit((exit) =>
              Effect.sync(() => {
                if (
                  Exit.isSuccess(exit) ||
                  Cause.hasInterruptsOnly(exit.cause)
                ) {
                  Queue.offerUnsafe(
                    queue,
                    progress(Exit.isSuccess(exit) ? "done" : "cancelled"),
                  );
                  Queue.endUnsafe(queue);
                } else Queue.failCauseUnsafe(queue, exit.cause);
              }),
            ),
          ),
        // Reserve one slot for the terminal event even if progress is backpressured.
        { bufferSize: capacity + 1 },
      ).pipe(
        Stream.tap((event) =>
          event.isSyncing ? Effect.asVoid(permits.release(1)) : Effect.void,
        ),
      ),
    ),
  );
}

function readError<A, E, R>(effect: Effect.Effect<A, E, R>) {
  return Effect.mapError(effect, () => new LibraryError({ kind: "storage" }));
}

const makeSyncService = Effect.gen(function* () {
  const sql = yield* CoreSqlClient;
  const library = yield* LibraryService;
  const tx = (ops: readonly SqlStatement[]) =>
    ops.length ? readError(Effect.asVoid(sql.transaction(ops))) : Effect.void;

  function getState(key: string) {
    return readError(
      sql.query(
        statement(
          "SELECT lastSyncedAt, checkpointJson FROM sync_state WHERE key = ?",
          key,
        ),
        SyncStateRow,
      ),
    ).pipe(Effect.map((rows) => rows[0]));
  }

  function stale(query: string, seen: ReadonlySet<string>) {
    return Effect.gen(function* () {
      const removed: string[] = [];
      let after: string | null = null;
      for (;;) {
        const page: ReadonlyArray<typeof IdRow.Type> = yield* readError(
          sql.query(
            after === null
              ? statement(`${query} ORDER BY id LIMIT ?`, PAGE_SIZE)
              : statement(
                  `SELECT id FROM (${query}) WHERE id > ? ORDER BY id LIMIT ?`,
                  after,
                  PAGE_SIZE,
                ),
            IdRow,
          ),
        );
        for (const { id } of page) if (!seen.has(id)) removed.push(id);
        if (page.length < PAGE_SIZE) return removed;
        after = page[page.length - 1].id;
      }
    });
  }

  function run(mode: typeof SyncMode.Type, emit: Emit) {
    return library.withWriteLock(
      Effect.gen(function* () {
        const client = yield* SubsonicService;
        const account = client.getAccount();
        const owner = JSON.stringify([
          account.primaryServerUrl,
          account.username,
        ]);
        const lastOwner = yield* getState(OWNER_KEY);
        if (lastOwner?.checkpointJson !== owner) {
          const now = yield* Clock.currentTimeMillis;
          yield* tx([
            ...(lastOwner ? [statement("DELETE FROM sync_state")] : []),
            ...syncState(OWNER_KEY, now, owner),
          ]);
        }
        yield* emit(progress("idle"));

        function shouldRun(tier: Tier) {
          return Effect.gen(function* () {
            if (mode === "full") return true;
            const state = yield* getState(tierKey(tier));
            const last = state?.lastSyncedAt;
            const now = yield* Clock.currentTimeMillis;
            return (
              last == null || last > now || now - last >= TIER_TTL_MS[tier]
            );
          });
        }

        function checkpoint(tier: Tier) {
          return Effect.map(Clock.currentTimeMillis, (now) =>
            syncState(tierKey(tier), now),
          );
        }

        if (yield* shouldRun("t1")) {
          yield* emit(progress("genres", "t1"));
          const genres = yield* client.getGenres();
          yield* tx([
            statement("DELETE FROM genres"),
            ...genres.map((genre) =>
              statement(
                "INSERT OR REPLACE INTO genres (value, songCount, albumCount) VALUES (?, ?, ?)",
                genre.name,
                genre.songCount,
                genre.albumCount,
              ),
            ),
          ]);
          yield* emit(progress("genres", "t1", genres.length, genres.length));

          yield* emit(progress("playlists", "t1"));
          const playlists = (yield* client.getPlaylists()).filter(
            ({ id }) => id !== FAVORITE_SONGS_ID,
          );
          const playlistIds = new Set(playlists.map(({ id }) => id));
          let processed = 0;
          for (const { id } of playlists) {
            const detail = yield* client.getPlaylist(id);
            yield* tx(savePlaylistDetail(detail));
            yield* emit(
              progress("playlists", "t1", ++processed, playlists.length),
            );
          }
          const gone = yield* stale("SELECT id FROM playlists", playlistIds);
          yield* tx(gone.flatMap(removePlaylist));

          yield* emit(progress("favorites", "t1"));
          const favorites = yield* client.getStarred2();
          const starred = [
            {
              read: "SELECT id FROM albums WHERE starredAt IS NOT NULL",
              clear:
                "UPDATE albums SET starred = NULL, starredAt = NULL WHERE id = ?",
              items: favorites.albums.map((item) => ({
                id: item.id,
                op: saveAlbum(item, true),
              })),
            },
            {
              read: "SELECT id FROM artists WHERE starredAt IS NOT NULL",
              clear:
                "UPDATE artists SET starred = NULL, starredAt = NULL WHERE id = ?",
              items: favorites.artists.map((item) => ({
                id: item.id,
                op: saveArtist(item, true),
              })),
            },
            {
              read: "SELECT id FROM songs WHERE starredAt IS NOT NULL",
              clear:
                "UPDATE songs SET starred = NULL, starredAt = NULL WHERE id = ?",
              items: favorites.songs.map((item) => ({
                id: item.id,
                op: saveSong(item, true),
              })),
            },
          ];
          const favoriteOps: SqlStatement[] = [];
          let total = 0;
          for (const { read, clear, items } of starred) {
            const removed = yield* stale(
              read,
              new Set(items.map(({ id }) => id)),
            );
            favoriteOps.push(
              ...removed.map((id) => statement(clear, id)),
              ...items.flatMap(({ op }) => op),
            );
            total += items.length;
          }
          yield* tx([...favoriteOps, ...(yield* checkpoint("t1"))]);
          yield* emit(progress("favorites", "t1", total, total));
        }

        if (yield* shouldRun("t2")) {
          yield* emit(progress("artists", "t2"));
          const artists = yield* client.getArtists();
          const gone = yield* stale(
            "SELECT id FROM artists",
            new Set(artists.map(({ id }) => id)),
          );
          yield* tx([
            ...artists.flatMap((artist) => saveArtist(artist)),
            ...gone.map((id) =>
              statement("DELETE FROM artists WHERE id = ?", id),
            ),
          ]);
          yield* emit(
            progress("artists", "t2", artists.length, artists.length),
          );

          yield* emit(progress("albums", "t2"));
          const albums = yield* syncPages(
            (offset) =>
              client.getAlbums({
                type: "alphabeticalByName",
                size: PAGE_SIZE,
                offset,
              }),
            (page) => tx(page.flatMap((album) => saveAlbum(album))),
            (processed) => emit(progress("albums", "t2", processed)),
          );
          const removed = yield* stale("SELECT id FROM albums", albums);
          yield* tx([
            ...removed.map((id) =>
              statement("DELETE FROM albums WHERE id = ?", id),
            ),
            ...(yield* checkpoint("t2")),
          ]);
          yield* emit(progress("albums", "t2", albums.size, albums.size));
        }

        if (yield* shouldRun("t3")) {
          yield* emit(progress("songs", "t3"));
          const query =
            client.getServerInfo().serverType === "navidrome" ? '""' : "";
          const songs = yield* syncPages(
            (songOffset) =>
              Effect.map(
                client.search3({
                  query,
                  artistCount: 0,
                  artistOffset: 0,
                  albumCount: 0,
                  albumOffset: 0,
                  songCount: PAGE_SIZE,
                  songOffset,
                }),
                (result) => result.songs,
              ),
            (page) => tx(page.flatMap((song) => saveSong(song))),
            (processed) => emit(progress("songs", "t3", processed)),
          );
          const removed = songs.size
            ? yield* stale("SELECT id FROM songs", songs)
            : [];
          const deletions =
            removed.length <= Math.ceil(songs.size / 10) ? removed : [];
          yield* tx([
            ...deletions.map((id) =>
              statement("DELETE FROM songs WHERE id = ?", id),
            ),
            ...(yield* checkpoint("t3")),
          ]);
          yield* emit(progress("songs", "t3", songs.size, songs.size));
        }

        yield* tx(syncState("full-sync", yield* Clock.currentTimeMillis));
      }),
    );
  }
  return { run };
});

function syncPages<A extends { readonly id: string }>(
  fetch: (offset: number) => Effect.Effect<readonly A[], SubsonicError>,
  save: (page: readonly A[]) => Effect.Effect<void, LibraryError>,
  report: (processed: number) => Effect.Effect<unknown>,
) {
  return Effect.gen(function* () {
    const seen = new Set<string>();
    for (let offset = 0; ; offset += PAGE_SIZE) {
      const page = yield* fetch(offset);
      const ids = new Set(page.map(({ id }) => id));
      if (
        page.length > PAGE_SIZE ||
        ids.size !== page.length ||
        page.some(({ id }) => seen.has(id))
      ) {
        // Overlapping or oversized pages cannot establish a complete scan.
        return yield* new SubsonicError({ kind: "invalidResponse" });
      }
      yield* save(page);
      for (const { id } of page) seen.add(id);
      if (page.length < PAGE_SIZE) return seen;
      yield* report(seen.size);
    }
  });
}

export class SyncService extends Context.Service<
  SyncService,
  Effect.Success<typeof makeSyncService>
>()("@aonsoku/core/SyncService") {
  static readonly layer = Layer.effect(SyncService, makeSyncService);
}
