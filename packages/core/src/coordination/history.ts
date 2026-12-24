// The account's play history, synced through a coordination server.
//
// A coordination server that negotiates `CoordinationCapability.HISTORY_SYNC`
// keeps the account's latest listens and how many of them to keep. Listens are
// only added and removed, so there is nothing to merge: a device pushes the
// ones it recorded and what the user removed, then pulls the listens after
// its cursor and the IDs of all that are left. Whatever this device had
// synced and the server no longer lists was removed, cleared or pushed out by
// newer ones, on whichever device. The one change to a listen is that the
// library's copy takes the place of a source's song once it was added.
// Without the capability (older versions, no coordination) the history stays
// on the device and is pushed the first time a server that has it is reached.
//
// Everything here is pure and browser-safe: Web and Electron drive it from
// `CoordinationManager`, native hosts through the core's Coordination domain.

export const HISTORY_PATH = "/v1/history";

/** Listens a server keeps per account; a device keeps as many at most. */
export const HISTORY_MAX_ENTRIES = 1000;

export const HISTORY_DEFAULT_LIMIT = 100;

/** Listens in one push, which keeps it well below the servers' body limit. */
export const HISTORY_PUSH_LIMIT = 50;

/** Removals in one push. */
export const HISTORY_REMOVE_LIMIT = 500;

/**
 * What another device needs to show a song and find it again, under the
 * Subsonic names. IDs may be those of a Companion preview
 * (`companion/preview-song.ts`), which hold no address or token.
 */
export interface HistorySong {
  id: string;
  title: string;
  artist: string;
  artistId: string | null;
  album: string;
  albumId: string | null;
  coverArt: string | null;
  /** Seconds. */
  duration: number;
  /** Each credited artist, where the library names them. */
  artists: { id: string | null; name: string }[];
}

/**
 * `synced`: the server has it. `replaced`: its song changed here, which the
 * server must learn. `refused`: the server will not take it, so it stays on
 * this device alone.
 */
export type HistoryEntryState = "pending" | "replaced" | "synced" | "refused";

/**
 * `changed`: set on this device, which the server must learn. `joining`: from
 * before this device synced with the account, whose limit it takes unless
 * that is lower than one raised here, which would drop listens.
 */
export type HistoryLimitState = "synced" | "changed" | "joining";

/** One listen. A device may keep more of the song than it sends. */
export interface HistoryEntry<Song extends { id: string } = HistorySong> {
  /** A UUID. */
  eventId: string;
  /** When it started, in ms since the Unix epoch. */
  playedAt: number;
  song: Song;
  state: HistoryEntryState;
}

/** The history of one account on one device. */
export interface HistoryDocument<Song extends { id: string } = HistorySong> {
  version: 1;
  /** The server-side copy it syncs with; null before the first sync. */
  scope: string | null;
  /** The last revision pulled from there. */
  cursor: number;
  /** Listens kept, on every device of the account. */
  limit: number;
  limitState: HistoryLimitState;
  /** The history was cleared up to this time, which the server must learn. */
  clearedAt: number | null;
  /** Listens removed here, which the server must learn. */
  removed: string[];
  /** Newest first. */
  entries: HistoryEntry<Song>[];
}

/** `POST /v1/history`: applied in this order, in one transaction. */
export interface HistoryPushRequest {
  /** Sets the account's limit. */
  limit: number | null;
  /** Raises the account's limit to this if it is lower. */
  limitAtLeast: number | null;
  clearedAt: number | null;
  removed: string[];
  added: {
    eventId: string;
    playedAt: number;
    song: HistorySong;
    /** Takes the place of the song stored for the listen. */
    replaces: boolean;
  }[];
}

export interface HistoryPushResult {
  eventId: string;
  /** `removed`: it was removed or cleared on another device meanwhile. */
  status: "stored" | "removed" | "refused";
  /** As stored: never later than the server's clock. */
  playedAt: number;
}

