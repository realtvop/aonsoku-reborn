import type {
  HistoryPullResponse,
  HistoryPushRequest,
  HistoryPushResponse,
  HistoryPushResult,
  HistorySong,
} from "./protocol";
import { fail, integer, object } from "./security";
import type { Listen, Meta, Store, Timed } from "./store";

// The account's play history: its latest listens, one record each, up to
// `meta.historyLimit`. Every write that changes it takes the next
// `meta.historyRevision`. A listen that was removed leaves a tombstone, so
// that a device that missed it cannot add it again; ones up to
// `meta.historyClearedAt` cannot be added either.

const PREFIX = "listen:";
/** Swept by the alarm once it expires. */
const REMOVED_PREFIX = "tombstone:";
const RETENTION = 30 * 86400_000;
const MAX_ITEMS = 1000;
const MAX_LIMIT = 1000;
const MAX_SONG_BYTES = 16 * 1024;
const EVENT_ID = /^[A-Za-z0-9_-]{1,128}$/;
const encoder = new TextEncoder();

/** `song` is null for one that cannot be stored. */
type Push = Omit<HistoryPushRequest, "added"> & {
  added: {
    eventId: string;
    playedAt: number;
    song: HistorySong | null;
    replaces: boolean;
  }[];
};

function eventId(value: unknown): string {
  if (typeof value !== "string" || !EVENT_ID.test(value))
    fail("bad_message", "invalid history event ID");
  return value;
}

function positive(value: unknown): number | null {
  return value === null || value === undefined ? null : integer(value, 1);
}

function items(value: unknown): unknown[] {
  if (!Array.isArray(value) || value.length > MAX_ITEMS)
    fail("bad_message", "invalid history list");
  return value;
}

function songInput(value: unknown): HistorySong | null {
  const song = value as HistorySong | null | undefined;
  return typeof song?.id === "string" &&
    song.id &&
    encoder.encode(JSON.stringify(song)).byteLength <= MAX_SONG_BYTES
    ? song
    : null;
}

/** Validates a whole push; only a song that cannot be stored gets through. */
export function historyPush(input: Record<string, unknown>): Push {
  return {
    limit: positive(input.limit),
    limitAtLeast: positive(input.limitAtLeast),
    clearedAt: positive(input.clearedAt),
    removed: items(input.removed).map(eventId),
    added: items(input.added).map((value) => {
      const item = object(value);
      return {
        eventId: eventId(item.eventId),
        playedAt: integer(item.playedAt, 1),
        song: songInput(item.song),
        replaces: item.replaces === true,
      };
    }),
  };
}

/** Applies a validated push in one transaction. */
export function applyHistory(
  store: Store,
  push: Push,
): HistoryPushResponse & { changed: boolean } {
  return store.transaction(() => {
    const meta = store.get<Meta>("meta");
    if (!meta) fail("not_found", "account not found", 404);
    const now = Date.now();
    // Everything written here takes the same revision.
    const revision = meta.historyRevision + 1;
    let changed = false;

    const limit = Math.min(
      MAX_LIMIT,
      Math.max(push.limit ?? meta.historyLimit, push.limitAtLeast ?? 0),
    );
    if (limit !== meta.historyLimit) changed = true;

    let clearedAt = meta.historyClearedAt ?? 0;
    const until = Math.min(push.clearedAt ?? 0, now);
    if (until > clearedAt) {
      clearedAt = until;
      changed = true;
      for (const listen of store.list<Listen>(PREFIX))
        if (listen.playedAt <= until) store.delete(PREFIX + listen.eventId);
    }

    for (const id of push.removed) {
      if (store.get(PREFIX + id)) {
        store.delete(PREFIX + id);
        changed = true;
      }
      if (!store.get(REMOVED_PREFIX + id))
        store.set(REMOVED_PREFIX + id, {
          expires: now + RETENTION,
        } satisfies Timed);
    }

    const added = push.added.map((item): HistoryPushResult => {
      const { eventId, song } = item;
      // A clock that is ahead must not keep its listens on top.
      const playedAt = Math.min(item.playedAt, now);
      if (!song) return { eventId, status: "refused", playedAt };
      const key = PREFIX + eventId;
      const stored = store.get<Listen>(key);
      if (stored) {
        if (
          item.replaces &&
          JSON.stringify(stored.song) !== JSON.stringify(song)
        ) {
          store.set(key, { ...stored, song, revision } satisfies Listen);
          changed = true;
        }
        return { eventId, status: "stored", playedAt: stored.playedAt };
      }
      if (playedAt <= clearedAt || store.get(REMOVED_PREFIX + eventId))
        return { eventId, status: "removed", playedAt };
      store.set(key, { eventId, playedAt, song, revision } satisfies Listen);
      changed = true;
      return { eventId, status: "stored", playedAt };
    });

    if (changed) {
      for (const { eventId } of listens(store).slice(limit))
        store.delete(PREFIX + eventId);
      meta.historyRevision = revision;
      meta.historyLimit = limit;
      meta.historyClearedAt = clearedAt;
      store.set("meta", meta);
    }
    return { added, limit, latestRevision: meta.historyRevision, changed };
  });
}

/** `GET /v1/history?after_revision=` */
export function pullHistory(
  store: Store,
  meta: Meta,
  params: URLSearchParams,
): HistoryPullResponse {
  const after = integer(Number(params.get("after_revision") ?? 0));
  const all = listens(store);
  return {
    entries: all
      .filter(({ revision }) => revision > after)
      .map(({ eventId, playedAt, song }) => ({ eventId, playedAt, song })),
    eventIds: all.map(({ eventId }) => eventId),
    limit: meta.historyLimit,
    latestRevision: meta.historyRevision,
  };
}

/** Newest first. */
function listens(store: Store): Listen[] {
  return store
    .list<Listen>(PREFIX)
    .sort(
      (a, b) => b.playedAt - a.playedAt || (a.eventId < b.eventId ? 1 : -1),
    );
}
