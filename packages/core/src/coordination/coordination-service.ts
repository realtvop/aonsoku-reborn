import {
  Clock,
  Context,
  Deferred,
  Duration,
  Effect,
  Fiber,
  Layer,
  Option,
  PubSub,
  Schedule,
  Schema,
  Scope,
  Semaphore,
  Stream,
  SubscriptionRef,
} from "effect";
import { HostHttp, HostSecureStorage, HostWebSocket } from "../host/index.ts";
import { CoreSqlClient } from "../library/sql-client.ts";
import { SessionScope } from "../session/session-scope.ts";
import { SUBSONIC_SALT, type SubsonicCredentials } from "../subsonic/auth.ts";
import { hex } from "../subsonic/md5.ts";
import {
  COORDINATION_PROTOCOL_VERSION,
  CoordinationCapability,
  CoordinationDevice,
  CoordinationError,
  CoordinationErrorCode,
  type CoordinationEvent,
  type CoordinationHistory,
  type CoordinationHistoryEntry,
  type CoordinationHistoryImport,
  type CoordinationHistorySong,
  CoordinationProjection,
  type CoordinationShuffleExclusionKind,
  type CoordinationShuffleExclusions,
  type CoordinationState,
  decodeRemoteCommand,
  encodeRemoteCommand,
  PlaybackSnapshot,
  type RemoteCommand,
} from "./models.ts";
import {
  ALBUM_TRACK_COVERS_KEY,
  readHistoryDocument,
  readPreferenceDocument,
  SHUFFLE_EXCLUSIONS_KEY,
  type StoredSong,
  storedSong,
  writeHistoryDocument,
  writePreferenceDocument,
} from "./preference-store.ts";
import {
  ALBUM_TRACK_COVERS_NAMESPACE,
  addHistory,
  applyHistoryPull,
  applyHistoryPush,
  applyPreferencePull,
  applyPreferencePush,
  clearHistory,
  coordinationTicketUrl,
  coordinationWebSocketUrl,
  decodeHistoryPull,
  decodeHistoryPush,
  decodePreferencePull,
  decodePreferencePush,
  emptyHistoryDocument,
  HISTORY_PATH,
  type HistoryDocument,
  type HistoryEntry,
  type HistorySong,
  hasPendingPreferences,
  historyChangeConcerns,
  historyPullPath,
  importHistory,
  isPreferenceSyncUnsupported,
  limitHistory,
  normalizeCoordinationUrl,
  PREFERENCES_PATH,
  type PreferenceDocument,
  pendingHistoryPush,
  pendingPreferenceOperations,
  preferenceKeys,
  preferenceSyncScope,
  preferencesChangeConcerns,
  preferencesPullPath,
  rebaseHistory,
  rebasePreferenceDocument,
  removeHistory,
  replaceHistorySongs,
  SHUFFLE_EXCLUSIONS_NAMESPACE,
  setPreference,
  shuffleExclusionKey,
  shuffleExclusionsOf,
} from "./shared.ts";

export const CoordinationConnectInput = Schema.Struct({
  serverUrl: Schema.String,
  identityUrl: Schema.optional(Schema.String),
  deviceName: Schema.String,
  platform: Schema.String,
  clientVersion: Schema.optional(Schema.String),
  capabilities: Schema.optional(Schema.Int),
});
export type CoordinationConnectInput = typeof CoordinationConnectInput.Type;

const defaultCapabilities =
  CoordinationCapability.HISTORY |
  CoordinationCapability.OBSERVE |
  CoordinationCapability.CONTROL |
  CoordinationCapability.HANDOFF |
  CoordinationCapability.PREFERENCES |
  CoordinationCapability.HISTORY_SYNC;

/**
 * What `hello` asks for. Hosts may restore inputs saved before preference
 * and history sync existed, so the core always adds them; only
 * `welcome.negotiated` says whether the server supports them.
 */
function helloCapabilities(config: CoordinationConnectInput) {
  return (
    (config.capabilities ?? defaultCapabilities) |
    CoordinationCapability.PREFERENCES |
    CoordinationCapability.HISTORY_SYNC
  );
}

/** Server keys are 1..256 UTF-8 bytes. */
function validPreferenceKey(key: string) {
  return key.length > 0 && new TextEncoder().encode(key).length <= 256;
}

function sameIds(left: readonly string[], right: readonly string[]) {
  return left.length === right.length && left.every((id, i) => id === right[i]);
}

/** A song another device played: its fields, without the empty ones. */
function receivedSong({ artists, ...song }: HistorySong): StoredSong {
  const present = <T extends object>(value: T) =>
    Object.fromEntries(
      Object.entries(value).filter(([, field]) => field !== null),
    );
  return {
    ...present(song),
    id: song.id,
    duration: Math.round(song.duration),
    artists: artists.map(present),
  } as StoredSong;
}

function parseSong(json: string): StoredSong | null {
  try {
    return storedSong(JSON.parse(json));
  } catch {
    return null;
  }
}

function albumTrackCoverIds(document: PreferenceDocument) {
  return preferenceKeys(document, (value) => value === true);
}
const snapshotInterval = 1000;
const handoffTimeout = 15_000;
const backoff = Schedule.exponential("1 second").pipe(
  Schedule.modifyDelay(({ duration }) =>
    Effect.succeed(Duration.min(duration, Duration.seconds(30))),
  ),
);

const TokenPair = Schema.Struct({
  accessToken: Schema.String,
  refreshToken: Schema.String,
  expiresIn: Schema.Int,
});
const RegisterResponse = Schema.Struct({
  ...TokenPair.fields,
  deviceId: Schema.String,
  accountId: Schema.String,
});
const Registration = Schema.Struct({
  deviceId: Schema.String,
  accountId: Schema.String,
  accessToken: Schema.String,
  refreshToken: Schema.String,
  expiresAt: Schema.Finite,
});
type Registration = typeof Registration.Type;

const Challenge = Schema.Struct({ challengeId: Schema.String });
const Ticket = Schema.Struct({ ticket: Schema.String });
const ErrorResponse = Schema.Struct({ code: CoordinationErrorCode });

const optionalId = Schema.optional(Schema.NullOr(Schema.String));
const routing = {
  version: Schema.Int,
  messageId: Schema.String,
  sourceDeviceId: optionalId,
  sessionId: optionalId,
  seq: Schema.optional(Schema.NullOr(Schema.Int)),
  serverTime: Schema.optional(Schema.NullOr(Schema.Int)),
};
const Candidate = Schema.Struct({
  ...routing,
  type: Schema.Literal("handoff_candidate"),
  transactionId: Schema.String,
  snapshot: PlaybackSnapshot,
  generation: Schema.Int,
  snapshotRevision: Schema.Int,
  deadline: Schema.Int,
});
type Candidate = typeof Candidate.Type;

const Message = Schema.Union([
  Schema.Struct({
    ...routing,
    type: Schema.Literal("welcome"),
    serverProtocolVersion: Schema.Int,
    deviceId: Schema.String,
    negotiated: Schema.optional(Schema.NullOr(Schema.Int)),
  }),
  Schema.Struct({
    ...routing,
    type: Schema.Literal("preferences_changed"),
    latestRevision: Schema.optional(Schema.Unknown),
    namespaces: Schema.optional(Schema.Unknown),
  }),
  Schema.Struct({
    ...routing,
    type: Schema.Literal("history_changed"),
    latestRevision: Schema.optional(Schema.Unknown),
  }),
  Schema.Struct({
    ...routing,
    type: Schema.Literal("devices_changed"),
    devices: Schema.Array(CoordinationDevice),
  }),
  Schema.Struct({
    ...routing,
    ...CoordinationProjection.fields,
    type: Schema.Literal("snapshot_projection"),
  }),
  Schema.Struct({
    ...routing,
    type: Schema.Literal("snapshot_withdrawn"),
    deviceId: Schema.String,
  }),
  Schema.Struct({
    ...routing,
    type: Schema.Literal("command"),
    expectedGeneration: Schema.Int,
    command: Schema.Unknown,
  }),
  Schema.Struct({
    ...routing,
    type: Schema.Literal("command_ack"),
    result: Schema.Struct({
      status: Schema.Literals(["ok", "error"]),
      code: Schema.optional(Schema.String),
    }),
  }),
  Schema.Struct({
    ...routing,
    type: Schema.Literal("session_superseded"),
    supersededGeneration: Schema.Int,
    transferredToDevice: optionalId,
  }),
  Candidate,
  Schema.Struct({
    ...routing,
    type: Schema.Literal("handoff_relinquish_pending"),
    transactionId: Schema.String,
    deadline: Schema.Int,
  }),
  Schema.Struct({
    ...routing,
    type: Schema.Literal("handoff_relinquished"),
    transactionId: Schema.String,
    newGeneration: Schema.Int,
    transferredToDevice: Schema.String,
  }),
  Schema.Struct({
    ...routing,
    type: Schema.Literal("prepare_relinquish"),
    transactionId: Schema.String,
    expectedGeneration: Schema.optional(Schema.NullOr(Schema.Int)),
    expectedSnapshotRevision: Schema.Int,
    deadline: Schema.Int,
  }),
  Schema.Struct({
    ...routing,
    type: Schema.Literal("handoff_committed"),
    transactionId: Schema.String,
    newGeneration: Schema.Int,
    snapshot: PlaybackSnapshot,
  }),
  Schema.Struct({
    ...routing,
    type: Schema.Literal("handoff_failed"),
    transactionId: Schema.String,
    code: CoordinationErrorCode,
  }),
  Schema.Struct({
    ...routing,
    type: Schema.Literal("error"),
    requestId: optionalId,
    code: CoordinationErrorCode,
  }),
]);