export interface HistoryPushResponse {
  added: HistoryPushResult[];
  limit: number;
  latestRevision: number;
}

/** `GET /v1/history?after_revision=` */
export interface HistoryPullResponse {
  /** The listens stored after that revision. */
  entries: { eventId: string; playedAt: number; song: HistorySong }[];
  /** Every listen the account has. */
  eventIds: string[];
  limit: number;
  latestRevision: number;
}

/** Server -> client WebSocket notice after another device wrote. */
export interface HistoryChangedMessage {
  type: "history_changed";
  latestRevision: number;
}

export function emptyHistoryDocument<Song extends { id: string } = HistorySong>(
  limit = HISTORY_DEFAULT_LIMIT,
): HistoryDocument<Song> {
  return {
    version: 1,
    scope: null,
    cursor: 0,
    limit: clampLimit(limit),
    limitState: "joining",
    clearedAt: null,
    removed: [],
    entries: [],
  };
}

/**
 * Reads a persisted document, dropping anything malformed. `song` reads a
 * song as this device keeps it.
 */
export function parseHistoryDocument<Song extends { id: string }>(
  raw: unknown,
  song: (raw: unknown) => Song | null,
): HistoryDocument<Song> {
  if (!isRecord(raw) || raw.version !== 1) return emptyHistoryDocument();
  const entries: HistoryEntry<Song>[] = [];
  for (const item of Array.isArray(raw.entries) ? raw.entries : []) {
    if (!isRecord(item) || !isText(item.eventId) || !isTime(item.playedAt)) {
      continue;
    }
    const read = song(item.song);
    if (!read) continue;
    const { state } = item;
    entries.push({
      eventId: item.eventId,
      playedAt: item.playedAt,
      song: read,
      state:
        state === "synced" || state === "replaced" || state === "refused"
          ? state
          : "pending",
    });
  }
  const limit = clampLimit(
    typeof raw.limit === "number" ? raw.limit : HISTORY_DEFAULT_LIMIT,
  );
  const { limitState } = raw;
  return {
    version: 1,
    scope: typeof raw.scope === "string" ? raw.scope : null,
    cursor: isRevision(raw.cursor) ? raw.cursor : 0,
    limit,
    limitState:
      limitState === "synced" || limitState === "changed"
        ? limitState
        : "joining",
    clearedAt: isTime(raw.clearedAt) ? raw.clearedAt : null,
    removed: Array.isArray(raw.removed) ? raw.removed.filter(isText) : [],
    entries: arrange(entries, limit),
  };
}

/** Records a listen. */
export function addHistory<Song extends { id: string }>(
  doc: HistoryDocument<Song>,
  entry: { eventId: string; playedAt: number; song: Song },
): HistoryDocument<Song> {
  if (doc.entries.some(({ eventId }) => eventId === entry.eventId)) return doc;
  return {
    ...doc,
    entries: arrange(
      [{ ...entry, state: "pending" }, ...doc.entries],
      doc.limit,
    ),
  };
}

/**
 * Takes in a history kept before this document, newest first. Listens
 * without a time get one just before the next newer one's, so that they keep
 * their order; ones without an ID get it from `newId`.
 */
export function importHistory<Song extends { id: string }>(
  doc: HistoryDocument<Song>,
  entries: readonly {
    eventId?: string | null;
    playedAt?: number | null;
    song: Song;
  }[],
  now: number,
  newId: () => string,
): HistoryDocument<Song> {
  let newer = now;
  let next = doc;
  for (const { eventId, playedAt, song } of entries) {
    const time = Math.min(isTime(playedAt) ? playedAt : newer - 1000, newer);
    next = addHistory(next, {
      eventId: eventId || newId(),
      playedAt: time,
      song,
    });
    newer = time;
  }
  return next;
}

