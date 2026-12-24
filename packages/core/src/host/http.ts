import { Context, type Effect, Schema, type Stream } from "effect";
import { Rpc } from "effect/rpc";

// "connection" means the request could not be dispatched (for example DNS or
// connect failed). Use "network" if a request may already have reached the server.
export const HostErrorKind = Schema.Literals([
  "connection",
  "timeout",
  "network",
  "cancelled",
  "loginRequired",
  "approvalRequired",
  "other",
]);

export class HostError extends Schema.TaggedError<HostError>()("HostError", {
  kind: HostErrorKind,
}) {}

/**
 * The server answered a download with something other than the file: an HTTP
 * error, or a successful status whose body is not audio.
 */
export class HostDownloadRejected extends Schema.TaggedError<HostDownloadRejected>()(
  "HostDownloadRejected",
  {
    status: Schema.Int,
    /** The Retry-After header, when it gives seconds. */
    retryAfterSeconds: Schema.optional(Schema.Int),
  },
) {}

export const HostHeaders = Schema.Record(Schema.String, Schema.String);
export const HostHttpRequest = Schema.Struct({
  method: Schema.String,
  url: Schema.String,
  headers: HostHeaders,
  body: Schema.NullOr(Schema.String),
  timeoutMs: Schema.Int,
  idempotent: Schema.optional(Schema.Boolean),
});
export type HostHttpRequest = typeof HostHttpRequest.Type;

export const HostHttpResponse = Schema.Struct({
  status: Schema.Int,
  headers: HostHeaders,
  body: Schema.String,
});
export type HostHttpResponse = typeof HostHttpResponse.Type;

export const HostDownloadRequest = Schema.Struct({
  request: HostHttpRequest,
  destPath: Schema.String,
});
export type HostDownloadRequest = typeof HostDownloadRequest.Type;

export const HostDownloadEvent = Schema.Union([
  Schema.TaggedStruct("progress", {
    bytesReceived: Schema.Int,
    totalBytes: Schema.NullOr(Schema.Int),
  }),
  Schema.TaggedStruct("completed", {
    path: Schema.String,
    mimeType: Schema.NullOr(Schema.String),
  }),
]);
export type HostDownloadEvent = typeof HostDownloadEvent.Type;

export class HostHttp extends Context.Service<
  HostHttp,
  {
    readonly httpRequest: (
      request: HostHttpRequest,
    ) => Effect.Effect<HostHttpResponse, HostError>;
    readonly downloadToFile: (
      request: HostDownloadRequest,
    ) => Stream.Stream<HostDownloadEvent, HostError | HostDownloadRejected>;
    /** Acknowledge only after the transfer can no longer write to destPath. */
    readonly cancelDownload?: (
      destPath: string,
    ) => Effect.Effect<void, HostError>;
  }
>()("@aonsoku/core/HostHttp") {}

export const HostHttpRequestRpc = Rpc.make("Host.httpRequest", {
  payload: HostHttpRequest,
  success: HostHttpResponse,
  error: HostError,
});
