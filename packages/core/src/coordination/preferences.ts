// Account preferences synced through a coordination server.
//
// A coordination server that negotiates `CoordinationCapability.PREFERENCES`
// keeps, per account, a map of `(namespace, key) -> JSON value`. Each entry
// is last-writer-wins by `(updatedAt, operationId)`; a `null` value removes
// the key and stays on the server as a tombstone, so a removal reaches every
// device. Servers without the capability (older versions) leave the feature
// local: edits stay pending in the device's document and are pushed, then
// merged, the first time a server that supports it is reached.
//
// Everything here is pure and browser-safe: Web and Electron drive it from
// `CoordinationManager`, native hosts through the core's Coordination domain.

export const PREFERENCES_PATH = "/v1/preferences";

/** Entries a pull asks for at a time; the server caps it at 1000. */
export const PREFERENCE_PULL_LIMIT = 500;

/** Operations one push may carry; the server rejects larger batches. */
export const PREFERENCE_PUSH_LIMIT = 1000;

/**
 * Albums whose songs keep their own track covers while "Always use album
 * covers" is on. Key: album id; value: `true` (null once removed).
 */
export const ALBUM_TRACK_COVERS_NAMESPACE = "albumTrackCovers";

/**
 * Songs and albums left out of shuffled queues. Key: `song:<id>` or
 * `album:<id>` (`shuffleExclusionKey`); value: `true` (null once removed).
 * Whether playlists honour them stays a per-device setting.
 */
export const SHUFFLE_EXCLUSIONS_NAMESPACE = "shuffleExclusions";

/** One entry as the server holds it. A `null` value is a tombstone. */
export interface PreferenceEntryWire {
  namespace: string;
  key: string;
  value: unknown;
  /** Milliseconds since the Unix epoch, as the writer saw it. */
  updatedAt: number;
  operationId: string;
  revision: number;
}

/** `GET /v1/preferences?namespace=&after_revision=&limit=` */
export interface PreferencePullResponse {
  entries: PreferenceEntryWire[];
  /** The account's latest revision across every namespace. */
  latestRevision: number;
  hasMore: boolean;
}

export interface PreferenceOperation {
  operationId: string;
  namespace: string;
  key: string;
  /** Any JSON value; `null` removes the key. */
  value: unknown;
  updatedAt: number;
}

/** `POST /v1/preferences` body. */
export interface PreferencePushRequest {
  operations: PreferenceOperation[];
}

export interface PreferencePushResult {
  operationId: string;
  accepted: boolean;
  /** `stale`: a later write won; `limit_exceeded`: the account is full. */
  error: "stale" | "limit_exceeded" | null;
  /** The entry the server now holds for the key, if any. */
  entry: PreferenceEntryWire | null;
}

export interface PreferencePushResponse {
  results: PreferencePushResult[];
  latestRevision: number;
}

/** Server -> client WebSocket notice after another device wrote. */
export interface PreferencesChangedMessage {
  type: "preferences_changed";
  latestRevision: number;
  namespaces: string[];
}

export interface LocalPreference {
  value: unknown;
  updatedAt: number;
  operationId: string;
  /** Not yet accepted by the server this document syncs with. */
  pending: boolean;
}

/** One namespace of one account on one device. */
export interface PreferenceDocument {
  version: 1;
  /**
   * The coordination server and account the cursor belongs to
   * (`preferenceSyncScope`); null before the first sync.
   */
  scope: string | null;
  /** The last revision pulled from that server. */
  cursor: number;
  entries: Record<string, LocalPreference>;
}

export function emptyPreferenceDocument(): PreferenceDocument {
  return { version: 1, scope: null, cursor: 0, entries: {} };
}

/** Reads a persisted document, dropping anything malformed. */
export function parsePreferenceDocument(raw: unknown): PreferenceDocument {
  if (!isRecord(raw) || raw.version !== 1) return emptyPreferenceDocument();
  const entries: Record<string, LocalPreference> = {};
  if (isRecord(raw.entries)) {
    for (const [key, entry] of Object.entries(raw.entries)) {
      if (
        key &&
        isRecord(entry) &&
        isTimestamp(entry.updatedAt) &&
        typeof entry.operationId === "string" &&
        entry.operationId
      ) {
        entries[key] = {
          value: entry.value ?? null,
          updatedAt: entry.updatedAt,
          operationId: entry.operationId,
          pending: entry.pending === true,
        };
      }
    }
  }
  return {
    version: 1,
    scope: typeof raw.scope === "string" ? raw.scope : null,
    cursor: isRevision(raw.cursor) ? raw.cursor : 0,
    entries,
  };
}

/** Identifies the server-side copy a document's cursor refers to. */
export function preferenceSyncScope(
  coordinationServerUrl: string,
  accountId: string,
): string {
  return JSON.stringify([coordinationServerUrl, accountId]);
}

