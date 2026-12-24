import type { SourceRelease } from "../catalog/identity";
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
  /** Kinds of item the provider has a page for (`lookup`). */
  lookup: LookupKind[];
  /** Feeds the provider serves on Explore (`feed`). */
  feeds: string[];
  /** It lists stations and plays them (`stations`, `stationNext`). */
  stations: boolean;
  /** It finds songs by their recording codes (`identify`). */
  identify: boolean;
}

export type SearchType = "track" | "album" | "playlist";
/**
 * What an item is. Artists come from feeds and pages, stations from
 * `stations`; neither from search.
 */
export type ItemType = SearchType | "artist" | "station";
export type LookupKind = "album" | "artist" | "playlist";
export const LOOKUP_KINDS: readonly LookupKind[] = [
  "album",
  "artist",
  "playlist",
];
/** The standard feeds, in Explore's order; plugins may add `x-<id>` feeds. */
export const STANDARD_FEEDS = ["for-you", "new-releases"] as const;
export const FEED_ID = /^(for-you|new-releases|x-[a-z0-9][a-z0-9-]{0,39})$/;
export type SectionLayout = "shelf" | "grid" | "list" | "chart";
/** What a section of an artist's page holds, whatever its title says. */
export const SECTION_ROLES = [
  "top-songs",
  "albums",
  "singles",
  "live",
] as const;
export type SectionRole = (typeof SECTION_ROLES)[number];

/** One item of a search, a feed section or a page. */
export interface SearchItem {
  externalId: string;
  type: ItemType;
  title: string;
  artist: string | null;
  album: string | null;
  durationSec: number | null;
  /** Upstream artwork URL; the API rewrites it to the artwork proxy. */
  artworkUrl: string | null;
  sourceUrl: string | null;
  qualityHint: string | null;
  supportsInstantPreview: boolean;
  /** The artist's own external id, when the provider has a page for it. */
  artistId: string | null;
  /** A track's album, by the album's own external id, likewise. */
  albumId?: string | null;
  /** `YYYY-MM-DD` or `YYYY`. */
  releaseDate: string | null;
  trackCount: number | null;
  /** Its number on its album, in an album's track list. */
  trackNumber: number | null;
  discNumber?: number | null;
  /** An artist or album as `identify` names it, when not by `externalId`. */
  canonicalId?: string | null;
  /** A track's album likewise. */
  canonicalAlbumId?: string | null;
  /** A short editorial note. */
  description: string | null;
  /** A track's recording code, when the provider knows it. */
  isrc?: string | null;
}

export interface FeedSection {
  /** Unique within its answer. */
  id: string;
  title: string;
  subtitle: string | null;
  layout: SectionLayout;
  role?: SectionRole | null;
  items: SearchItem[];
  /** The cursor of its See all page, or null when it has none. */
  more: string | null;
}

export interface FeedPage {
  /** The feed's own name; null uses the standard feed's. */
  title: string | null;
  sections: FeedSection[];
  nextCursor: string | null;
}

export interface LookupPage {
  item: SearchItem;
  sections: FeedSection[];
}

/** How the listener took a station track. */
export type StationSignal = "more" | "less" | "skip";

export interface StationFeedback {
  externalId: string;
  signal: StationSignal;
}

export interface StationTracks {
  tracks: SearchItem[];
  /** The plugin's own state for its next call; null when it keeps none. */
  session: string | null;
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
  /** The recording's code; without one, that of the listed song is used. */
  isrc?: string;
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
  /**
   * The provider that plays and downloads this one's items, under the same
   * external ids; null or absent when it does so itself.
   */
  readonly mediaFrom?: string | null;
  /** Changes when the provider restarts with new settings. */
  readonly generation?: number;
  info(): ProviderInfo;
  /** Its icon as a PNG, or null when it has none. */
  icon?(): Promise<Uint8Array | null>;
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
  /** For providers whose info lists the feed. */
  feed?(
    feed: string,
    options: { cursor: string | null; limit: number; signal: AbortSignal },
  ): Promise<FeedPage>;
  /** For providers whose info has `stations`. */
  stations?(signal: AbortSignal): Promise<SearchItem[]>;
  stationNext?(
    stationId: string,
    options: {
      session: string | null;
      history: string[];
      feedback: StationFeedback[];
      limit: number;
      signal: AbortSignal;
    },
  ): Promise<StationTracks>;
  /** The releases of recordings by ISRC, for providers with `identify`. */
  identify?(
    isrcs: string[],
    signal: AbortSignal,
  ): Promise<Map<string, SourceRelease[]>>;
  /** For providers whose info lists the kind. */
  lookup?(
    kind: LookupKind,
    externalId: string,
    signal: AbortSignal,
  ): Promise<LookupPage>;
  dispose(): void;
}
