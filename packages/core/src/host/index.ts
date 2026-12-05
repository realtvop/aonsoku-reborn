import { Context, Effect, Layer, Schema, Stream } from "effect";
import { Rpc, RpcClient, RpcGroup } from "effect/rpc";
import {
  HostDownloadEvent,
  HostDownloadRequest,
  HostError,
  HostErrorKind,
  HostHeaders,
  HostHttp,
  HostHttpRequestRpc,
} from "./http.ts";

export {
  HostDownloadEvent,
  HostDownloadRequest,
  HostError,
  HostHttp,
  HostHttpRequest,
  HostHttpResponse,
} from "./http.ts";

export const HostWebSocketRequest = Schema.Struct({
  url: Schema.String,
  headers: HostHeaders,
});
export type HostWebSocketRequest = typeof HostWebSocketRequest.Type;

export const HostWebSocketEvent = Schema.Union([
  Schema.TaggedStruct("open", { connectionId: Schema.String }),
  Schema.TaggedStruct("message", { payload: Schema.String }),
  Schema.TaggedStruct("closed", {
    code: Schema.Int,
    reason: Schema.String,
  }),
  Schema.TaggedStruct("error", { kind: HostErrorKind }),
]);
export type HostWebSocketEvent = typeof HostWebSocketEvent.Type;

const WebSocketSend = Schema.Struct({
  connectionId: Schema.String,
  payload: Schema.String,
});
const WebSocketClose = Schema.Struct({
  connectionId: Schema.String,
  code: Schema.Int,
  reason: Schema.String,
});

export class HostWebSocket extends Context.Service<
  HostWebSocket,
  {
    /** Interrupting the stream closes its connection on the host. */
    readonly connect: (
      request: HostWebSocketRequest,
    ) => Stream.Stream<HostWebSocketEvent, HostError>;
    readonly send: (
      request: typeof WebSocketSend.Type,
    ) => Effect.Effect<void, HostError>;
    readonly close: (
      request: typeof WebSocketClose.Type,
    ) => Effect.Effect<void, HostError>;
  }
>()("@aonsoku/core/HostWebSocket") {}

export class HostSecureStorage extends Context.Service<
  HostSecureStorage,
  {
    readonly get: (key: string) => Effect.Effect<string | null, HostError>;
    readonly set: (
      key: string,
      value: string,
    ) => Effect.Effect<void, HostError>;
    readonly delete: (key: string) => Effect.Effect<void, HostError>;
  }
>()("@aonsoku/core/HostSecureStorage") {}

// Swift and Kotlin verify the same canonical representation at the SQLite boundary.
const sqlInt64Pattern = /^(?:0|-?[1-9][0-9]{0,18})$/;
export function isSqlInt64(value: string): boolean {
  if (!sqlInt64Pattern.test(value)) return false;
  const negative = value.startsWith("-");
  const digits = negative ? value.slice(1) : value;
  return (
    digits.length < 19 ||
    digits <= (negative ? "9223372036854775808" : "9223372036854775807")
  );
}

export const SqlValue = Schema.Union([
  Schema.TaggedStruct("null", {}),
  Schema.TaggedStruct("int", { value: Schema.String }),
  Schema.TaggedStruct("real", { value: Schema.Finite }),
  Schema.TaggedStruct("text", { value: Schema.String }),
  Schema.TaggedStruct("blobBase64", { value: Schema.String }),
]);
export type SqlValue = typeof SqlValue.Type;

export const SqlStatement = Schema.Struct({
  sql: Schema.String,
  params: Schema.Array(SqlValue),
});
export type SqlStatement = typeof SqlStatement.Type;

export const SqlExecuteResult = Schema.Struct({
  rowsAffected: Schema.Int,
  lastInsertRowId: Schema.NullOr(Schema.String),
});
export type SqlExecuteResult = typeof SqlExecuteResult.Type;

export const SqlQueryResult = Schema.Struct({
  columns: Schema.Array(Schema.String),
  rows: Schema.Array(Schema.Array(SqlValue)),
});
export type SqlQueryResult = typeof SqlQueryResult.Type;

export class HostSql extends Context.Service<
  HostSql,
  {
    readonly execute: (
      statement: SqlStatement,
    ) => Effect.Effect<SqlExecuteResult, HostError>;
    readonly query: (
      statement: SqlStatement,
    ) => Effect.Effect<SqlQueryResult, HostError>;
    /** The host commits all statements together or rolls them all back. */
    readonly withTransaction: (
      statements: readonly SqlStatement[],
    ) => Effect.Effect<readonly SqlExecuteResult[], HostError>;
  }