interface PendingHandoff {
  readonly role: "source" | "target";
  readonly sourceDeviceId: string | null;
  readonly completed: Deferred.Deferred<void>;
  deadlineMs: number;
  deadlineTimer?: object;
  transactionId: string | null;
  requestId?: string;
  awaitingOutcome?: boolean;
  autoplay?: boolean;
  relinquishedSnapshot?: PlaybackSnapshot;
  candidate?: Candidate;
  rollbackSnapshot: PlaybackSnapshot | null;
}

const initialState: CoordinationState = {
  connectionState: "disconnected",
  deviceId: null,
  accountId: null,
  devices: [],
  deviceSnapshots: {},
  localSnapshot: null,
  generation: 1,
  snapshotRevision: 0,
  handoffPhase: null,
  lastError: null,
};

function decode<S extends Schema.ConstraintDecoder<unknown>>(
  schema: S,
  body: string,
): S["Type"] | undefined {
  return Option.getOrUndefined(
    Schema.decodeUnknownOption(Schema.fromJsonString(schema))(body),
  );
}

function failure(code: CoordinationErrorCode) {
  return new CoordinationError({ code });
}

function storageResult<A>(effect: Effect.Effect<A, unknown>) {
  return Effect.mapError(effect, () => failure("storage"));
}

function transportResult<A>(effect: Effect.Effect<A, unknown>) {
  return Effect.mapError(effect, () => failure("transport"));
}

function messageId() {
  const bytes = crypto.getRandomValues(new Uint8Array(16));
  bytes[6] = (bytes[6] & 15) | 64;
  bytes[8] = (bytes[8] & 63) | 128;
  const id = hex(bytes);
  return `${id.slice(0, 8)}-${id.slice(8, 12)}-${id.slice(12, 16)}-${id.slice(16, 20)}-${id.slice(20)}`;
}

type SetEpisodeOwnership = (
  scope: Scope.Scope, snapshot: PlaybackSnapshot,
  ownership: "local" | "relinquishing" | "transferred",
) => Effect.Effect<PlaybackSnapshot, unknown>;