/**
 * Records a local edit. `value` null removes the key. Setting the value the
 * key already has changes nothing.
 */
export function setPreference(
  doc: PreferenceDocument,
  key: string,
  value: unknown,
  stamp: { now: number; operationId: string },
): PreferenceDocument {
  const current = doc.entries[key];
  const next = value ?? null;
  if (sameJson(current?.value ?? null, next)) return doc;
  // Keep the order total even if the clock went backwards.
  const updatedAt = Math.max(stamp.now, (current?.updatedAt ?? 0) + 1);
  return {
    ...doc,
    entries: {
      ...doc.entries,
      [key]: {
        value: next,
        updatedAt,
        operationId: stamp.operationId,
        pending: true,
      },
    },
  };
}

/** Keys whose value is set (not removed), sorted. */
export function preferenceKeys(
  doc: PreferenceDocument,
  matches: (value: unknown) => boolean = (value) => value !== null,
): string[] {
  return Object.entries(doc.entries)
    .filter(([, entry]) => matches(entry.value))
    .map(([key]) => key)
    .sort();
}

/**
 * The `SHUFFLE_EXCLUSIONS_NAMESPACE` key of a song or album. The kind is part
 * of the key because some servers reuse numeric ids across songs and albums.
 */
export function shuffleExclusionKey(
  kind: "song" | "album",
  id: string,
): string {
  return `${kind}:${id}`;
}

/** The songs and albums a shuffle-exclusions document marks, sorted. */
export function shuffleExclusionsOf(document: PreferenceDocument): {
  songIds: string[];
  albumIds: string[];
} {
  const songIds: string[] = [];
  const albumIds: string[] = [];
  for (const key of preferenceKeys(document, (value) => value === true)) {
    const separator = key.indexOf(":");
    const id = key.slice(separator + 1);
    if (separator < 1 || !id) continue;
    const kind = key.slice(0, separator);
    if (kind === "song") songIds.push(id);
    else if (kind === "album") albumIds.push(id);
  }
  return { songIds, albumIds };
}

/** Edits the server has not accepted yet, oldest first. */
export function pendingPreferenceOperations(
  doc: PreferenceDocument,
  namespace: string,
  limit = PREFERENCE_PUSH_LIMIT,
): PreferenceOperation[] {
  return Object.entries(doc.entries)
    .filter(([, entry]) => entry.pending)
    .sort(([, a], [, b]) => compareStamps(a, b))
    .slice(0, limit)
    .map(([key, entry]) => ({
      operationId: entry.operationId,
      namespace,
      key,
      value: entry.value,
      updatedAt: entry.updatedAt,
    }));
}

/**
 * Applies a push answer. An accepted edit stops being pending unless the
 * key was edited again meanwhile; a stale one adopts the server's entry.
 */
export function applyPreferencePush(
  doc: PreferenceDocument,
  namespace: string,
  operations: readonly PreferenceOperation[],
  response: PreferencePushResponse,
): PreferenceDocument {
  const keys = new Map(operations.map((op) => [op.operationId, op.key]));
  const entries = { ...doc.entries };
  for (const result of response.results) {
    const key = keys.get(result.operationId);
    if (key === undefined) continue;
    const local = entries[key];
    const entry =
      result.entry?.namespace === namespace && result.entry.key === key
        ? result.entry
        : null;
    if (result.accepted || result.error === "stale") {
      if (entry && (!local || !winsOver(local, entry))) {
        entries[key] = fromWire(entry);
      } else if (local?.operationId === result.operationId) {
        // Accepted, or stale without an entry to adopt: stop retrying it.
        entries[key] = { ...local, pending: false };
      }
    } else if (local?.operationId === result.operationId) {
      // limit_exceeded: keep it on this device, but stop retrying it.
      entries[key] = { ...local, pending: false };
    }
  }
  return { ...doc, entries };
}

/**
 * Applies one pulled page. Local pending edits that are newer than the
 * server's entry survive and are pushed later.
 */
export function applyPreferencePull(
  doc: PreferenceDocument,
  namespace: string,
  response: PreferencePullResponse,
): PreferenceDocument {
  const entries = { ...doc.entries };
  let cursor = doc.cursor;
  for (const entry of response.entries) {
    cursor = Math.max(cursor, entry.revision);
    if (entry.namespace !== namespace || !entry.key) continue;
    const local = entries[entry.key];
    if (local?.pending && winsOver(local, entry)) continue;
    entries[entry.key] = fromWire(entry);
  }
  if (!response.hasMore) cursor = Math.max(cursor, response.latestRevision);
  return { ...doc, cursor, entries };
}

/**
 * Points the document at a server/account. A new scope restarts the cursor
 * and marks every local entry pending, so this device's set is merged into
 * the server's instead of being replaced by it.
 */