/** Removes listens on every device. */
export function removeHistory<Song extends { id: string }>(
  doc: HistoryDocument<Song>,
  eventIds: readonly string[],
): HistoryDocument<Song> {
  const gone = new Set(eventIds);
  const removed = doc.entries.filter(({ eventId }) => gone.has(eventId));
  if (removed.length === 0) return doc;
  return {
    ...doc,
    entries: doc.entries.filter(({ eventId }) => !gone.has(eventId)),
    // One still pending may have reached the server without an answer.
    removed: doc.scope
      ? [
          ...doc.removed,
          ...removed
            .filter(({ state }) => state !== "refused")
            .map(({ eventId }) => eventId),
        ]
      : [],
  };
}

/**
 * Clears the history on every device, up to now: what another device plays
 * later stays, whenever the server learns of this.
 */
export function clearHistory<Song extends { id: string }>(
  doc: HistoryDocument<Song>,
  now: number,
): HistoryDocument<Song> {
  // The clock may have been ahead when a listen was recorded.
  const latest = Math.max(now, doc.entries[0]?.playedAt ?? 0);
  return {
    ...doc,
    entries: [],
    removed: [],
    // A device that joins an account later does not clear that history.
    clearedAt: doc.scope ? latest : null,
  };
}

/** Changes the songs of entries, by event ID, on every device. */
export function replaceHistorySongs<Song extends { id: string }>(
  doc: HistoryDocument<Song>,
  songs: ReadonlyMap<string, Song>,
): HistoryDocument<Song> {
  if (!doc.entries.some(({ eventId }) => songs.has(eventId))) return doc;
  return {
    ...doc,
    entries: doc.entries.map((entry) => {
      const song = songs.get(entry.eventId);
      return song ? { ...entry, song, state: "replaced" } : entry;
    }),
  };
}

/** Sets how many listens every device keeps. */
export function limitHistory<Song extends { id: string }>(
  doc: HistoryDocument<Song>,
  limit: number,
): HistoryDocument<Song> {
  const next = clampLimit(limit);
  if (next === doc.limit) return doc;
  return {
    ...doc,
    limit: next,
    limitState: "changed",
    // Lowered and raised again before a sync: the server still has the rest.
    cursor: next > doc.limit ? 0 : doc.cursor,
    entries: arrange(doc.entries, next),
  };
}

/**
 * Points the document at a server and account. In a new scope every listen
 * is pushed, so this device's history joins the account's, and what was
 * removed before stays this device's business.
 */
export function rebaseHistory<Song extends { id: string }>(
  doc: HistoryDocument<Song>,
  scope: string,
): HistoryDocument<Song> {
  if (doc.scope === scope) return doc;
  return {
    ...doc,
    scope,
    cursor: 0,
    limitState: "joining",
    clearedAt: null,
    removed: [],
    entries: doc.entries.map((entry) => ({ ...entry, state: "pending" })),
  };
}

/** What the server does not know yet; null when it knows everything. */
export function pendingHistoryPush<Song extends { id: string }>(
  doc: HistoryDocument<Song>,
): HistoryPushRequest | null {
  const { clearedAt, limit, limitState } = doc;
  const removed = doc.removed.slice(0, HISTORY_REMOVE_LIMIT);
  const added = doc.entries
    .filter(({ state }) => state === "pending" || state === "replaced")
    .slice(0, HISTORY_PUSH_LIMIT)
    .flatMap(({ eventId, playedAt, song, state }) => {
      const sent = historySong(song);
      const replaces = state === "replaced";
      return sent ? [{ eventId, playedAt, song: sent, replaces }] : [];
    });
  const request: HistoryPushRequest = {
    limit: limitState === "changed" ? limit : null,
    limitAtLeast:
      limitState === "joining" && limit > HISTORY_DEFAULT_LIMIT ? limit : null,
    clearedAt,
    removed,
    added,
  };
  return request.limit === null &&
    request.limitAtLeast === null &&
    clearedAt === null &&
    removed.length === 0 &&
    added.length === 0
    ? null
    : request;
}