function makeAccountCoordination(
  credentials: SubsonicCredentials,
  accountScope: Scope.Scope,
  http: HostHttp["Service"],
  ws: HostWebSocket["Service"],
  secure: HostSecureStorage["Service"],
  sql: CoreSqlClient["Service"],
  setEpisodeOwnership: SetEpisodeOwnership,
) {
  return Effect.gen(function* () {
    const state = yield* SubscriptionRef.make(initialState);
    const events = yield* PubSub.sliding<CoordinationEvent>(256);
    const closed = yield* Deferred.make<void>();
    const lifecycle = yield* Semaphore.make(1);
    const mutations = yield* Semaphore.make(1);
    const tokens = yield* Semaphore.make(1);
    const current = () => SubscriptionRef.getUnsafe(state);
    const update = (patch: Partial<CoordinationState>) =>
      SubscriptionRef.update(state, (previous) => ({ ...previous, ...patch }));
    const emit = (event: CoordinationEvent) => PubSub.publish(events, event);

    let worker: Fiber.Fiber<void> | undefined;
    let endpoint: string | undefined;
    let activeConfig: CoordinationConnectInput | undefined;
    const registrationKey = (config: CoordinationConnectInput) => {
      const { primaryServerUrl, username } = credentials.account;
      const identity = config.identityUrl ?? primaryServerUrl;
      const scope = identity === primaryServerUrl ? [config.serverUrl, primaryServerUrl, username]
        : [config.serverUrl, primaryServerUrl, username, identity];
      return `coordination.registration.v1:${JSON.stringify(scope)}`;
    };
    let connection: string | undefined;
    let ready = false;
    let lastSeq = 0;
    let snapshotDirty = false;
    let snapshotWithdrawn = false;
    let withdrawalId: string | undefined;
    let withdrawalSent = false;
    let lastPublishedAt = -Infinity;
    let handoff: PendingHandoff | undefined;
    const pendingCommands = new Set<string>();
    type CommandResult =
      | { status: "ok" }
      | { status: "error"; code: CoordinationErrorCode; reason: string };
    const commandResults = new Map<string, CommandResult>();

    function acknowledge(id: string, result: CommandResult) {
      if (commandResults.size >= 256) {
        const oldest = commandResults.keys().next();
        if (!oldest.done) commandResults.delete(oldest.value);
      }
      commandResults.set(id, result);
      return send("command_ack", { result }, id).pipe(Effect.ignore);
    }
    const superseded = new Set<string>();
    const commandReplies = new Map<
      string,
      Deferred.Deferred<void, CoordinationError>
    >();

    yield* Scope.addFinalizer(
      accountScope,
      Deferred.succeed(closed, undefined),
    );

    function post<S extends Schema.ConstraintDecoder<unknown>>(
      server: string,
      path: string,
      body: object | null,
      schema: S,
      accessToken?: string,
      method = "POST",
      onUnauthorized?: () => void,
      onStatus?: (status: number) => void,
    ) {
      return Effect.gen(function* () {
        const result = yield* transportResult(
          http.httpRequest({
            url: server + path,
            method,
            idempotent: method === "GET",
            headers: {
              "Content-Type": "application/json",
              ...(accessToken
                ? { Authorization: `Bearer ${accessToken}` }
                : {}),
            },
            body: body === null ? null : JSON.stringify(body),
            timeoutMs: 10_000,
          }),
        );
        if (result.status < 200 || result.status >= 300) {
          onStatus?.(result.status);
          const code = decode(ErrorResponse, result.body)?.code;
          if (result.status === 401 && code !== "device_revoked") onUnauthorized?.();
          return yield* failure(
            code === "device_revoked"
              ? code
              : result.status === 401
                ? "authentication_failed"
                : (code ?? "internal"),
          );
        }
        const decoded = decode(schema, result.body || "{}");
        return decoded === undefined ? yield* failure("bad_message") : decoded;
      });
    }

    function withExpiry(
      identity: Pick<Registration, "deviceId" | "accountId">,
      tokens: typeof TokenPair.Type,
    ) {
      return Effect.map(
        Clock.currentTimeMillis,
        (now): Registration => ({
          deviceId: identity.deviceId,
          accountId: identity.accountId,
          accessToken: tokens.accessToken,
          refreshToken: tokens.refreshToken,
          expiresAt: now + tokens.expiresIn * 1000,
        }),
      );
    }

    function register(config: CoordinationConnectInput, key: string) {
      return Effect.gen(function* () {
        const { account, authType, secret } = credentials;
        const identity = {
          identityUrl: config.identityUrl ?? account.primaryServerUrl,
          username: account.username,
        };
        const { challengeId } = yield* post(
          config.serverUrl,
          "/v1/auth/challenge",
          identity,
          Challenge,
        );
        const response = yield* post(
          config.serverUrl,
          "/v1/auth/register",
          {
            ...identity,
            challengeId,
            authMode: authType,
            ...(authType === "token"
              ? { token: secret, salt: SUBSONIC_SALT }
              : { password: secret }),
            deviceName: config.deviceName,
            platform: config.platform,
            clientVersion: config.clientVersion,
            capabilities: config.capabilities ?? defaultCapabilities,
          },
          RegisterResponse,
        );
        const registered = yield* withExpiry(response, response);
        yield* storageResult(secure.set(key, JSON.stringify(registered)));
        return registered;
      });
    }

    function refresh(
      config: CoordinationConnectInput,
      key: string,
      saved: Registration,
    ) {
      return Effect.gen(function* () {
        const response = yield* post(
          config.serverUrl,
          "/v1/auth/token",
          {
            deviceId: saved.deviceId,
            refreshToken: saved.refreshToken,
          },
          TokenPair,
        ).pipe(
          Effect.catch((error) =>
            error.code === "authentication_failed"
              ? Effect.succeed(null)
              : Effect.fail(error),
          ),
        );
        if (!response) {
          yield* storageResult(secure.delete(key));
          yield* update({ deviceId: null, accountId: null });
          return yield* register(config, key);
        }
        const rotated = yield* withExpiry(saved, response);
        yield* storageResult(secure.set(key, JSON.stringify(rotated)));
        return rotated;
      });
    }

    function currentRegistration(
      config: CoordinationConnectInput, key: string, allowRegister: boolean, rejectedToken?: string,
    ) {
      return tokens.withPermit(Effect.uninterruptible(Effect.gen(function* () {
        const stored = yield* storageResult(secure.get(key));
        const saved = stored === null ? undefined : decode(Registration, stored);
        if (!saved && !allowRegister) return yield* failure("not_connected");
        const now = yield* Clock.currentTimeMillis;
        const needsRefresh = rejectedToken === undefined
          ? saved !== undefined && saved.expiresAt - now <= 60_000
          : saved?.accessToken === rejectedToken;
        const registration = !saved ? yield* register(config, key)
          : needsRefresh ? yield* refresh(config, key, saved)
          : saved;
        yield* update({ deviceId: registration.deviceId, accountId: registration.accountId });
        return registration;
      })));
    }

    function authenticated<S extends Schema.ConstraintDecoder<unknown>>(
      config: CoordinationConnectInput, key: string, allowRegister: boolean,
      path: string, method: string, body: object | null, schema: S,
      onStatus?: (status: number) => void,
    ) {
      return Effect.gen(function* () {
        let registration = yield* currentRegistration(config, key, allowRegister);
        let unauthorized = false;
        const attempt = yield* Effect.result(post(config.serverUrl, path, body, schema,
          registration.accessToken, method, () => { unauthorized = true; }, onStatus));
        if (attempt._tag === "Success") return { response: attempt.success, deviceId: registration.deviceId };
        if (!unauthorized) return yield* attempt.failure;
        registration = yield* currentRegistration(config, key, allowRegister, registration.accessToken);
        const response = yield* post(config.serverUrl, path, body, schema,
          registration.accessToken, method, undefined, onStatus);
        return { response, deviceId: registration.deviceId };
      });
    }

    function getTicket(config: CoordinationConnectInput, key: string) {
      return authenticated(config, key, true, "/v1/auth/ws-ticket", "POST", {}, Ticket).pipe(
        Effect.map(({ response, deviceId }) => ({ ticket: response.ticket, deviceId })),
      );
    }

    // Account preferences (preferences.ts). Each namespace keeps one
    // document in the account's core storage whether or not coordination is
    // configured. They sync over `/v1/preferences` only while the current
    // connection negotiated `PREFERENCES`; otherwise edits stay pending.
    const preferenceLock = yield* Semaphore.make(1);
    const albumTrackCovers = yield* SubscriptionRef.make<readonly string[]>([]);
    const shuffleExclusions =
      yield* SubscriptionRef.make<CoordinationShuffleExclusions>({
        songIds: [],
        albumIds: [],
      });
    /** One namespace's document, persisted under `key`. */
    interface PreferenceSlot {
      readonly namespace: string;
      readonly key: string;
      document: PreferenceDocument | undefined;
      /** Hands the document's value to its watchers. */
      readonly publish: (document: PreferenceDocument) => Effect.Effect<void>;
    }
    const trackCoverPreferences: PreferenceSlot = {
      namespace: ALBUM_TRACK_COVERS_NAMESPACE,
      key: ALBUM_TRACK_COVERS_KEY,
      document: undefined,
      publish: (document) => {
        const albumIds = albumTrackCoverIds(document);
        return sameIds(SubscriptionRef.getUnsafe(albumTrackCovers), albumIds)
          ? Effect.void
          : SubscriptionRef.set(albumTrackCovers, albumIds);
      },
    };
    const shuffleExclusionPreferences: PreferenceSlot = {
      namespace: SHUFFLE_EXCLUSIONS_NAMESPACE,
      key: SHUFFLE_EXCLUSIONS_KEY,
      document: undefined,
      publish: (document) => {
        const next = shuffleExclusionsOf(document);
        const current = SubscriptionRef.getUnsafe(shuffleExclusions);
        return sameIds(current.songIds, next.songIds) &&
          sameIds(current.albumIds, next.albumIds)
          ? Effect.void
          : SubscriptionRef.set(shuffleExclusions, next);
      },
    };
    const preferenceSlots = [
      trackCoverPreferences,
      shuffleExclusionPreferences,
    ] as const;
    interface PreferenceTarget {
      readonly config: CoordinationConnectInput;
      readonly key: string;
      readonly scope: string;
    }
    /** Set from `welcome` when the connection negotiated preferences. */
    let preferenceTarget: PreferenceTarget | undefined;
    /** The server answered 404/405; cleared by the next `welcome`. */
    let preferencesUnsupported = false;
    /** A sync failed; the heartbeat tick tries again. */
    let preferenceRetry = false;
    let preferenceSyncRunning = false;
    let preferenceSyncWanted = false;

    function publishPreferences(
      slot: PreferenceSlot,
      document: PreferenceDocument,
    ) {
      return Effect.suspend(() => {
        slot.document = document;
        return slot.publish(document);
      });
    }

    const { account } = credentials;
    // Callers hold preferenceLock.
    function loadPreferences(slot: PreferenceSlot) {
      return Effect.suspend(() =>
        slot.document
          ? Effect.succeed(slot.document)
          : storageResult(readPreferenceDocument(sql, account, slot.key)).pipe(
              Effect.tap((document) => publishPreferences(slot, document)),
            ),
      );
    }
    function readPreferences(slot: PreferenceSlot) {
      return preferenceLock.withPermit(loadPreferences(slot));
    }

    /** Applies `change` to the document and persists it before publishing. */
    function changePreferences(
      slot: PreferenceSlot,
      change: (document: PreferenceDocument) => PreferenceDocument,
    ) {
      return preferenceLock.withPermit(
        Effect.gen(function* () {
          const document = yield* loadPreferences(slot);
          const next = change(document);
          if (next === document) return document;
          const now = yield* Clock.currentTimeMillis;
          yield* storageResult(
            writePreferenceDocument(sql, account, slot.key, next, now),
          );
          yield* publishPreferences(slot, next);
          return next;
        }),
      );
    }

    function preferenceRequest(
      target: PreferenceTarget,
      path: string,
      method: string,
      body: object | null,
    ) {
      let status: number | undefined;
      return authenticated(
        target.config,
        target.key,
        false,
        path,
        method,
        body,
        Schema.Unknown,
        (code) => {
          status = code;
        },
      ).pipe(
        Effect.map(({ response }) => response),
        Effect.tapError(() =>
          Effect.sync(() => {
            if (preferenceTarget !== target) return;
            if (isPreferenceSyncUnsupported(status)) {
              preferencesUnsupported = true;
            } else {
              preferenceRetry = true;
            }
          }),
        ),
      );
    }

    function syncPreferenceSlot(
      target: PreferenceTarget,
      slot: PreferenceSlot,
    ) {
      const { namespace } = slot;
      const live = () => preferenceTarget === target && !preferencesUnsupported;
      const inScope =
        (change: (document: PreferenceDocument) => PreferenceDocument) =>
        (document: PreferenceDocument) =>
          document.scope === target.scope ? change(document) : document;
      return Effect.gen(function* () {
        if (!live()) return;
        let document = yield* changePreferences(slot, (stored) =>
          rebasePreferenceDocument(stored, target.scope),
        );
        // Push this device's edits while the server keeps settling them.
        while (live() && document.scope === target.scope) {
          const operations = pendingPreferenceOperations(document, namespace);
          if (operations.length === 0) break;
          const response = decodePreferencePush(
            yield* preferenceRequest(target, PREFERENCES_PATH, "POST", {
              operations,
            }),
          );
          if (!response) return yield* failure("bad_message");
          document = yield* changePreferences(
            slot,
            inScope((stored) =>
              applyPreferencePush(stored, namespace, operations, response),
            ),
          );
          const settled = operations.some(({ key, operationId }) => {
            const entry = document.entries[key];
            return !entry?.pending || entry.operationId !== operationId;
          });
          if (!settled) break;
        }
        // Then catch up with the other devices' edits.
        while (live() && document.scope === target.scope) {
          const { cursor } = document;
          const path = preferencesPullPath(namespace, cursor);
          const response = decodePreferencePull(
            yield* preferenceRequest(target, path, "GET", null),
          );
          if (!response) return yield* failure("bad_message");
          document = yield* changePreferences(
            slot,
            inScope((stored) =>
              applyPreferencePull(stored, namespace, response),
            ),
          );
          if (!response.hasMore || document.cursor <= cursor) break;
        }
      });
    }

    /** Pushes, then pulls, every namespace in turn. */
    const syncPreferencesOnce = Effect.gen(function* () {
      const target = preferenceTarget;
      if (!target || preferencesUnsupported) return;
      preferenceRetry = false;
      for (const slot of preferenceSlots) {
        yield* syncPreferenceSlot(target, slot);
      }
    });

    // One sync at a time; requests made meanwhile run once more afterwards.
    const preferenceSyncLoop = Effect.gen(function* () {
      while (
        yield* Effect.sync(() => {
          if (!preferenceSyncWanted) {
            preferenceSyncRunning = false;
            return false;
          }
          preferenceSyncWanted = false;
          return true;
        })
      ) {
        yield* Effect.exit(syncPreferencesOnce);
      }
    });

    /** Starts a push-then-pull without blocking the caller. */
    const requestPreferenceSync = Effect.suspend(() => {
      if (!preferenceTarget || preferencesUnsupported) return Effect.void;
      preferenceSyncWanted = true;
      if (preferenceSyncRunning) return Effect.void;
      preferenceSyncRunning = true;
      return Effect.asVoid(Effect.forkIn(preferenceSyncLoop, accountScope));
    });

    const retryPreferenceSync = Effect.suspend(() =>
      preferenceRetry ? requestPreferenceSync : Effect.void,
    );

    // The account's play history (history.ts), kept and synced like the
    // preferences, over `/v1/history` and with `HISTORY_SYNC`.
    type History = HistoryDocument<StoredSong>;
    const historyLock = yield* Semaphore.make(1);
    const history = yield* SubscriptionRef.make<CoordinationHistory>({
      limit: 0,
      entries: [],
    });
    let historyDocument: History | undefined;
    let historyTarget: PreferenceTarget | undefined;
    /** A sync is asked for, or failed and waits for the heartbeat tick. */
    let historySyncOwed = false;
    let historySyncRunning = false;
    const encodedEntries = new WeakMap<
      HistoryEntry<StoredSong>,
      CoordinationHistoryEntry
    >();

    function publishHistory(document: History) {
      return Effect.suspend(() => {
        historyDocument = document;
        return SubscriptionRef.set(history, {
          limit: document.limit,
          entries: document.entries.map((entry) => {
            let encoded = encodedEntries.get(entry);
            if (!encoded) {
              const { eventId, playedAt, song } = entry;
              encoded = { eventId, playedAt, song: JSON.stringify(song) };
              encodedEntries.set(entry, encoded);
            }
            return encoded;
          }),
        });
      });
    }

    // Callers hold historyLock.
    const loadHistory = Effect.suspend(() =>
      historyDocument
        ? Effect.succeed(historyDocument)
        : storageResult(readHistoryDocument(sql, account)).pipe(
            Effect.map((stored) => stored ?? emptyHistoryDocument<StoredSong>()),
            Effect.tap(publishHistory),
          ),
    );

    function saveHistory(document: History) {
      return Effect.gen(function* () {
        const now = yield* Clock.currentTimeMillis;
        yield* storageResult(writeHistoryDocument(sql, account, document, now));
        yield* publishHistory(document);
      });
    }

    /** Applies `change` to the history and persists it before publishing. */
    function changeHistory(change: (document: History) => History) {
      return historyLock.withPermit(
        Effect.gen(function* () {
          const document = yield* loadHistory;
          const next = change(document);
          if (next !== document) yield* saveHistory(next);
          return next;
        }),
      );
    }

    /** Pushes what the server does not know, then pulls. */
    function syncHistory(target: PreferenceTarget) {
      const live = () => historyTarget === target;
      const inScope =
        (change: (document: History) => History) => (document: History) =>
          document.scope === target.scope ? change(document) : document;
      const request = (path: string, method: string, body: object | null) =>
        authenticated(
          target.config,
          target.key,
          false,
          path,
          method,
          body,
          Schema.Unknown,
        ).pipe(Effect.map(({ response }) => response));
      return Effect.gen(function* () {
        let document = yield* changeHistory((stored) =>
          rebaseHistory(stored, target.scope),
        );
        while (live()) {
          const push = pendingHistoryPush(document);
          if (!push) break;
          const response = decodeHistoryPush(
            yield* request(HISTORY_PATH, "POST", push),
          );
          if (!response) return yield* failure("bad_message");
          document = yield* changeHistory(
            inScope((stored) => applyHistoryPush(stored, push, response)),
          );
        }
        if (!live()) return;
        const response = decodeHistoryPull(
          yield* request(historyPullPath(document.cursor), "GET", null),
        );
        if (!response) return yield* failure("bad_message");
        yield* changeHistory(
          inScope((stored) => applyHistoryPull(stored, response, receivedSong)),
        );
      });
    }

    // One sync at a time; one asked for meanwhile runs afterwards.
    const historySyncLoop = Effect.gen(function* () {
      while (historySyncOwed && historyTarget) {
        historySyncOwed = false;
        const synced = yield* Effect.result(syncHistory(historyTarget));
        if (synced._tag === "Failure") {
          historySyncOwed = true;
          break;
        }
      }
      historySyncRunning = false;
    });

    /** Starts a sync without blocking the caller. */
    const requestHistorySync = Effect.suspend(() => {
      if (!historyTarget) return Effect.void;
      historySyncOwed = true;
      if (historySyncRunning) return Effect.void;
      historySyncRunning = true;
      return Effect.asVoid(Effect.forkIn(historySyncLoop, accountScope));
    });

    const retryHistorySync = Effect.suspend(() =>
      historySyncOwed ? requestHistorySync : Effect.void,
    );

    /** A change the user made on this device. */
    function editHistory(change: (document: History) => History) {
      return Effect.andThen(changeHistory(change), requestHistorySync);
    }

    function sendRaw(type: string, fields: object = {}, id = messageId()) {
      return Effect.suspend(() =>
        connection === undefined
          ? Effect.fail(failure("not_connected"))
          : transportResult(
              ws
                .send({
                  connectionId: connection,
                  payload: JSON.stringify({
                    ...fields,
                    version: COORDINATION_PROTOCOL_VERSION,
                    type,
                    messageId: id,
                  }),
                })
                .pipe(Effect.timeout("5 seconds")),
            ),
      );
    }

    function send(type: string, fields?: object, id?: string) {
      return Effect.suspend(() =>
        ready
          ? sendRaw(type, fields, id)
          : Effect.fail(failure("not_connected")),
      );
    }

    const flushSnapshot = Effect.gen(function* () {
      const { localSnapshot, generation, snapshotRevision } = current();
      if (!ready) return;
      if (withdrawalId && !withdrawalSent) {
        yield* send("withdraw_snapshot", {}, withdrawalId);
        withdrawalSent = true;
      }
      if (!snapshotDirty || !localSnapshot || handoff) return;
      const now = yield* Clock.currentTimeMillis;
      if (now - lastPublishedAt < snapshotInterval) return;
      const revision = snapshotRevision + 1;
      yield* send("snapshot", {
        sessionId: localSnapshot.sessionId,
        generation,
        snapshotRevision: revision,
        snapshot: localSnapshot,
      });
      snapshotDirty = false;
      withdrawalId = undefined;
      lastPublishedAt = now;
      yield* update({ snapshotRevision: revision });
    });

    function finishHandoff(transaction: PendingHandoff) {
      return Effect.gen(function* () {
        handoff = undefined;
        yield* Deferred.succeed(transaction.completed, undefined);
      });
    }

    function rollback(code: CoordinationErrorCode) {
      return Effect.gen(function* () {
        const transaction = handoff;
        if (!transaction) return;
        if (transaction.relinquishedSnapshot) {
          yield* Effect.ignore(setEpisodeOwnership(accountScope, transaction.relinquishedSnapshot, "local"));
        }
        yield* finishHandoff(transaction);
        yield* update({
          handoffPhase: "failed",
          localSnapshot: snapshotWithdrawn ? null : transaction.rollbackSnapshot,
          lastError: code,
        });
        yield* emit({
          _tag: "handoffFailed",
          transactionId: transaction.transactionId,
          rollbackSnapshot: transaction.rollbackSnapshot,
          code,
        });
      });
    }

    function requestOutcome(transaction: PendingHandoff) {
      return send("handoff_status_request", {
        transactionId: transaction.transactionId,
        ...(transaction.role === "source" && transaction.rollbackSnapshot
          ? {
              sourceSessionId: transaction.rollbackSnapshot.sessionId,
              sourceGeneration: current().generation,
            }
          : {}),
      }).pipe(Effect.ignore);
    }

    function armDeadline(
      transaction: PendingHandoff,
      remaining: number,
    ): Effect.Effect<Fiber.Fiber<void>> {
      const timer = {};
      transaction.deadlineTimer = timer;
      return Effect.forkIn(
        Deferred.await(transaction.completed).pipe(
          Effect.timeout(Duration.millis(Math.max(0, remaining))),
          Effect.catchTag("TimeoutError", () =>
            mutations.withPermit(
              Effect.gen(function* () {
                if (
                  handoff !== transaction ||
                  transaction.deadlineTimer !== timer
                )
                  return;
                if (!transaction.awaitingOutcome)
                  return yield* rollback("timeout");
                if (ready) yield* requestOutcome(transaction);
                // Silence or a disconnected socket cannot settle ownership.
                yield* armDeadline(transaction, 5_000);
              }),
            ),
          ),
        ),
        accountScope,
      );
    }

    function setDeadline(transaction: PendingHandoff, remaining: number) {
      return Effect.gen(function* () {
        transaction.deadlineMs = (yield* Clock.currentTimeMillis) + remaining;
        yield* armDeadline(transaction, remaining);
      });
    }

    function handoffExpired(transaction: PendingHandoff) {
      return Effect.map(
        Clock.currentTimeMillis,
        (now) => now >= transaction.deadlineMs,
      );
    }

    function prepare(
      role: PendingHandoff["role"],
      sourceDeviceId: string | null,
      transactionId: string | null,
      remaining = handoffTimeout,
    ) {
      return Effect.gen(function* () {
        const now = yield* Clock.currentTimeMillis;
        const transaction: PendingHandoff = {
          role,
          sourceDeviceId,
          transactionId,
          completed: yield* Deferred.make<void>(),
          deadlineMs: now + remaining,
          rollbackSnapshot: current().localSnapshot,
        };
        handoff = transaction;
        yield* update({
          handoffPhase: role === "target" ? "prepare" : "prepare_relinquish",
        });
        yield* armDeadline(transaction, remaining);
        return transaction;
      });
    }

    function supersede(
      sessionId: string | undefined,
      generation: number,
      target: string | null,
    ) {
      return Effect.gen(function* () {
        if (sessionId && superseded.has(sessionId)) return;
        if (sessionId) superseded.add(sessionId);
        snapshotDirty = false;
        if (handoff?.role === "source") {
          const snapshot = handoff.relinquishedSnapshot ?? handoff.rollbackSnapshot;
          if (snapshot) yield* Effect.ignore(setEpisodeOwnership(accountScope, snapshot, "transferred"));
          yield* finishHandoff(handoff);
          yield* update({ handoffPhase: "committed" });
        } else if (handoff) {
          handoff.rollbackSnapshot = null;
        }
        yield* update({
          localSnapshot: null,
          generation: 1,
          snapshotRevision: 0,
        });
        yield* emit({
          _tag: "sessionSuperseded",
          supersededGeneration: generation,
          transferredToDevice: target,
        });
      });
    }

    function handle(
      json: string,
      deviceId: string,
      welcomed: Deferred.Deferred<void>,
      config: CoordinationConnectInput,
      key: string,
    ) {
      return Effect.gen(function* () {
        const message = decode(Message, json);
        if (!message) return;
        if (message.version !== COORDINATION_PROTOCOL_VERSION)
          return yield* failure("protocol_incompatible");
        if (message.type === "error") {
          if (
            message.code === "device_revoked" ||
            message.code === "protocol_incompatible" ||
            message.code === "authentication_failed" ||
            message.code === "ticket_expired"
          )
            return yield* failure(message.code);
          const requestId = message.requestId ?? message.messageId;
          if (withdrawalId && requestId === withdrawalId) {
            if (message.code === "internal") withdrawalSent = false;
            return;
          }
          if (handoff?.requestId === requestId) {
            if (handoff.awaitingOutcome) yield* requestOutcome(handoff);
            else yield* rollback(message.code);
          }
          const reply = commandReplies.get(requestId);
          if (reply) yield* Deferred.fail(reply, failure(message.code));
          yield* update({ lastError: message.code });
          return;
        }
        if (message.type === "welcome") {
          if (ready) return;
          if (message.serverProtocolVersion !== COORDINATION_PROTOCOL_VERSION)
            return yield* failure("protocol_incompatible");
          if (message.deviceId !== deviceId)
            return yield* failure("authentication_failed");
          ready = true;
          preferencesUnsupported = false;
          preferenceRetry = false;
          const negotiated = message.negotiated ?? 0;
          const target: PreferenceTarget = {
            config,
            key,
            scope: preferenceSyncScope(
              config.serverUrl,
              current().accountId ?? credentials.account.username,
            ),
          };
          const supports = (capability: number) =>
            (negotiated & capability) !== 0;
          preferenceTarget = supports(CoordinationCapability.PREFERENCES)
            ? target
            : undefined;
          historyTarget = supports(CoordinationCapability.HISTORY_SYNC)
            ? target
            : undefined;
          yield* Deferred.succeed(welcomed, undefined);
          yield* update({ connectionState: "connected", lastError: null, deviceSnapshots: {} });
          yield* send("request_snapshots");
          if (handoff?.awaitingOutcome) yield* requestOutcome(handoff);
          yield* flushSnapshot;
          // Forked: the HTTP round trips must not hold the mutations permit.
          yield* requestPreferenceSync;
          yield* requestHistorySync;
          return;
        }
        if (!ready) return;
        if (message.seq != null) lastSeq = Math.max(message.seq, lastSeq);

        switch (message.type) {
          case "devices_changed":
            if (
              message.devices.some(
                (device) => device.id === deviceId && device.revokedAt !== null,
              )
            )
              return yield* failure("device_revoked");
            yield* update({ devices: message.devices });
            return;
          case "snapshot_withdrawn": {
            if (message.deviceId === deviceId) {
              if (withdrawalId === message.messageId) withdrawalId = undefined;
            } else {
              const deviceSnapshots = { ...current().deviceSnapshots };
              delete deviceSnapshots[message.deviceId];
              yield* update({ deviceSnapshots });
            }
            return;
          }
          case "snapshot_projection": {
            const {
              deviceId,
              sessionId,
              generation,
              snapshotRevision,
              snapshot,
              isOnline,
              lastConfirmedAt,
            } = message;
            const projections = current().deviceSnapshots;
            yield* update({
              deviceSnapshots: {
                ...projections,
                [deviceId]: {
                  deviceId,
                  sessionId,
                  generation,
                  snapshotRevision,
                  snapshot,
                  isOnline,
                  lastConfirmedAt,
                },
              },
            });
            return;
          }
          case "command": {
            const id = message.messageId;
            const result = commandResults.get(id);
            if (result)
              return yield* send("command_ack", { result }, id).pipe(
                Effect.ignore,
              );
            if (pendingCommands.has(id)) return;
            if (
              message.expectedGeneration !== current().generation ||
              (message.sessionId != null &&
                message.sessionId !== current().localSnapshot?.sessionId)
            ) {
              return yield* acknowledge(id, {
                status: "error",
                code: "stale_epoch",
                reason: "Playback generation changed",
              });
            }
            const command = decodeRemoteCommand(message.command);
            if (!command) {
              return yield* acknowledge(id, {
                status: "error",
                code: "bad_message",
                reason: "Invalid command",
              });
            }
            if (pendingCommands.size >= 256) {
              return yield* acknowledge(id, {
                status: "error",
                code: "internal",
                reason: "Too many pending commands",
              });
            }
            pendingCommands.add(id);
            yield* emit({
              _tag: "remoteCommand",
              messageId: id,
              command,
              sourceDeviceId: message.sourceDeviceId ?? null,
            });
            return;
          }
          case "command_ack": {
            const reply = commandReplies.get(message.messageId);
            if (!reply) return;
            if (message.result.status === "ok") {
              yield* Deferred.succeed(reply, undefined);
            } else {
              const code = Option.getOrUndefined(
                Schema.decodeUnknownOption(CoordinationErrorCode)(
                  message.result.code,
                ),
              );
              yield* Deferred.fail(reply, failure(code ?? "internal"));
            }
            return;
          }
          case "handoff_relinquished":
            if (
              handoff?.role !== "source" ||
              handoff.transactionId !== message.transactionId ||
              message.sessionId !== handoff.rollbackSnapshot?.sessionId ||
              message.newGeneration <= current().generation
            )
              return;
            return yield* supersede(
              message.sessionId,
              message.newGeneration,
              message.transferredToDevice,
            );
          case "session_superseded": {
            const local = current().localSnapshot;
            if (
              local &&
              ((message.sessionId && message.sessionId !== local.sessionId) ||
                message.supersededGeneration < current().generation)
            )
              return;
            return yield* supersede(
              message.sessionId ?? local?.sessionId,
              message.supersededGeneration,
              message.transferredToDevice ?? null,
            );
          }
          case "handoff_candidate": {
            if (
              handoff?.role !== "target" ||
              handoff.transactionId !== null ||
              handoff.sourceDeviceId !== message.sourceDeviceId ||
              message.snapshot.sessionId !== message.sessionId
            )
              return;
            const now = yield* Clock.currentTimeMillis;
            handoff.transactionId = message.transactionId;
            handoff.candidate = message;
            handoff.requestId = undefined;
            const remaining = Math.min(
              handoff.deadlineMs - now,
              remainingDeadline(message.deadline, message.serverTime, now),
            );
            if (remaining <= 0) return yield* rollback("timeout");
            if (now + remaining < handoff.deadlineMs) {
              handoff.deadlineMs = now + remaining;
              yield* armDeadline(handoff, remaining);
            }
            yield* emit({
              _tag: "handoffPrepared",
              transactionId: message.transactionId,
              role: "target",
              snapshot: message.snapshot,
              deadline: handoff.deadlineMs / 1000,
            });
            return;
          }
          case "prepare_relinquish": {
            const { localSnapshot, snapshotRevision, generation } = current();
            if (
              handoff ||
              !localSnapshot ||
              (message.sessionId &&
                message.sessionId !== localSnapshot.sessionId) ||
              (message.expectedGeneration != null &&
                message.expectedGeneration !== generation) ||
              message.expectedSnapshotRevision > snapshotRevision
            )
              return;
            const now = yield* Clock.currentTimeMillis;
            const remaining = remainingDeadline(
              message.deadline,
              message.serverTime,
              now,
            );
            if (remaining <= 0) return;
            const transaction = yield* prepare(
              "source",
              null,
              message.transactionId,
              remaining,
            );
            yield* emit({
              _tag: "handoffPrepared",
              transactionId: message.transactionId,
              role: "source",
              snapshot: localSnapshot,
              deadline: transaction.deadlineMs / 1000,
            });
            return;
          }
          case "handoff_relinquish_pending": {
            if (
              handoff?.transactionId !== message.transactionId ||
              !handoff.awaitingOutcome
            )
              return;
            const now = yield* Clock.currentTimeMillis;
            const remaining = remainingDeadline(
              message.deadline,
              message.serverTime,
              now,
            );
            yield* setDeadline(handoff, Math.max(1_000, remaining));
            return;
          }
          case "handoff_committed": {
            if (
              handoff?.role !== "target" ||
              handoff.transactionId !== message.transactionId ||
              current().handoffPhase !== "commit" ||
              message.snapshot.sessionId !==
                handoff.candidate?.snapshot.sessionId ||
              message.newGeneration <= handoff.candidate.generation
            )
              return;
            const autoplay = handoff.autoplay ?? handoff.candidate.snapshot.isPlaying;
            yield* finishHandoff(handoff);
            superseded.delete(message.snapshot.sessionId);
            snapshotDirty = false;
            lastPublishedAt = -Infinity;
            const snapshot = { ...message.snapshot, generation: message.newGeneration };
            yield* update({
              handoffPhase: "committed",
              localSnapshot: snapshot,
              generation: message.newGeneration,
              snapshotRevision: 0,
              lastError: null,
            });
            yield* emit({
              _tag: "handoffCommitted",
              transactionId: message.transactionId,
              newGeneration: message.newGeneration,
              autoplay,
              snapshot,
            });
            return;
          }
          case "handoff_failed":
            if (handoff?.transactionId === message.transactionId)
              yield* rollback(message.code);
            return;
          case "preferences_changed":
            if (
              preferenceSlots.some(
                ({ document, namespace }) =>
                  !document ||
                  preferencesChangeConcerns(document, namespace, message),
              )
            )
              yield* requestPreferenceSync;
            return;
          case "history_changed":
            if (
              !historyDocument ||
              historyChangeConcerns(historyDocument, message)
            )
              yield* requestHistorySync;
            return;
        }
      });
    }

    function remainingDeadline(
      deadline: number,
      serverTime: number | null | undefined,
      now: number,
    ) {
      return Math.min(
        handoffTimeout,
        (deadline - (serverTime ?? now / 1000)) * 1000,
      );
    }

    function connectSocket(
      config: CoordinationConnectInput,
      key: string,
      welcomed: Deferred.Deferred<void>,
    ) {
      return Effect.gen(function* () {
        const { ticket, deviceId } = yield* getTicket(config, key);
        const url = coordinationTicketUrl(coordinationWebSocketUrl(config.serverUrl), ticket);
        const receive = ws.connect({ url, headers: {} }).pipe(
          Stream.mapError(() => failure("transport")),
          Stream.runForEach((event) =>
            mutations.withPermit(
              Effect.gen(function* () {
                switch (event._tag) {
                  case "open":
                    connection = event.connectionId;
                    yield* update({ connectionState: "authenticating" });
                    yield* sendRaw("hello", {
                      protocolVersion: COORDINATION_PROTOCOL_VERSION,
                      capabilities: helloCapabilities(config),
                      deviceId,
                      ticket,
                      lastSeq,
                    });
                    return;
                  case "message":
                    yield* handle(event.payload, deviceId, welcomed, config, key);
                    return;
                  case "closed":
                    return yield* failure(
                      event.code === 1008 &&
                        (event.reason === "device revoked" ||
                          event.reason === "device_revoked")
                        ? "device_revoked"
                        : "transport",
                    );
                  case "error":
                    return yield* failure("transport");
                }
              }),
            ),
          ),
          Effect.andThen(Effect.fail(failure("transport"))),
        );

        const maintain = Deferred.await(welcomed).pipe(
          Effect.timeout("10 seconds"),
          Effect.mapError(() => failure("timeout")),
          Effect.andThen(
            Effect.all(
              [
                Effect.forever(
                  Effect.sleep("15 seconds").pipe(
                    Effect.andThen(mutations.withPermit(send("heartbeat"))),
                    Effect.andThen(retryPreferenceSync),
                    Effect.andThen(retryHistorySync),
                  ),
                ),
                Effect.forever(
                  Effect.sleep(Duration.millis(snapshotInterval)).pipe(
                    Effect.andThen(mutations.withPermit(flushSnapshot)),
                  ),
                ),
              ],
              { concurrency: "unbounded" },
            ),
          ),
        );
        return yield* Effect.raceFirst(receive, maintain);
      }).pipe(
        Effect.ensuring(
          mutations.withPermit(
            Effect.gen(function* () {
              const id = connection;
              ready = false;
              connection = undefined;
              preferenceTarget = undefined;
              historyTarget = undefined;
              snapshotDirty = current().localSnapshot !== null;
              withdrawalSent = false;
              for (const reply of commandReplies.values())
                yield* Deferred.fail(reply, failure("not_connected"));
              commandReplies.clear();
              if (id !== undefined) {
                yield* ws
                  .close({ connectionId: id, code: 1000, reason: "Closing" })
                  .pipe(Effect.timeout("5 seconds"), Effect.ignore);
              }
              if (!handoff?.awaitingOutcome) yield* rollback("not_connected");
            }),
          ),
        ),
      );
    }

    function run(config: CoordinationConnectInput) {
      return Effect.gen(function* () {
        const key = registrationKey(config);
        let step = yield* Schedule.toStep(backoff);
        while (true) {
          const welcomed = yield* Deferred.make<void>();
          const result = yield* Effect.result(
            connectSocket(config, key, welcomed),
          );
          if (result._tag !== "Failure") return;
          const { code } = result.failure;
          if (code === "device_revoked") {
            const deviceId = current().deviceId;
            const deleted = yield* Effect.result(
              tokens.withPermit(storageResult(secure.delete(key)).pipe(Effect.uninterruptible)),
            );
            pendingCommands.clear();
            commandResults.clear();
            superseded.clear();
            lastSeq = 0;
            yield* SubscriptionRef.set(state, {
              ...initialState,
              connectionState: "error",
              lastError: deleted._tag === "Failure" ? "storage" : code,
            });
            yield* emit({ _tag: "deviceRevoked", deviceId });
            return;
          }
          if (
            code !== "transport" &&
            code !== "timeout" &&
            code !== "ticket_expired" &&
            code !== "rate_limited" &&
            code !== "internal"
          ) {
            yield* update({ connectionState: "error", lastError: code });
            return;
          }
          yield* update({ connectionState: "reconnecting", lastError: code });
          if (Deferred.isDoneUnsafe(welcomed))
            step = yield* Schedule.toStep(backoff);
          const now = yield* Clock.currentTimeMillis;
          const [, delay] = yield* step(now, undefined).pipe(Effect.orDie);
          yield* Effect.sleep(delay);
        }
      });
    }

    function manage<S extends Schema.ConstraintDecoder<unknown>>(
      path: string, method: string, body: object | null, schema: S,
    ) {
      return Effect.gen(function* () {
        const config = activeConfig;
        if (!config || !current().deviceId) return yield* failure("not_connected");
        const { response } = yield* authenticated(config, registrationKey(config), false, path, method, body, schema);
        return response;
      });
    }

    const refreshDevices = manage("/v1/devices", "GET", null, Schema.Array(CoordinationDevice)).pipe(
      Effect.flatMap((devices) => mutations.withPermit(update({ devices }))),
    );
    const empty = Schema.Struct({});
    const forgetDevice = Effect.gen(function* () {
      if (worker) yield* Fiber.interrupt(worker);
      worker = undefined;
      if (activeConfig) yield* storageResult(secure.delete(registrationKey(activeConfig)));
      activeConfig = undefined;
      endpoint = undefined;
      yield* SubscriptionRef.set(state, initialState);
    });
    function devicePath(id: string) {
      return "/v1/devices/" + encodeURIComponent(id);
    }

    return {
      closed,
      getState: SubscriptionRef.get(state),
      controlDevice: (targetDeviceId: string | null) => mutations.withPermit(
        targetDeviceId === null ? send("control_session_end")
          : send("control_session_begin", { targetDeviceId }),
      ),
      refreshDevices: lifecycle.withPermit(refreshDevices),
      renameDevice: (id: string, name: string) => lifecycle.withPermit(
        manage(devicePath(id), "PATCH", { name }, CoordinationDevice).pipe(Effect.andThen(refreshDevices)),
      ),
      revokeDevice: (id: string) => lifecycle.withPermit(Effect.suspend(() =>
        manage(devicePath(id), "DELETE", null, empty).pipe(Effect.andThen(
          id === current().deviceId ? forgetDevice : refreshDevices,
        )),
      )),
      forgetDevice: lifecycle.withPermit(forgetDevice),
      deleteAccount: lifecycle.withPermit(
        manage("/v1/account", "DELETE", null, empty).pipe(
          Effect.andThen(forgetDevice),
          // The server dropped its copy: push everything again next time.
          Effect.andThen(
            Effect.forEach(
              preferenceSlots,
              (slot) =>
                Effect.ignore(
                  changePreferences(slot, (document) =>
                    document.scope === null
                      ? document
                      : { ...document, scope: null },
                  ),
                ),
              { discard: true },
            ),
          ),
          Effect.andThen(
            Effect.ignore(
              changeHistory((document) =>
                document.scope === null
                  ? document
                  : { ...document, scope: null },
              ),
            ),
          ),
        ),
      ),
      watchState: SubscriptionRef.changes(state),
      watchEvents: Stream.fromPubSub(events),
      getAlbumTrackCovers: Effect.map(
        readPreferences(trackCoverPreferences),
        (document) => ({ albumIds: albumTrackCoverIds(document) }),
      ),
      watchAlbumTrackCovers: Stream.unwrap(
        Effect.as(
          readPreferences(trackCoverPreferences),
          SubscriptionRef.changes(albumTrackCovers),
        ),
      ).pipe(Stream.map((albumIds) => ({ albumIds }))),
      setAlbumTrackCover: (albumId: string, enabled: boolean) =>
        Effect.gen(function* () {
          if (!validPreferenceKey(albumId)) {
            return yield* failure("bad_message");
          }
          const now = yield* Clock.currentTimeMillis;
          const document = yield* changePreferences(
            trackCoverPreferences,
            (stored) =>
              setPreference(stored, albumId, enabled ? true : null, {
                now,
                operationId: messageId(),
              }),
          );
          if (hasPendingPreferences(document)) yield* requestPreferenceSync;
        }),
      getShuffleExclusions: Effect.map(
        readPreferences(shuffleExclusionPreferences),
        shuffleExclusionsOf,
      ),
      watchShuffleExclusions: Stream.unwrap(
        Effect.as(
          readPreferences(shuffleExclusionPreferences),
          SubscriptionRef.changes(shuffleExclusions),
        ),
      ),
      setShuffleExclusions: (
        kind: CoordinationShuffleExclusionKind,
        ids: readonly string[],
        enabled: boolean,
      ) =>
        Effect.gen(function* () {
          const keys = ids.map((id) => shuffleExclusionKey(kind, id));
          if (
            ids.some((id, index) => !id || !validPreferenceKey(keys[index]))
          ) {
            return yield* failure("bad_message");
          }
          if (keys.length === 0) return;
          const now = yield* Clock.currentTimeMillis;
          const document = yield* changePreferences(
            shuffleExclusionPreferences,
            (stored) =>
              keys.reduce(
                (next, key) =>
                  setPreference(next, key, enabled ? true : null, {
                    now,
                    operationId: messageId(),
                  }),
                stored,
              ),
          );
          if (hasPendingPreferences(document)) yield* requestPreferenceSync;
        }),
      watchHistory: Stream.unwrap(
        Effect.as(
          historyLock.withPermit(loadHistory),
          SubscriptionRef.changes(history),
        ),
      ),
      importHistory: ({ limit, entries }: CoordinationHistoryImport) =>
        historyLock.withPermit(
          Effect.gen(function* () {
            const stored = yield* storageResult(
              readHistoryDocument(sql, account),
            );
            const now = yield* Clock.currentTimeMillis;
            const next = importHistory(
              stored ?? emptyHistoryDocument<StoredSong>(limit),
              entries.flatMap(({ song, ...listen }) => {
                const parsed = parseSong(song);
                return parsed ? [{ ...listen, song: parsed }] : [];
              }),
              now,
              messageId,
            );
            if (next !== stored) yield* saveHistory(next);
          }),
        ).pipe(Effect.andThen(requestHistorySync)),
      addHistory: ({ eventId, playedAt, song }: CoordinationHistoryEntry) =>
        Effect.gen(function* () {
          const parsed = parseSong(song);
          if (!parsed || !eventId) return yield* failure("bad_message");
          yield* editHistory((document) =>
            addHistory(document, { eventId, playedAt, song: parsed }),
          );
        }),
      removeHistory: (eventIds: readonly string[]) =>
        editHistory((document) => removeHistory(document, eventIds)),
      clearHistory: Effect.flatMap(Clock.currentTimeMillis, (now) =>
        editHistory((document) => clearHistory(document, now)),
      ),
      replaceHistorySongs: (songs: readonly CoordinationHistorySong[]) =>
        Effect.suspend(() => {
          const copies = new Map<string, StoredSong>();
          for (const { eventId, song } of songs) {
            const parsed = parseSong(song);
            if (parsed) copies.set(eventId, parsed);
          }
          return editHistory((document) =>
            replaceHistorySongs(document, copies),
          );
        }),
      setHistoryLimit: (limit: number) =>
        editHistory((document) => limitHistory(document, limit)),
      connect: (input: CoordinationConnectInput) =>
        lifecycle.withPermit(
          Effect.gen(function* () {
            const serverUrl = normalizeCoordinationUrl(input.serverUrl);
            const identityUrl = input.identityUrl === undefined ? undefined : normalizeCoordinationUrl(input.identityUrl);
            if (!serverUrl || identityUrl === null)
              return yield* failure("invalid_identity");
            if (worker) yield* Fiber.interrupt(worker);
            yield* mutations.withPermit(
              Effect.gen(function* () {
                if (serverUrl !== endpoint || identityUrl !== activeConfig?.identityUrl) {
                  endpoint = serverUrl;
                  pendingCommands.clear();
                  commandResults.clear();
                  superseded.clear();
                  snapshotDirty = false;
                  snapshotWithdrawn = false;
                  withdrawalId = undefined;
                  lastPublishedAt = -Infinity;
                  lastSeq = 0;
                  yield* SubscriptionRef.set(state, initialState);
                }
                yield* update({
                  connectionState: "connecting",
                  lastError: null,
                });
              }),
            );
            activeConfig = { ...input, serverUrl, ...(identityUrl && { identityUrl }) };
            worker = yield* Effect.forkIn(
              run(activeConfig),
              accountScope,
            );
          }),
        ),
      disconnect: lifecycle.withPermit(
        Effect.gen(function* () {
          if (worker) yield* Fiber.interrupt(worker);
          worker = undefined;
          yield* update({ connectionState: "disconnected" });
        }),
      ),
      withdrawSnapshot: mutations.withPermit(
        Effect.gen(function* () {
          const { localSnapshot } = current();
          if (snapshotWithdrawn && !localSnapshot) return;
          snapshotWithdrawn = true;
          snapshotDirty = false;
          withdrawalId = messageId();
          withdrawalSent = false;
          if (localSnapshot) yield* update({ localSnapshot: null });
          yield* flushSnapshot;
        }),
      ),
      publishSnapshot: (snapshot: PlaybackSnapshot) =>
        mutations.withPermit(
          Effect.gen(function* () {
            if (superseded.has(snapshot.sessionId))
              return yield* failure("stale_epoch");
            if (handoff) return yield* failure("handoff_conflict");
            const local = current().localSnapshot;
            if (local?.sessionId !== snapshot.sessionId) {
              lastPublishedAt = -Infinity;
              yield* update({
                generation: 1,
                snapshotRevision: 0,
                handoffPhase: null,
              });
            }
            snapshotWithdrawn = false;
            snapshotDirty = true;
            yield* update({ localSnapshot: snapshot });
            yield* flushSnapshot;
          }),
        ),
      acknowledgeCommand: (id: string, succeeded: boolean) =>
        mutations.withPermit(
          Effect.gen(function* () {
            if (!pendingCommands.delete(id)) return;
            yield* acknowledge(
              id,
              succeeded
                ? { status: "ok" }
                : {
                    status: "error",
                    code: "internal",
                    reason: "Command execution failed",
                  },
            );
          }),
        ),
      sendCommand: (
        targetDeviceId: string,
        expectedGeneration: number,
        command: RemoteCommand,
      ) =>
        Effect.gen(function* () {
          const id = messageId();
          const reply = yield* Deferred.make<void, CoordinationError>();
          yield* mutations
            .withPermit(
              Effect.gen(function* () {
                commandReplies.set(id, reply);
                yield* send(
                  "command",
                  {
                    targetDeviceId,
                    expectedGeneration,
                    command: encodeRemoteCommand(command),
                  },
                  id,
                );
              }),
            )
            .pipe(
              Effect.andThen(Deferred.await(reply)),
              Effect.timeout("10 seconds"),
              Effect.catchTag("TimeoutError", () =>
                Effect.fail(failure("timeout")),
              ),
              Effect.ensuring(
                Effect.sync(() => {
                  commandReplies.delete(id);
                }),
              ),
            );
        }),
      requestHandoff: (
        sourceDeviceId: string,
        expectedGeneration: number,
        expectedSnapshotRevision: number,
      ) =>
        mutations.withPermit(
          Effect.gen(function* () {
            if (handoff) return yield* failure("handoff_conflict");
            const id = messageId();
            yield* send(
              "handoff_candidate_request",
              {
                sourceDeviceId,
                expectedGeneration,
                expectedSnapshotRevision,
              },
              id,
            );
            const transaction = yield* prepare("target", sourceDeviceId, null);
            transaction.requestId = id;
          }),
        ),
      targetReady: (transactionId: string, autoplay?: boolean) =>
        mutations.withPermit(
          Effect.gen(function* () {
            const transaction = handoff;
            const candidate = transaction?.candidate;
            if (
              !transaction ||
              !candidate ||
              candidate.transactionId !== transactionId ||
              current().handoffPhase !== "prepare"
            )
              return yield* failure("not_ready");
            if (yield* handoffExpired(transaction)) {
              yield* rollback("timeout");
              return yield* failure("timeout");
            }
            if (!ready) return yield* failure("not_connected");
            transaction.requestId = messageId();
            transaction.awaitingOutcome = true;
            transaction.autoplay = autoplay ?? candidate.snapshot.isPlaying;
            yield* update({ handoffPhase: "commit" });
            yield* setDeadline(transaction, handoffTimeout);
            yield* send(
              "target_ready",
              {
                transactionId,
                generation: candidate.generation,
                snapshotRevision: candidate.snapshotRevision,
                sourceDeviceId: candidate.sourceDeviceId,
                sessionId: candidate.sessionId,
              },
              transaction.requestId,
            ).pipe(Effect.ignore);
          }),
        ),
      relinquish: (transactionId: string, snapshot: PlaybackSnapshot) =>
        mutations.withPermit(
          Effect.gen(function* () {
            if (
              handoff?.role !== "source" ||
              handoff.transactionId !== transactionId ||
              current().handoffPhase !== "prepare_relinquish" ||
              snapshot.isPlaying ||
              snapshot.sessionId !== handoff.rollbackSnapshot?.sessionId ||
              snapshot.logicalPlaybackSessionId !==
                handoff.rollbackSnapshot.logicalPlaybackSessionId
            )
              return yield* failure("not_ready");
            if (yield* handoffExpired(handoff)) {
              yield* rollback("timeout");
              return yield* failure("timeout");
            }
            if (!ready) return yield* failure("not_connected");
            const relinquished = yield* setEpisodeOwnership(accountScope, snapshot, "relinquishing").pipe(
              Effect.mapError(() => failure("not_ready")),
            );
            handoff.relinquishedSnapshot = relinquished;
            handoff.requestId = messageId();
            handoff.awaitingOutcome = true;
            yield* update({ handoffPhase: "relinquish" });
            yield* send(
              "relinquish_ack",
              { transactionId, snapshot: relinquished },
              handoff.requestId,
            ).pipe(Effect.ignore);
          }),
        ),
      cancelHandoff: (transactionId: string | null) =>
        mutations.withPermit(
          Effect.suspend(() => {
            if (
              !handoff ||
              handoff.transactionId !== transactionId ||
              current().handoffPhase === "commit" ||
              current().handoffPhase === "relinquish"
            )
              return Effect.fail(failure("not_ready"));
            return rollback("not_ready");
          }),
        ),
    };
  });
}

