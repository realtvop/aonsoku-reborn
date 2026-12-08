import type {
  PreferenceEntry,
  PreferenceOperationInput,
  PreferencePullResponse,
  PreferencePushResponse,
  PreferencePushResult,
} from "./protocol";
import { fail, integer, object } from "./security";
import type { Meta, Store } from "./store";

// Account preferences: per account, (namespace, key) -> JSON value, last
// writer wins by (updatedAt, operationId). A null value is a tombstone. Rows
// and tombstones never expire, so this prefix stays out of the alarm sweeps;
// DELETE /v1/account clears them with everything else. One revision counter
// (meta.preferenceRevision) is shared by every namespace.

const PREFIX = "preference:";
const MAX_OPERATIONS = 1000;
const MAX_ROWS = 10000;
const MAX_KEY_BYTES = 256;
const MAX_VALUE_BYTES = 4096;
/** Writer clocks may run at most this far ahead of the server's. */
const MAX_FUTURE_MS = 300_000;
const DEFAULT_PULL_LIMIT = 500;
const MAX_PULL_LIMIT = 1000;
const OPERATION_ID = /^[A-Za-z0-9_-]{1,128}$/;
const NAMESPACE = /^[A-Za-z0-9][A-Za-z0-9._-]{0,63}$/;
const encoder = new TextEncoder();

function invalid(reason: string): never {
  fail("bad_message", reason);
}

// Namespaces cannot contain ":" and encoded keys are ASCII, so record keys
// are unambiguous and sort inside their namespace's prefix range.
function recordKey(namespace: string, key: string) {
  return `${PREFIX}${namespace}:${encodeURIComponent(key)}`;
}

// Lone UTF-16 surrogates have no UTF-8 form, and native clients reject them.
function wellFormed(text: string) {
  try {
    encodeURIComponent(text);
    return true;
  } catch {
    return false;
  }
}
function wellFormedJson(value: unknown): boolean {
  if (typeof value === "string") return wellFormed(value);
  if (Array.isArray(value)) return value.every(wellFormedJson);
  if (value !== null && typeof value === "object")
    return Object.entries(value).every(
      ([key, item]) => wellFormed(key) && wellFormedJson(item),
    );
  return true;
}

function namespaceInput(value: unknown): string {
  if (typeof value !== "string" || !NAMESPACE.test(value))
    invalid("invalid preference namespace");
  return value;
}

function operationInput(value: unknown): Required<PreferenceOperationInput> {
  const op = object(value);
  if (typeof op.operationId !== "string" || !OPERATION_ID.test(op.operationId))
    invalid("invalid preference operation ID");
  const namespace = namespaceInput(op.namespace);
  if (
    typeof op.key !== "string" ||
    !op.key ||
    !wellFormed(op.key) ||
    encoder.encode(op.key).byteLength > MAX_KEY_BYTES
  )
    invalid("invalid preference key");
  const updatedAt = integer(op.updatedAt, 1);
  let serialized: string;
  try {
    serialized = JSON.stringify(op.value ?? null);
  } catch {
    invalid("invalid preference value");
  }
  // The size bound also bounds the nesting the recursive check walks.
  if (encoder.encode(serialized).byteLength > MAX_VALUE_BYTES)
    invalid("preference value too large");
  // Store what the compact serialization says, so replies match later pulls.
  const json: unknown = JSON.parse(serialized);
  if (!wellFormedJson(json)) invalid("invalid preference value");
  return {
    operationId: op.operationId,
    namespace,
    key: op.key,
    value: json,
    updatedAt,
  };
}

/** Validates a whole push; any invalid operation rejects the request. */
export function preferenceOperations(
  value: unknown,
): Required<PreferenceOperationInput>[] {
  if (!Array.isArray(value) || value.length > MAX_OPERATIONS)
    invalid("invalid operations list");
  return value.map(operationInput);
}

/** Applies a validated push in order inside one transaction. */
export function applyPreferences(
  store: Store,
  operations: Required<PreferenceOperationInput>[],
): PreferencePushResponse & { namespaces: string[] } {
  return store.transaction(() => {
    const meta = store.get<Meta>("meta");
    if (!meta) fail("not_found", "account not found", 404);
    const latest = Date.now() + MAX_FUTURE_MS;
    let revision = meta.preferenceRevision ?? 0;
    let rows = store.count(PREFIX);
    const written = new Set<string>();
    const results = operations.map((op): PreferencePushResult => {
      const key = recordKey(op.namespace, op.key);
      const stored = store.get<PreferenceEntry>(key);
      const reply = (
        accepted: boolean,
        error: PreferencePushResult["error"],
        entry: PreferenceEntry | null,
      ): PreferencePushResult => ({
        operationId: op.operationId,
        accepted,
        error,
        entry,
      });
      const updatedAt = Math.min(op.updatedAt, latest);
      if (stored) {
        // A retried operation replays what it wrote.
        if (stored.operationId === op.operationId)
          return reply(true, null, stored);
        const newer =
          updatedAt > stored.updatedAt ||
          (updatedAt === stored.updatedAt &&
            op.operationId > stored.operationId);
        if (!newer) return reply(false, "stale", stored);
      } else {
        if (rows >= MAX_ROWS) return reply(false, "limit_exceeded", null);
        rows++;
      }
      const entry: PreferenceEntry = {
        namespace: op.namespace,
        key: op.key,
        value: op.value,
        updatedAt,
        operationId: op.operationId,
        revision: ++revision,
      };
      store.set(key, entry);
      written.add(op.namespace);
      return reply(true, null, entry);
    });
    if (written.size) {
      meta.preferenceRevision = revision;
      store.set("meta", meta);
    }
    return { results, latestRevision: revision, namespaces: [...written] };
  });
}

/** `GET /v1/preferences?namespace=&after_revision=&limit=` */
export function pullPreferences(
  store: Store,
  meta: Meta,
  params: URLSearchParams,
): PreferencePullResponse {
  const namespace = params.get("namespace");
  const prefix =
    namespace === null ? PREFIX : `${PREFIX}${namespaceInput(namespace)}:`;
  const after = integer(Number(params.get("after_revision") ?? 0));
  const limit = Math.min(
    MAX_PULL_LIMIT,
    Math.max(
      1,
      integer(
        Number(params.get("limit") ?? DEFAULT_PULL_LIMIT),
        Number.MIN_SAFE_INTEGER,
      ),
    ),
  );
  const rows = store.afterRevision<PreferenceEntry>(prefix, after, limit + 1);
  return {
    entries: rows.slice(0, limit),
    latestRevision: meta.preferenceRevision ?? 0,
    hasMore: rows.length > limit,
  };
}
