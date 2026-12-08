import type { TrackMetadata } from "../workflow/types";

export type ProviderStatus = "healthy" | "degraded" | "unavailable";

export interface ProviderInfo {
  id: string;
  name: string;
  supportsSearch: boolean;
  supportsInstantPreview: boolean;
  supportsDownload: boolean;
  requiresServices: string[];
  status: ProviderStatus;
  /**
   * `bundled`: a plugin shipped with the server (`companion-server/plugins`,
   * e.g. yt-dlp); `plugin`: installed in `${DATA_DIR}/plugins`; `builtin`:
   * registered in code (tests and embedders).
   */
  kind: "builtin" | "bundled" | "plugin";
  message?: string | null;
}

export type SearchType = "track" | "album" | "playlist";

export interface SearchItem {
  externalId: string;
  type: SearchType;
  title: string;
  artist: string | null;
  album: string | null;
  durationSec: number | null;
  /** Upstream artwork URL; the API rewrites it to the artwork proxy. */
  artworkUrl: string | null;
  sourceUrl: string | null;
  qualityHint: string | null;
  supportsInstantPreview: boolean;
}

/** A playable media location returned by a provider. */
export type MediaLocation =
  | { url: string; headers?: Record<string, string>; mimeType?: string }
  | { path: string; mimeType?: string };

export interface DownloadedFile {
  path: string;
  metadata?: TrackMetadata;
  externalId?: string;
  sourceUrl?: string;
  /** Optional remote artwork to attach to the staged artifact. */
  artworkUrl?: string;
}

export interface DownloadContext {
  params: Record<string, unknown>;
  workDir: string;
  services: Record<string, { url: string }>;
  signal: AbortSignal;
  log: (stream: "stdout" | "stderr", line: string) => void;
  progress: (percent: number) => void;
}

export interface Provider {
  readonly id: string;
  readonly recommendedWorkflowId: string | null;
  info(): ProviderInfo;
  /** Called once at startup and then periodically. */
  refreshHealth(): Promise<void>;
  search(
    query: string,
    options: { type: SearchType; limit: number; signal: AbortSignal },
  ): Promise<SearchItem[]>;
  preview(externalId: string, signal: AbortSignal): Promise<MediaLocation>;
  artwork(
    externalId: string,
    signal: AbortSignal,
  ): Promise<MediaLocation | null>;
  download(context: DownloadContext): Promise<DownloadedFile[]>;
  dispose(): void;
}
