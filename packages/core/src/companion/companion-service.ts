import {
  Context,
  Duration,
  Effect,
  Layer,
  Option,
  Schedule,
  Schema,
  Stream,
} from "effect";
import {
  type HostError,
  HostHttp,
  HostSecureStorage,
  HostUpload,
  HostWebSocket,
  type HostWebSocketEvent,
} from "../host/index.ts";
import {
  CompanionClientCode,
  type CompanionConnection,
  type CompanionFailure,
  type CompanionRequest,
  clientFailure,
  companionApi,
  companionBody,
  companionHeaders,
  companionPaths,
  companionSocketUrl,
  companionUrl,
  normalizeCompanionUrl,
  readCompanionResponse,
} from "./api.ts";
import { applyRunEvent, isFinishedRun } from "./helpers.ts";
import { CompanionRunEvent } from "./models.ts";
import {
  type CompanionConnectionInfo,
  CompanionError,
  type CompanionRunUpdate,
  toNativeRun,
} from "./native.ts";
import { companionPreviewPath } from "./preview-song.ts";

/**
 * Secure-storage key of the connection (`{ url, token }` JSON). The
 * connection belongs to the device, as on the web: signing in to another
 * Subsonic account keeps it.
 */
export const COMPANION_CREDENTIAL_KEY = "companion.connection.v1";

/** Answers larger than this are refused rather than decoded. */
const MAX_RESPONSE_CHARS = 8 * 1024 * 1024;
const MAX_EVENT_CHARS = 1024 * 1024;

const StoredConnection = Schema.Struct({
  url: Schema.String,
  token: Schema.String,
});
const decodeStored = Schema.decodeUnknownOption(
  Schema.fromJsonString(StoredConnection),
);
const decodeEvent = Schema.decodeUnknownOption(
  Schema.fromJsonString(CompanionRunEvent),
);

export function companionError(failure: CompanionFailure): CompanionError {
  return new CompanionError({
    code: failure.code,
    message: failure.message,
    status: failure.status,
    detailsJson:
      Object.keys(failure.details).length > 0
        ? JSON.stringify(failure.details)
        : null,
  });
}

const fail = (code: string, message: string) =>
  companionError(clientFailure(code, message));

function transportError(error: HostError): CompanionError {
  switch (error.kind) {
    case "timeout":
      return fail(
        CompanionClientCode.timeout,
        "The Companion Server timed out",
      );
    case "loginRequired":
    case "approvalRequired":
      return fail(
        CompanionClientCode.network,
        "Tailscale must be signed in to reach the Companion Server",
      );
    default:
      return fail(
        CompanionClientCode.network,
        "Could not reach the Companion Server",
      );
  }
}

const storageError = () =>
  fail(CompanionClientCode.storage, "Could not read the saved connection");

/**
 * The connection saved on this device, or null when none is. Companion
 * requests (through `CompanionService`, which keeps it in memory) and
 * preview playback (`companionPreviewStreamUrl`) both read it here.
 */
export function readCompanionConnection(
  secure: HostSecureStorage["Service"],
): Effect.Effect<CompanionConnection | null, CompanionError> {
  return secure.get(COMPANION_CREDENTIAL_KEY).pipe(
    Effect.mapError(storageError),
    Effect.map((text) => {
      const value = text === null ? Option.none() : decodeStored(text);
      return Option.isSome(value) ? value.value : null;
    }),
  );
}