type Runtime = Effect.Success<ReturnType<typeof makeAccountCoordination>>;

const makeCoordinationService = (setEpisodeOwnership: SetEpisodeOwnership) => Effect.gen(function* () {
  const session = yield* SessionScope;
  const http = yield* HostHttp;
  const ws = yield* HostWebSocket;
  const secure = yield* HostSecureStorage;
  const sql = yield* CoreSqlClient;
  const accounts = new WeakMap<Scope.Scope, Runtime>();
  const initialize = yield* Semaphore.make(1);

  function withRuntime<A, E>(use: (runtime: Runtime) => Effect.Effect<A, E>) {
    return session
      .withAccount((credentials, scope) =>
        initialize
          .withPermit(
            Effect.gen(function* () {
              const existing = accounts.get(scope);
              if (existing) return existing;
              const runtime = yield* makeAccountCoordination(
                credentials,
                scope,
                http,
                ws,
                secure,
                sql,
                setEpisodeOwnership,
              );
              accounts.set(scope, runtime);
              return runtime;
            }),
          )
          .pipe(Effect.flatMap(use)),
      )
      .pipe(
        Effect.catchTag("SessionError", () =>
          Effect.fail(failure("not_signed_in")),
        ),
      );
  }

  function watch<A, E>(select: (runtime: Runtime) => Stream.Stream<A, E>) {
    return Stream.unwrap(
      withRuntime((runtime) =>
        Effect.succeed(
          select(runtime).pipe(
            Stream.interruptWhen(Deferred.await(runtime.closed)),
          ),
        ),
      ),
    );
  }

  return {
    getState: withRuntime((runtime) => runtime.getState),
    controlDevice: (targetDeviceId: string | null) => withRuntime((runtime) => runtime.controlDevice(targetDeviceId)),
    refreshDevices: withRuntime((runtime) => runtime.refreshDevices),
    renameDevice: (id: string, name: string) => withRuntime((runtime) => runtime.renameDevice(id, name)),
    revokeDevice: (id: string) => withRuntime((runtime) => runtime.revokeDevice(id)),
    forgetDevice: withRuntime((runtime) => runtime.forgetDevice),
    deleteAccount: withRuntime((runtime) => runtime.deleteAccount),
    watchState: watch((runtime) => runtime.watchState),
    watchEvents: watch((runtime) => runtime.watchEvents),
    getAlbumTrackCovers: withRuntime((runtime) => runtime.getAlbumTrackCovers),
    watchAlbumTrackCovers: watch((runtime) => runtime.watchAlbumTrackCovers),
    setAlbumTrackCover: (albumId: string, enabled: boolean) =>
      withRuntime((runtime) => runtime.setAlbumTrackCover(albumId, enabled)),
    getShuffleExclusions: withRuntime(
      (runtime) => runtime.getShuffleExclusions,
    ),
    watchShuffleExclusions: watch((runtime) => runtime.watchShuffleExclusions),
    setShuffleExclusions: (
      kind: CoordinationShuffleExclusionKind,
      ids: readonly string[],
      enabled: boolean,
    ) =>
      withRuntime((runtime) =>
        runtime.setShuffleExclusions(kind, ids, enabled),
      ),
    watchHistory: watch((runtime) => runtime.watchHistory),
    importHistory: (input: CoordinationHistoryImport) =>
      withRuntime((runtime) => runtime.importHistory(input)),
    addHistory: (entry: CoordinationHistoryEntry) =>
      withRuntime((runtime) => runtime.addHistory(entry)),
    removeHistory: (eventIds: readonly string[]) =>
      withRuntime((runtime) => runtime.removeHistory(eventIds)),
    clearHistory: withRuntime((runtime) => runtime.clearHistory),
    replaceHistorySongs: (songs: readonly CoordinationHistorySong[]) =>
      withRuntime((runtime) => runtime.replaceHistorySongs(songs)),
    setHistoryLimit: (limit: number) =>
      withRuntime((runtime) => runtime.setHistoryLimit(limit)),
    connect: (input: CoordinationConnectInput) =>
      withRuntime((runtime) => runtime.connect(input)),
    disconnect: withRuntime((runtime) => runtime.disconnect),
    withdrawSnapshot: withRuntime((runtime) => runtime.withdrawSnapshot),
    publishSnapshot: (snapshot: PlaybackSnapshot) =>
      withRuntime((runtime) => runtime.publishSnapshot(snapshot)),
    acknowledgeCommand: (messageId: string, succeeded: boolean) =>
      withRuntime((runtime) =>
        runtime.acknowledgeCommand(messageId, succeeded),
      ),
    sendCommand: (
      targetDeviceId: string,
      expectedGeneration: number,
      command: RemoteCommand,
    ) =>
      withRuntime((runtime) =>
        runtime.sendCommand(targetDeviceId, expectedGeneration, command),
      ),
    requestHandoff: (
      sourceDeviceId: string,
      expectedGeneration: number,
      expectedSnapshotRevision: number,
    ) =>
      withRuntime((runtime) =>
        runtime.requestHandoff(
          sourceDeviceId,
          expectedGeneration,
          expectedSnapshotRevision,
        ),
      ),
    targetReady: (transactionId: string, autoplay?: boolean) =>
      withRuntime((runtime) => runtime.targetReady(transactionId, autoplay)),
    relinquish: (transactionId: string, snapshot: PlaybackSnapshot) =>
      withRuntime((runtime) => runtime.relinquish(transactionId, snapshot)),
    cancelHandoff: (transactionId: string | null) =>
      withRuntime((runtime) => runtime.cancelHandoff(transactionId)),
  };
});

export class CoordinationService extends Context.Service<
  CoordinationService,
  Effect.Success<ReturnType<typeof makeCoordinationService>>
>()("@aonsoku/core/CoordinationService") {
  static layer = Layer.effect(CoordinationService, makeCoordinationService((_, snapshot) => Effect.succeed(snapshot)));

  static layerWithEpisodeOwnership(setEpisodeOwnership: SetEpisodeOwnership) {
    return Layer.effect(CoordinationService, makeCoordinationService(setEpisodeOwnership));
  }
}
