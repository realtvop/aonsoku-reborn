import { Clock, Context, Effect, Layer, Schema, Semaphore } from "effect";
import { type AccountScope, normalizeServerUrl } from "../session/account.ts";
import type { AlbumListOptions, SubsonicAlbum } from "../subsonic/models.ts";
import { album, object, timestamp } from "../subsonic/response.ts";
import { isGatewayError } from "../subsonic/server-url-fallback.ts";
import type { SubsonicService } from "../subsonic/subsonic-service.ts";
import {
  HOME_SNAPSHOT_KEY,
  LEGACY_HOME_SNAPSHOT_KEY,
  LibraryService,
  libraryAlbum,
} from "./library-service.ts";
import { HomeSection, HomeSnapshot, LibraryError } from "./models.ts";
import { CoreSqlClient, statement } from "./sql-client.ts";

const CAROUSEL_TTL_MS = 86_400_000;
const CAROUSEL_SIZE = 10;
const SECTION_SIZE = 16;
const SWIFT_EPOCH_MS = 978_307_200_000;

const StoredSnapshot = Schema.Struct({
  ...HomeSnapshot.fields,
  carouselUpdatedAt: Schema.optional(HomeSnapshot.fields.carouselUpdatedAt),
});
const SnapshotRow = Schema.Struct({ value: Schema.String });
const decodeStored = Schema.decodeUnknownSync(StoredSnapshot);
type Snapshot = typeof HomeSnapshot.Type;
type Section = typeof HomeSection.Type;

const sectionOrder = {
  recentlyPlayed: { local: "recentlyPlayed", remote: "recent" },
  mostPlayed: { local: "mostPlayed", remote: "frequent" },
  recentlyAdded: { local: "recentlyAdded", remote: "newest" },
  explore: { local: "random", remote: "random" },
} as const;

function remoteAlbum(item: SubsonicAlbum) {
  return libraryAlbum({ ...item, starredAt: timestamp(item.starred) });
}

function restoreLegacy(
  value: string,
  { primaryServerUrl, username }: AccountScope,
): Snapshot | null {
  const raw = object(JSON.parse(value));
  if (typeof raw.accountKey !== "string") return null;
  const key = /^(\d+):/.exec(raw.accountKey);
  if (!key) return null;
  const bytes = new TextEncoder().encode(raw.accountKey.slice(key[0].length));
  const length = Number(key[1]);
  if (!Number.isSafeInteger(length) || length > bytes.length) return null;
  const decoder = new TextDecoder("utf-8", { fatal: true });
  if (
    normalizeServerUrl(decoder.decode(bytes.subarray(0, length))) !==
      primaryServerUrl ||
    decoder.decode(bytes.subarray(length)) !== username
  )
    return null;
  const convertDate = (value: unknown) => {
    const ms = SWIFT_EPOCH_MS + Number(value) * 1_000;
    return typeof value === "number" &&
      Number.isFinite(ms) &&
      Math.abs(ms) <= 8.64e15
      ? new Date(ms).toISOString()
      : null;
  };
  function albums(value: unknown) {
    if (!Array.isArray(value)) return [];
    return value.flatMap((entry: unknown) => {
      const item = object(entry);
      const parsed = album({
        ...item,
        created: convertDate(item.created),
        played: convertDate(item.played),
        starred: convertDate(item.starred),
      });
      return parsed ? [remoteAlbum(parsed)] : [];
    });
  }
  return {
    carousel: albums(raw.carousel).slice(0, CAROUSEL_SIZE),
    carouselUpdatedAt: timestamp(convertDate(raw.carouselUpdatedAt)),
    sections: Object.fromEntries(
      Object.entries(object(raw.sections)).map(([section, list]) => [
        section,
        albums(list),
      ]),
    ),
  };
}

function storage<A, E, R>(effect: Effect.Effect<A, E, R>) {
  return Effect.mapError(effect, () => new LibraryError({ kind: "storage" }));
}