const ORIGIN = /^https?:\/\/[^/?#]+/i;

/**
 * `companionMediaUrl` (api.ts) for the QuickJS core, which has no `URL`
 * global, so that one cannot run here: the same URL for the server's own
 * paths (`/v1/…`), protocol-relative and absolute URLs, and the token only
 * on the server's own origin. Null when the saved address is unusable.
 */
function companionCoreMediaUrl(
  connection: CompanionConnection,
  path: string,
): string | null {
  const base = normalizeCompanionUrl(connection.url);
  const origin = ORIGIN.exec(base)?.[0];
  if (!origin) return null;
  const url = /^[a-z][a-z\d+.-]*:/i.test(path)
    ? path
    : path.startsWith("//")
      ? `${origin.slice(0, origin.indexOf("//"))}${path}`
      : path.startsWith("/")
        ? `${origin}${path}`
        : `${base}/${path}`;
  const target = ORIGIN.exec(url)?.[0];
  if (
    !connection.token ||
    !target ||
    normalizeCompanionUrl(target) !== origin
  ) {
    return url;
  }
  const hashAt = url.indexOf("#");
  const head = hashAt < 0 ? url : url.slice(0, hashAt);
  const fragment = hashAt < 0 ? "" : url.slice(hashAt);
  const queryAt = head.indexOf("?");
  const params =
    queryAt < 0
      ? []
      : head
          .slice(queryAt + 1)
          .split("&")
          .filter((param) => param && !/^token(=|$)/.test(param));
  params.push(`token=${encodeURIComponent(connection.token)}`);
  const resource = queryAt < 0 ? head : head.slice(0, queryAt);
  return `${resource}?${params.join("&")}${fragment}`;
}

/**
 * The URL the host player loads for a Companion preview song: the media
 * path in its ID on this device's saved connection, with the token. It is
 * built only when the player loads or preloads the song and goes nowhere
 * else. Null when the ID is no preview or no usable connection is saved.
 */
export function companionPreviewStreamUrl(
  secure: HostSecureStorage["Service"],
  songId: string,
): Effect.Effect<string | null, CompanionError> {
  const path = companionPreviewPath(songId);
  if (path === null) return Effect.succeed(null);
  return Effect.map(readCompanionConnection(secure), (connection) =>
    connection?.url ? companionCoreMediaUrl(connection, path) : null,
  );
}

/** Reconnects a dropped run socket a few times; any event resets it. */
const reconnect = Schedule.exponential("1 second").pipe(
  Schedule.modifyDelay(({ duration }) =>
    Effect.succeed(Duration.min(duration, Duration.seconds(15))),
  ),
  Schedule.upTo({ times: 8 }),
);

export interface CompanionUploadFile {
  readonly path: string;
  readonly name: string;
  readonly mimeType: string | null;
}

const makeCompanionService = Effect.gen(function* () {
  const http = yield* HostHttp;
  const ws = yield* HostWebSocket;
  const secure = yield* HostSecureStorage;
  const upload = yield* HostUpload;
  // undefined: not read yet; null: none saved.
  let cached: CompanionConnection | null | undefined;

  const stored = Effect.suspend(() =>
    cached !== undefined
      ? Effect.succeed(cached)
      : Effect.map(readCompanionConnection(secure), (value) => {
          cached = value;
          return value;
        }),
  );

  const connection = Effect.flatMap(stored, (value) =>
    value?.url
      ? Effect.succeed(value)
      : Effect.fail(
          fail(
            CompanionClientCode.notConfigured,
            "No Companion Server is set up",
          ),
        ),
  );

  const info = (
    value: CompanionConnection | null,
  ): CompanionConnectionInfo => ({
    url: value?.url || null,
    hasToken: Boolean(value?.token),
    credentialKey: COMPANION_CREDENTIAL_KEY,
  });

  const read = <A>(
    request: CompanionRequest<A>,
    status: number,
    body: string,
  ): Effect.Effect<A, CompanionError> => {
    if (body.length > MAX_RESPONSE_CHARS) {
      return Effect.fail(
        companionError({
          status,
          code: CompanionClientCode.invalidResponse,
          message: "The answer is too large",
          details: {},
        }),
      );
    }
    const result = readCompanionResponse(request, status, body);
    return result.ok
      ? Effect.succeed(result.value)
      : Effect.fail(companionError(result.failure));
  };

  const request = <A>(
    request: CompanionRequest<A>,
  ): Effect.Effect<A, CompanionError> =>
    Effect.gen(function* () {
      const conn = yield* connection;
      const response = yield* http
        .httpRequest({
          method: request.method,
          url: companionUrl(conn.url, request.path),
          headers: companionHeaders(conn, request),
          body: companionBody(request),
          timeoutMs: request.timeoutMs,
          idempotent: request.idempotent,
        })
        .pipe(Effect.mapError(transportError));
      return yield* read(request, response.status, response.body);
    });

  const uploadFile = <A>(
    request: CompanionRequest<A>,
    file: CompanionUploadFile,
  ): Effect.Effect<A, CompanionError> =>
    Effect.gen(function* () {
      const conn = yield* connection;
      const { "Content-Type": _json, ...headers } = companionHeaders(
        conn,
        request,
      );
      const response = yield* upload
        .uploadFile({
          method: request.method,
          url: companionUrl(conn.url, request.path),
          headers,
          fieldName: "file",
          filePath: file.path,
          fileName: file.name,
          mimeType: file.mimeType,
          timeoutMs: request.timeoutMs,
        })
        .pipe(
          Effect.mapError(transportError),
          // The host did not mount the upload port.
          Effect.catchDefect(() =>
            Effect.fail(
              fail(
                CompanionClientCode.unsupported,
                "Uploading plugin archives is not supported on this device",
              ),
            ),
          ),
        );
      return yield* read(request, response.status, response.body);
    });

  /**
   * The run, then the whole run again after every change, plus log lines,
   * over the server's run-events WebSocket. Ends when the run is finished
   * or deleted. A dropped socket reconnects; the server then replays its
   * snapshot, and lines already sent are skipped.
   */
  const watchRun = (
    runId: string,
  ): Stream.Stream<CompanionRunUpdate, CompanionError> =>
    Stream.unwrap(
      Effect.gen(function* () {
        const conn = yield* connection;
        const initial = yield* request(companionApi.run(runId));
        const first = Stream.make<CompanionRunUpdate[]>({
          _tag: "run",
          run: toNativeRun(initial),
        });
        if (isFinishedRun(initial.status)) return first;

        let latest = initial;
        let latestJson = JSON.stringify(initial);
        // Log lines arrive in time order; the snapshot replays them all.
        let lastLogTs = "";
        let logsAtLastTs = 0;
        let replayedAtTs = 0;
        const isNewLog = (ts: string) => {
          if (ts < lastLogTs) return false;
          if (ts === lastLogTs) {
            replayedAtTs += 1;
            if (replayedAtTs <= logsAtLastTs) return false;
            logsAtLastTs = replayedAtTs;
            return true;
          }
          lastLogTs = ts;
          logsAtLastTs = 1;
          replayedAtTs = 1;
          return true;
        };

        const apply = (
          payload: string,
        ): Effect.Effect<CompanionRunUpdate[]> => {
          if (payload.length > MAX_EVENT_CHARS) return Effect.succeed([]);
          const decoded = decodeEvent(payload);
          // Keep-alives and event types this client does not know.
          if (Option.isNone(decoded)) return Effect.succeed([]);
          const value = decoded.value;
          if (value.type === "step.log") {
            const { stepId, stream, line, ts } = value.data;
            return Effect.succeed(
              isNewLog(ts) ? [{ _tag: "log", stepId, stream, line, ts }] : [],
            );
          }
          const next = applyRunEvent(latest, value);
          // Status changes bring fields events do not carry (errors, times).
          const full =
            value.type === "run.updated" && value.data.status !== latest.status
              ? request(companionApi.run(runId)).pipe(
                  Effect.orElseSucceed(() => next),
                )
              : Effect.succeed(next);
          return Effect.map(full, (updated): CompanionRunUpdate[] => {
            const json = JSON.stringify(updated);
            if (json === latestJson) return [];
            latest = updated;
            latestJson = json;
            return [{ _tag: "run", run: toNativeRun(updated) }];
          });
        };

        const socket = Stream.suspend(() => {
          replayedAtTs = 0;
          return ws.connect({
            url: companionSocketUrl(
              conn.url,
              companionPaths.runEventsSocket(runId),
            ),
            headers: conn.token
              ? { Authorization: `Bearer ${conn.token}` }
              : {},
          });
        }).pipe(
          Stream.mapError(transportError),
          // 1000: the run was deleted, or the server ended the stream.
          Stream.takeWhile(
            (event) => !(event._tag === "closed" && event.code === 1000),
          ),
          Stream.mapEffect((event) =>
            event._tag === "closed"
              ? Effect.fail(
                  fail(CompanionClientCode.network, "The run stream closed"),
                )
              : event._tag === "error"
                ? Effect.fail(transportError({ kind: event.kind } as HostError))
                : Effect.succeed(event),
          ),
          Stream.filter(
            (
              event,
            ): event is Extract<HostWebSocketEvent, { _tag: "message" }> =>
              event._tag === "message",
          ),
          // Any message, keep-alives too, resets the reconnect schedule.
          Stream.retry(reconnect),
          Stream.mapEffect((event) => apply(event.payload)),
          Stream.flattenIterable,
        );
        return Stream.concat(first, socket).pipe(
          Stream.takeUntil(
            (update) =>
              update._tag === "run" && isFinishedRun(update.run.status),
          ),
        );
      }),
    );

  return {
    connection: Effect.map(stored, info),
    setConnection: (url: string, token: string | null) =>
      Effect.gen(function* () {
        const normalized = normalizeCompanionUrl(url);
        if (!normalized) {
          return yield* Effect.fail(
            fail(
              "INVALID_INPUT",
              "Enter the server address, like http://nas.local:4545",
            ),
          );
        }
        const previous = yield* stored;
        const next = {
          url: normalized,
          token: token === null ? (previous?.token ?? "") : token.trim(),
        };
        yield* secure
          .set(COMPANION_CREDENTIAL_KEY, JSON.stringify(next))
          .pipe(Effect.mapError(storageError));
        cached = next;
        return info(next);
      }),
    clearConnection: Effect.gen(function* () {
      yield* secure
        .delete(COMPANION_CREDENTIAL_KEY)
        .pipe(Effect.mapError(storageError));
      cached = null;
    }),
    request,
    uploadFile,
    watchRun,
  };
});

export class CompanionService extends Context.Service<
  CompanionService,
  Effect.Success<typeof makeCompanionService>
>()("@aonsoku/core/CompanionService") {
  static readonly layer = Layer.effect(CompanionService, makeCompanionService);
}