export function applyHistoryPush<Song extends { id: string }>(
  doc: HistoryDocument<Song>,
  request: HistoryPushRequest,
  response: HistoryPushResponse,
): HistoryDocument<Song> {
  const sent = new Set(request.removed);
  const results = new Map(response.added.map((item) => [item.eventId, item]));
  const pushed = new Map(request.added.map((item) => [item.eventId, item]));
  const entries = doc.entries.flatMap((entry): HistoryEntry<Song>[] => {
    const item = pushed.get(entry.eventId);
    if (!item) return [entry];
    const result = results.get(entry.eventId);
    // Left out of the answer: do not send it over and over.
    if (!result || result.status === "refused") {
      return [{ ...entry, state: "refused" }];
    }
    if (result.status === "removed") return [];
    // Replaced meanwhile: that is still to be sent.
    if (entry.song.id !== item.song.id) return [entry];
    return [{ ...entry, playedAt: result.playedAt, state: "synced" }];
  });
  // Set again meanwhile: that is still to be sent.
  const limitSent =
    request.limit === doc.limit || request.limitAtLeast === doc.limit;
  const limit = limitSent ? clampLimit(response.limit) : doc.limit;
  return {
    ...doc,
    limit,
    limitState: limitSent ? "synced" : doc.limitState,
    // Cleared again meanwhile: likewise.
    clearedAt: doc.clearedAt === request.clearedAt ? null : doc.clearedAt,
    removed: doc.removed.filter((eventId) => !sent.has(eventId)),
    entries: arrange(entries, limit),
  };
}

/**
 * Applies a pull. `song` makes a song as this device keeps it from the one
 * sent; an entry that is here already keeps its own, unless the library's
 * copy took its place on another device.
 */
export function applyHistoryPull<Song extends { id: string }>(
  doc: HistoryDocument<Song>,
  response: HistoryPullResponse,
  song: (sent: HistorySong) => Song,
): HistoryDocument<Song> {
  const live = new Set(response.eventIds);
  const removed = new Set(doc.removed);
  const sent = new Map(response.entries.map((item) => [item.eventId, item]));
  const entries = doc.entries.flatMap((entry): HistoryEntry<Song>[] => {
    if (entry.state !== "synced") return [entry];
    if (!live.has(entry.eventId)) return [];
    const other = sent.get(entry.eventId);
    return other && other.song.id !== entry.song.id
      ? [{ ...entry, song: song(other.song) }]
      : [entry];
  });
  const known = new Set(entries.map(({ eventId }) => eventId));
  for (const entry of response.entries) {
    const { eventId, playedAt } = entry;
    // Removed or cleared here since the last push.
    if (known.has(eventId) || removed.has(eventId)) continue;
    if (doc.clearedAt !== null && playedAt <= doc.clearedAt) continue;
    entries.push({
      eventId,
      playedAt,
      song: song(entry.song),
      state: "synced",
    });
  }
  const changed = doc.limitState === "changed";
  const limit = changed ? doc.limit : clampLimit(response.limit);
  return {
    ...doc,
    cursor: response.latestRevision,
    limit,
    limitState: changed ? "changed" : "synced",
    entries: arrange(entries, limit),
  };
}

/** A `history_changed` notice this document has not caught up with. */
export function historyChangeConcerns(
  doc: HistoryDocument<{ id: string }>,
  message: { latestRevision?: unknown },
): boolean {
  return !isRevision(message.latestRevision)
    ? true
    : message.latestRevision !== doc.cursor;
}

export function historyPullPath(afterRevision: number): string {
  return `${HISTORY_PATH}?after_revision=${afterRevision}`;
}

