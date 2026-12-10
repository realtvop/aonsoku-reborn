import { Context, type Effect, Schema } from "effect";
import { Rpc, RpcGroup } from "effect/rpc";
import { HostError, HostHeaders } from "./http.ts";

/**
 * Opt-in port: a multipart upload of one local file. The HTTP port carries
 * string bodies only and the file-system port does not read contents, so
 * the host streams the file itself. Hosts that do not mount it (Android
 * today) leave it out of the dispatcher; the core then reports the feature
 * as unsupported on that device.
 */
export const HostUploadRequest = Schema.Struct({
  method: Schema.String,
  url: Schema.String,
  headers: HostHeaders,
  /** The multipart field that carries the file. */
  fieldName: Schema.String,
  /** A file the app itself placed in its temporary folder. */
  filePath: Schema.String,
  fileName: Schema.String,
  mimeType: Schema.NullOr(Schema.String),
  timeoutMs: Schema.Int,
});
export type HostUploadRequest = typeof HostUploadRequest.Type;

export const HostUploadResponse = Schema.Struct({
  status: Schema.Int,
  headers: HostHeaders,
  body: Schema.String,
});
export type HostUploadResponse = typeof HostUploadResponse.Type;

export class HostUpload extends Context.Service<
  HostUpload,
  {
    readonly uploadFile: (
      request: HostUploadRequest,
    ) => Effect.Effect<HostUploadResponse, HostError>;
  }
>()("@aonsoku/core/HostUpload") {}

export const HostUploadRpcs = RpcGroup.make(
  Rpc.make("HostUpload.uploadFile", {
    payload: HostUploadRequest,
    success: HostUploadResponse,
    error: HostError,
  }),
);
