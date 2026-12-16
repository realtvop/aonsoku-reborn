import { Schema } from "effect";

export const OfflineErrorKind = Schema.Literals([
  "storage",
  "network",
  "cancelled",
  "invalidInput",
  "insufficientSpace",
  "notSignedIn",
  "notFound",
]);
export type OfflineErrorKind = typeof OfflineErrorKind.Type;

export class OfflineError extends Schema.TaggedError<OfflineError>()(
  "OfflineError",
  { kind: OfflineErrorKind },
) {}

export const DownloadPriority = Schema.Literals([
  "playing",
  "explicit",
  "smart",
  "lru",
]);
export type DownloadPriority = typeof DownloadPriority.Type;

export const downloadPrecedence: Readonly<Record<DownloadPriority, number>> = {
  playing: 0,
  explicit: 1,
  smart: 2,
  lru: 3,
};

export const DownloadStatus = Schema.Literals([
  "queued",
  "downloading",
  "pausedMetered",
  "completed",
  "failed",
  "cancelled",
]);
export type DownloadStatus = typeof DownloadStatus.Type;

const enqueueFields = {
  songId: Schema.String,
  priority: DownloadPriority,
  mimeType: Schema.NullOr(Schema.String),
  format: Schema.NullOr(Schema.String),
  maxBitRate: Schema.NullOr(Schema.Int),
};

export const OfflineEnqueueRequest = Schema.Struct(enqueueFields);
export type OfflineEnqueueRequest = typeof OfflineEnqueueRequest.Type;

export const OfflineDownloadEntry = Schema.Struct({
  ...enqueueFields,
  status: DownloadStatus,
  errorKind: Schema.NullOr(OfflineErrorKind),
});
export type OfflineDownloadEntry = typeof OfflineDownloadEntry.Type;

// Byte counts and timestamps are canonical non-negative Int64 decimal strings.
export const CachedSongFile = Schema.Struct({
  songId: Schema.String,
  localPath: Schema.String,
  sizeBytes: Schema.String,
  mimeType: Schema.String,
  lastAccessedAtMs: Schema.String,
  pinned: Schema.Boolean,
});
export type CachedSongFile = typeof CachedSongFile.Type;

export const OfflinePolicy = Schema.Struct({
  maxCacheBytes: Schema.String,
  allowMeteredSmartDownloads: Schema.Boolean,
  allowMeteredExplicitDownloads: Schema.Boolean,
  /** Songs transferred at once, 1 to 8. A host without the setting omits it. */
  maxConcurrentDownloads: Schema.optional(Schema.Int),
  /**
   * Keeps played songs on a metered connection too. A host whose player keeps
   * the bytes it streamed sets it: the copy then needs no second transfer.
   */
  allowMeteredStreamFill: Schema.optional(Schema.Boolean),
});
export type OfflinePolicy = typeof OfflinePolicy.Type;

export const OfflineStateSnapshot = Schema.Struct({
  downloads: Schema.Array(OfflineDownloadEntry),
  cachedCount: Schema.Int,
  totalCachedBytes: Schema.String,
  freeDiskBytes: Schema.NullOr(Schema.String),
  online: Schema.Boolean,
  metered: Schema.Boolean,
  policy: OfflinePolicy,
  cachedSongs: Schema.optional(Schema.Array(Schema.Struct({
    songId: Schema.String,
    sizeBytes: Schema.String,
    lastAccessedAtMs: Schema.String,
    priority: DownloadPriority,
  }))),
  progress: Schema.optional(Schema.Record(Schema.String, Schema.Finite)),
});
export type OfflineStateSnapshot = typeof OfflineStateSnapshot.Type;
