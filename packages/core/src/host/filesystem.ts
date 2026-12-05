import { Context, type Effect, Schema } from "effect";
import { Rpc, RpcGroup } from "effect/rpc";
import { HostError } from "./http.ts";

export const HostStoragePaths = Schema.Struct({
  cacheDir: Schema.String,
  downloadsDir: Schema.String,
  tempDir: Schema.String,
  databaseDir: Schema.String,
});
export type HostStoragePaths = typeof HostStoragePaths.Type;

export const HostFileStat = Schema.Struct({
  exists: Schema.Boolean,
  isDirectory: Schema.Boolean,
  // Int64 decimal strings. The modification time is milliseconds since the Unix epoch.
  sizeBytes: Schema.String,
  modifiedAtMs: Schema.NullOr(Schema.String),
});
export type HostFileStat = typeof HostFileStat.Type;

export const HostFilePath = Schema.Struct({ path: Schema.String });
export type HostFilePath = typeof HostFilePath.Type;

export const HostFileDeleteRequest = Schema.Struct({
  path: Schema.String,
  recursive: Schema.optional(Schema.Boolean),
});
export type HostFileDeleteRequest = typeof HostFileDeleteRequest.Type;

export const HostFileTransferRequest = Schema.Struct({
  fromPath: Schema.String,
  toPath: Schema.String,
});
export type HostFileTransferRequest = typeof HostFileTransferRequest.Type;

export class HostFileSystem extends Context.Service<
  HostFileSystem,
  {
    readonly storagePaths: () => Effect.Effect<HostStoragePaths, HostError>;
    readonly stat: (
      request: HostFilePath,
    ) => Effect.Effect<HostFileStat, HostError>;
    readonly exists: (
      request: HostFilePath,
    ) => Effect.Effect<boolean, HostError>;
    readonly delete: (
      request: HostFileDeleteRequest,
    ) => Effect.Effect<void, HostError>;
    readonly atomicMove: (
      request: HostFileTransferRequest,
    ) => Effect.Effect<void, HostError>;
    /** Free space on the volume containing path, as an Int64 decimal string. */
    readonly freeBytes: (
      request: HostFilePath,
    ) => Effect.Effect<string, HostError>;
    readonly copyFile: (
      request: HostFileTransferRequest,
    ) => Effect.Effect<void, HostError>;
  }
>()("@aonsoku/core/HostFileSystem") {}

export const HostFileSystemRpcs = RpcGroup.make(
  Rpc.make("HostFileSystem.storagePaths", {
    success: HostStoragePaths,
    error: HostError,
  }),
  Rpc.make("HostFileSystem.stat", {
    payload: HostFilePath,
    success: HostFileStat,
    error: HostError,
  }),
  Rpc.make("HostFileSystem.exists", {
    payload: HostFilePath,
    success: Schema.Boolean,
    error: HostError,
  }),
  Rpc.make("HostFileSystem.delete", {
    payload: HostFileDeleteRequest,
    error: HostError,
  }),
  Rpc.make("HostFileSystem.atomicMove", {
    payload: HostFileTransferRequest,
    error: HostError,
  }),
  Rpc.make("HostFileSystem.freeBytes", {
    payload: HostFilePath,
    success: Schema.String,
    error: HostError,
  }),
  Rpc.make("HostFileSystem.copyFile", {
    payload: HostFileTransferRequest,
    error: HostError,
  }),
);