export function rebasePreferenceDocument(
  doc: PreferenceDocument,
  scope: string,
): PreferenceDocument {
  if (doc.scope === scope) return doc;
  const entries: Record<string, LocalPreference> = {};
  for (const [key, entry] of Object.entries(doc.entries)) {
    entries[key] = { ...entry, pending: true };
  }
  return { version: 1, scope, cursor: 0, entries };
}

export function hasPendingPreferences(doc: PreferenceDocument): boolean {
  return Object.values(doc.entries).some((entry) => entry.pending);
}

/** A `preferences_changed` notice this document has not caught up with. */
export function preferencesChangeConcerns(
  doc: PreferenceDocument,
  namespace: string,
  message: { latestRevision?: unknown; namespaces?: unknown },
): boolean {
  const namespaces = Array.isArray(message.namespaces)
    ? message.namespaces
    : null;
  if (namespaces && !namespaces.includes(namespace)) return false;
  return !isRevision(message.latestRevision)
    ? true
    : message.latestRevision > doc.cursor;
}

export function preferencesPullPath(
  namespace: string,
  afterRevision: number,
  limit = PREFERENCE_PULL_LIMIT,
): string {
  return (
    `${PREFERENCES_PATH}?namespace=${encodeURIComponent(namespace)}` +
    `&after_revision=${afterRevision}&limit=${limit}`
  );
}

/**
 * True when an HTTP failure means the server predates preference sync:
 * an unknown route (404) or method (405).
 */
export function isPreferenceSyncUnsupported(status: number | undefined) {
  return status === 404 || status === 405;
}

/** Validates a pull answer; null when it is not one. */
export function decodePreferencePull(
  raw: unknown,
): PreferencePullResponse | null {
  if (
    !isRecord(raw) ||
    !Array.isArray(raw.entries) ||
    !isRevision(raw.latestRevision)
  ) {
    return null;
  }
  const entries = raw.entries.map(decodeEntry);
  if (entries.some((entry) => entry === null)) return null;
  return {
    entries: entries as PreferenceEntryWire[],
    latestRevision: raw.latestRevision,
    hasMore: raw.hasMore === true,
  };
}

/** Validates a push answer; null when it is not one. */
export function decodePreferencePush(
  raw: unknown,
): PreferencePushResponse | null {
  if (
    !isRecord(raw) ||
    !Array.isArray(raw.results) ||
    !isRevision(raw.latestRevision)
  ) {
    return null;
  }
  const results: PreferencePushResult[] = [];
  for (const item of raw.results) {
    if (!isRecord(item) || typeof item.operationId !== "string") return null;
    const entry = item.entry == null ? null : decodeEntry(item.entry);
    if (item.entry != null && entry === null) return null;
    results.push({
      operationId: item.operationId,
      accepted: item.accepted === true,
      error:
        item.error === "stale" || item.error === "limit_exceeded"
          ? item.error
          : null,
      entry,
    });
  }
  return { results, latestRevision: raw.latestRevision };
}

function decodeEntry(raw: unknown): PreferenceEntryWire | null {
  if (
    !isRecord(raw) ||
    typeof raw.namespace !== "string" ||
    typeof raw.key !== "string" ||
    !isTimestamp(raw.updatedAt) ||
    typeof raw.operationId !== "string" ||
    !isRevision(raw.revision)
  ) {
    return null;
  }
  return {
    namespace: raw.namespace,
    key: raw.key,
    value: raw.value ?? null,
    updatedAt: raw.updatedAt,
    operationId: raw.operationId,
    revision: raw.revision,
  };
}

function fromWire(entry: PreferenceEntryWire): LocalPreference {
  return {
    value: entry.value ?? null,
    updatedAt: entry.updatedAt,
    operationId: entry.operationId,
    pending: false,
  };
}

type Stamp = { updatedAt: number; operationId: string };

/** The servers' order: later `updatedAt`, then the greater operation id. */
function compareStamps(a: Stamp, b: Stamp): number {
  if (a.updatedAt !== b.updatedAt) return a.updatedAt - b.updatedAt;
  if (a.operationId === b.operationId) return 0;
  return a.operationId < b.operationId ? -1 : 1;
}

function winsOver(a: Stamp, b: Stamp): boolean {
  return compareStamps(a, b) > 0;
}

function sameJson(a: unknown, b: unknown): boolean {
  return JSON.stringify(a) === JSON.stringify(b);
}

function isRecord(value: unknown): value is Record<string, unknown> {
  return typeof value === "object" && value !== null && !Array.isArray(value);
}

function isRevision(value: unknown): value is number {
  return typeof value === "number" && Number.isSafeInteger(value) && value >= 0;
}

function isTimestamp(value: unknown): value is number {
  return typeof value === "number" && Number.isSafeInteger(value) && value > 0;
}