>()("@aonsoku/core/HostSql") {}

export const HostCoreRpcs = RpcGroup.make(
  HostHttpRequestRpc,
  Rpc.make("Host.downloadToFile", {
    payload: HostDownloadRequest,
    success: HostDownloadEvent,
    error: HostError,
    stream: true,
  }),
  Rpc.make("Host.wsConnect", {
    payload: HostWebSocketRequest,
    success: HostWebSocketEvent,
    error: HostError,
    stream: true,
  }),
  Rpc.make("Host.wsSend", { payload: WebSocketSend, error: HostError }),
  Rpc.make("Host.wsClose", { payload: WebSocketClose, error: HostError }),
  Rpc.make("Host.secureGet", {
    payload: { key: Schema.String },
    success: Schema.NullOr(Schema.String),
    error: HostError,
  }),
  Rpc.make("Host.secureSet", {
    payload: { key: Schema.String, value: Schema.String },
    error: HostError,
  }),
  Rpc.make("Host.secureDelete", {
    payload: { key: Schema.String },
    error: HostError,
  }),
  Rpc.make("Host.sqlExecute", {
    payload: SqlStatement,
    success: SqlExecuteResult,
    error: HostError,
  }),
  Rpc.make("Host.sqlQuery", {
    payload: SqlStatement,
    success: SqlQueryResult,
    error: HostError,
  }),
  Rpc.make("Host.sqlTransaction", {
    payload: { statements: Schema.Array(SqlStatement) },
    success: Schema.Array(SqlExecuteResult),
    error: HostError,
  }),
);

function hostError(error: unknown): HostError {
  return error instanceof HostError ? error : new HostError({ kind: "other" });
}

function validateSql<A>(
  value: A,
  valid: (value: A) => boolean,
): Effect.Effect<A, HostError> {
  return valid(value)
    ? Effect.succeed(value)
    : Effect.fail(new HostError({ kind: "other" }));
}

function validSqlValue(value: SqlValue) {
  return value._tag !== "int" || isSqlInt64(value.value);
}

function validSqlStatement(statement: SqlStatement) {
  return statement.params.every(validSqlValue);
}

function validExecuteResult(result: SqlExecuteResult) {
  return result.lastInsertRowId === null || isSqlInt64(result.lastInsertRowId);
}

// The core endpoint of the duplex protocol supplies the channel 1 client.
export const layerCoreHostBridge = Layer.effectContext(
  Effect.gen(function* () {
    const host = yield* RpcClient.make(HostCoreRpcs);
    return Context.make(HostHttp, {
      httpRequest: (request) =>
        Effect.mapError(host["Host.httpRequest"](request), hostError),
      downloadToFile: (request) =>
        Stream.mapError(host["Host.downloadToFile"](request), hostError),
    }).pipe(
      Context.add(HostWebSocket, {
        connect: (request) =>
          Stream.mapError(host["Host.wsConnect"](request), hostError),
        send: (request) =>
          Effect.mapError(host["Host.wsSend"](request), hostError),
        close: (request) =>
          Effect.mapError(host["Host.wsClose"](request), hostError),
      }),
      Context.add(HostSecureStorage, {
        get: (key) =>
          Effect.mapError(host["Host.secureGet"]({ key }), hostError),
        set: (key, value) =>
          Effect.mapError(host["Host.secureSet"]({ key, value }), hostError),
        delete: (key) =>
          Effect.mapError(host["Host.secureDelete"]({ key }), hostError),
      }),
      Context.add(HostSql, {
        execute: (statement) =>
          validateSql(statement, validSqlStatement).pipe(
            Effect.flatMap(host["Host.sqlExecute"]),
            Effect.flatMap((result) => validateSql(result, validExecuteResult)),
            Effect.mapError(hostError),
          ),
        query: (statement) =>
          validateSql(statement, validSqlStatement).pipe(
            Effect.flatMap(host["Host.sqlQuery"]),
            Effect.flatMap((result) =>
              validateSql(result, ({ rows }) =>
                rows.every((row) => row.every(validSqlValue)),
              ),
            ),
            Effect.mapError(hostError),
          ),
        withTransaction: (statements) =>
          validateSql(statements, (batch) =>
            batch.every(validSqlStatement),
          ).pipe(
            Effect.flatMap((batch) =>
              host["Host.sqlTransaction"]({ statements: batch }),
            ),
            Effect.flatMap((results) =>
              validateSql(results, (batch) => batch.every(validExecuteResult)),
            ),
            Effect.mapError(hostError),
          ),
      }),
    );
  }),
);