/** What is sent of a song, from any object with Subsonic's names. */
export function historySong(raw: unknown): HistorySong | null {
  if (!isRecord(raw)) return null;
  const id = typeof raw.id === "string" ? raw.id : "";
  if (!id) return null;
  const { duration } = raw;
  return {
    id,
    title: text(raw.title),
    artist: text(raw.artist),
    artistId: identifier(raw.artistId),
    album: text(raw.album),
    albumId: identifier(raw.albumId),
    coverArt: identifier(raw.coverArt),
    duration:
      typeof duration === "number" && Number.isFinite(duration) && duration > 0
        ? duration
        : 0,
    artists: (Array.isArray(raw.artists) ? raw.artists : [])
      .slice(0, MAX_ARTISTS)
      .flatMap((artist) => {
        const name = isRecord(artist) ? text(artist.name) : "";
        return name ? [{ id: identifier(artist.id), name }] : [];
      }),
  };
}

/** Validates a push answer; null when it is not one. */
export function decodeHistoryPush(raw: unknown): HistoryPushResponse | null {
  if (
    !isRecord(raw) ||
    !Array.isArray(raw.added) ||
    !isTime(raw.limit) ||
    !isRevision(raw.latestRevision)
  ) {
    return null;
  }
  const added: HistoryPushResult[] = [];
  for (const item of raw.added) {
    if (!isRecord(item) || !isText(item.eventId) || !isTime(item.playedAt)) {
      return null;
    }
    const { eventId, playedAt, status } = item;
    if (status !== "stored" && status !== "removed" && status !== "refused") {
      return null;
    }
    added.push({ eventId, playedAt, status });
  }
  return { added, limit: raw.limit, latestRevision: raw.latestRevision };
}

/** Validates a pull answer; null when it is not one. */
export function decodeHistoryPull(raw: unknown): HistoryPullResponse | null {
  if (
    !isRecord(raw) ||
    !Array.isArray(raw.entries) ||
    !Array.isArray(raw.eventIds) ||
    !raw.eventIds.every(isText) ||
    !isTime(raw.limit) ||
    !isRevision(raw.latestRevision)
  ) {
    return null;
  }
  const entries: HistoryPullResponse["entries"] = [];
  for (const item of raw.entries) {
    if (!isRecord(item) || !isText(item.eventId) || !isTime(item.playedAt)) {
      return null;
    }
    const song = historySong(item.song);
    // A newer client may send what this one cannot read.
    if (song)
      entries.push({ eventId: item.eventId, playedAt: item.playedAt, song });
  }
  return {
    entries,
    eventIds: raw.eventIds,
    limit: raw.limit,
    latestRevision: raw.latestRevision,
  };
}

const MAX_TEXT = 300;
const MAX_ID = 1024;
const MAX_ARTISTS = 8;
const LONE_SURROGATES = /\p{Surrogate}/gu;

/** Shortened, and without the half characters that servers reject. */
function text(value: unknown): string {
  return typeof value === "string"
    ? value.slice(0, MAX_TEXT).replace(LONE_SURROGATES, "")
    : "";
}

function identifier(value: unknown): string | null {
  return typeof value === "string" && value && value.length <= MAX_ID
    ? value
    : null;
}

function arrange<Song extends { id: string }>(
  entries: HistoryEntry<Song>[],
  limit: number,
): HistoryEntry<Song>[] {
  // The sort is stable: of the same time, the one added last comes first.
  return [...entries].sort((a, b) => b.playedAt - a.playedAt).slice(0, limit);
}

function clampLimit(limit: number): number {
  return Number.isFinite(limit)
    ? Math.min(HISTORY_MAX_ENTRIES, Math.max(1, Math.round(limit)))
    : HISTORY_DEFAULT_LIMIT;
}

function isRecord(value: unknown): value is Record<string, unknown> {
  return typeof value === "object" && value !== null && !Array.isArray(value);
}

function isText(value: unknown): value is string {
  return typeof value === "string" && value !== "";
}

function isRevision(value: unknown): value is number {
  return typeof value === "number" && Number.isSafeInteger(value) && value >= 0;
}

function isTime(value: unknown): value is number {
  return typeof value === "number" && Number.isSafeInteger(value) && value > 0;
}