const makeHome = Effect.gen(function* () {
  const sql = yield* CoreSqlClient;
  const library = yield* LibraryService;
  const lock = yield* Semaphore.make(1);

  function read(key: string, primaryServerUrl: string, username: string) {
    return storage(
      sql.query(
        statement(
          "SELECT value FROM kv_snapshots WHERE key = ? AND primaryServerUrl = ? AND username = ?",
          key,
          primaryServerUrl,
          username,
        ),
        SnapshotRow,
      ),
    );
  }

  function load(account: AccountScope) {
    return Effect.gen(function* () {
      const [current] = yield* read(
        HOME_SNAPSHOT_KEY,
        account.primaryServerUrl,
        account.username,
      );
      const [legacy] = current
        ? []
        : yield* read(LEGACY_HOME_SNAPSHOT_KEY, "", "");
      try {
        if (current) {
          const decoded = decodeStored(JSON.parse(current.value));
          return {
            ...decoded,
            carouselUpdatedAt: decoded.carouselUpdatedAt ?? null,
          };
        }
        if (legacy) {
          const restored = restoreLegacy(legacy.value, account);
          if (restored) return restored;
        }
      } catch {
        // A malformed cache can be rebuilt from library metadata.
      }
      return { carousel: [], carouselUpdatedAt: null, sections: {} };
    });
  }

  function save(
    account: AccountScope,
    snapshot: Snapshot,
    now: number,
    seed = false,
  ) {
    const key = [
      HOME_SNAPSHOT_KEY,
      account.primaryServerUrl,
      account.username,
    ] as const;
    const value = JSON.stringify(snapshot);
    return storage(
      sql.transaction([
        statement(
          "INSERT OR IGNORE INTO kv_snapshots (key, primaryServerUrl, username, value, updatedAt) VALUES (?, ?, ?, ?, ?)",
          ...key,
          value,
          now,
        ),
        ...(seed
          ? []
          : [
              statement(
                "UPDATE kv_snapshots SET value = ?, updatedAt = ? WHERE key = ? AND primaryServerUrl = ? AND username = ?",
                value,
                now,
                ...key,
              ),
            ]),
      ]),
    );
  }

  function fetchAlbums(
    client: SubsonicService["Service"],
    type: AlbumListOptions["type"],
    size: number,
    hasSavedCarousel = false,
  ) {
    return client.getAlbums({ type, size }).pipe(
      Effect.map((items) => items.slice(0, size).map(remoteAlbum)),
      Effect.catch((error) => {
        if (hasSavedCarousel && isGatewayError(error))
          return Effect.succeed(null);
        switch (error.kind) {
          case "connection":
          case "timeout":
          case "network":
          case "transport":
            return Effect.succeed(null);
          default:
            return Effect.fail(error);
        }
      }),
    );
  }

  function get(
    account: AccountScope,
    client: SubsonicService["Service"],
    options: { readonly manual?: boolean; readonly offline?: boolean } = {},
  ) {
    return lock.withPermit(
      Effect.gen(function* () {
        const snapshot = yield* load(account);
        const now = yield* Clock.currentTimeMillis;
        let { carousel, carouselUpdatedAt } = snapshot;
        if (!options.manual && carousel.length && carouselUpdatedAt === null) {
          carouselUpdatedAt = now;
        } else if (
          options.manual ||
          !carousel.length ||
          (carouselUpdatedAt !== null &&
            now - carouselUpdatedAt >= CAROUSEL_TTL_MS)
        ) {
          const local = yield* library.queryAlbums({
            sort: "random",
            limit: CAROUSEL_SIZE,
          });
          const selected =
            local.length || options.offline
              ? local
              : yield* fetchAlbums(
                  client,
                  "random",
                  CAROUSEL_SIZE,
                  carousel.length > 0,
                );
          if (selected?.length) {
            carousel = selected;
            carouselUpdatedAt = yield* Clock.currentTimeMillis;
          }
        }
        const sections = { ...snapshot.sections };
        for (const section of HomeSection.literals) {
          if (sections[section] !== undefined) continue;
          const albums = yield* library.queryAlbums({
            sort: sectionOrder[section].local,
            limit: SECTION_SIZE,
          });
          if (albums.length) sections[section] = albums;
        }
        const result = { carousel, carouselUpdatedAt, sections };
        yield* save(account, result, yield* Clock.currentTimeMillis);
        return result;
      }),
    );
  }

  function refreshSection(
    account: AccountScope,
    client: SubsonicService["Service"],
    section: Section,
    offline = false,
  ) {
    const sort = sectionOrder[section];
    return Effect.gen(function* () {
      const remote = offline
        ? null
        : yield* fetchAlbums(client, sort.remote, SECTION_SIZE);
      return yield* lock.withPermit(
        Effect.gen(function* () {
          const snapshot = yield* load(account);
          const albums =
            remote ??
            snapshot.sections[section] ??
            (yield* library.queryAlbums({
              sort: sort.local,
              limit: SECTION_SIZE,
            }));
          yield* save(
            account,
            {
              ...snapshot,
              sections: { ...snapshot.sections, [section]: albums },
            },
            yield* Clock.currentTimeMillis,
          );
          return albums;
        }),
      );
    });
  }

  return {
    get,
    refreshSection,
    seed: (account: AccountScope, snapshot: Snapshot) =>
      lock.withPermit(
        Effect.asVoid(
          Effect.flatMap(Clock.currentTimeMillis, (now) =>
            save(account, snapshot, now, true),
          ),
        ),
      ),
  };
});

export class HomeCarousel extends Context.Service<
  HomeCarousel,
  Effect.Success<typeof makeHome>
>()("@aonsoku/core/HomeCarousel") {
  static readonly layer = Layer.effect(HomeCarousel, makeHome);
}
