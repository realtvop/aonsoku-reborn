import { Schema } from "effect";
import {
  type CompanionCapabilities,
  type CompanionDiscoveryResult,
  CompanionDiscoveryType,
} from "./models.ts";

/**
 * "Add to library" (`/v1/acquisitions`): the server takes a source's item
 * through a download and the import, and names the library songs it became:
 * by itself with a Navidrome account, else with a client's help
 * (`added-songs.ts`).
 */

const Str = Schema.String;
const NullStr = Schema.NullOr(Schema.String);

export const CompanionAcquisitionState = Schema.Literals([
  "queued",
  "downloading",
  "importing",
  "indexing",
  "ready",
  "needs_attention",
  "failed",
  "cancelled",
]);
export type CompanionAcquisitionState = typeof CompanionAcquisitionState.Type;

export const CompanionAcquisition = Schema.Struct({
  id: Str,
  provider: Str,
  externalId: Str,
  type: CompanionDiscoveryType,
  title: Str,
  artist: NullStr,
  album: NullStr,
  state: CompanionAcquisitionState,
  /** From 0 to 100, or null before the download started. */
  progress: Schema.NullOr(Schema.Finite),
  /** The run to open when it needs attention. */
  runId: NullStr,
  /** Subsonic song IDs, filled when it is ready. */
  librarySongIds: Schema.Array(Str),
  /**
   * Titles of imported files whose library songs the server cannot find by
   * itself; older servers leave it out.
   */
  pendingTitles: Schema.optional(Schema.Array(Str)),
  error: Schema.NullOr(Schema.Struct({ code: Str, message: Str })),
  createdAt: Str,
  updatedAt: Str,
});
export type CompanionAcquisition = typeof CompanionAcquisition.Type;

export const CompanionAcquisitionList = Schema.Struct({
  acquisitions: Schema.Array(CompanionAcquisition),
});
export type CompanionAcquisitionList = typeof CompanionAcquisitionList.Type;

/** A library song a client found by one of the `pendingTitles`. */
export interface CompanionOfferedSong {
  readonly id: string;
  readonly title: string;
  readonly artist: string | null;
  readonly album: string | null;
  readonly durationSec: number | null;
  readonly sizeBytes: number | null;
  readonly suffix: string | null;
}

/** What a client says about an item; names help a server that forgot it. */
export interface CompanionAcquisitionRequest {
  readonly provider: string;
  readonly externalId: string;
  readonly type: CompanionDiscoveryType;
  readonly fallback?: {
    readonly title: string;
    readonly artist: string | null;
    readonly album: string | null;
    readonly durationSec: number | null;
  };
}

/** The request that adds a result; null for an artist or a station. */
export function acquisitionRequest(
  item: Pick<
    CompanionDiscoveryResult,
    | "provider"
    | "externalId"
    | "type"
    | "title"
    | "artist"
    | "album"
    | "durationSec"
  >,
): CompanionAcquisitionRequest | null {
  const { type } = item;
  if (type === "artist" || type === "station") return null;
  return {
    provider: item.provider,
    externalId: item.externalId,
    type,
    fallback: {
      title: item.title,
      artist: item.artist,
      album: item.album,
      durationSec: item.durationSec,
    },
  };
}

/** One key per item, the same for a result and its acquisition. */
export function acquisitionKey(item: {
  readonly provider: string;
  readonly externalId: string;
  readonly type: string;
}): string {
  return `${item.provider}\n${item.type}\n${item.externalId}`;
}

/** It changes without anyone acting. */
export function isActiveAcquisition(state: CompanionAcquisitionState): boolean {
  return (
    state === "queued" ||
    state === "downloading" ||
    state === "importing" ||
    state === "indexing"
  );
}

/** Whether the server can add to the library; older ones cannot. */
export function canAcquire(
  capabilities: CompanionCapabilities | null | undefined,
): boolean {
  return (
    capabilities?.auth.authenticated !== false &&
    capabilities?.modules.acquisition?.enabled === true
  );
}

/** What an Add button shows. */
export type CompanionAddState =
  | { readonly kind: "add" }
  | { readonly kind: "working"; readonly progress: number | null }
  | { readonly kind: "ready" }
  | { readonly kind: "attention"; readonly runId: string | null }
  | { readonly kind: "failed"; readonly message: string };

export function companionAddState(
  item: Pick<CompanionDiscoveryResult, "inLibrary" | "librarySongId">,
  acquisition: CompanionAcquisition | null | undefined,
): CompanionAddState {
  if (acquisition && isActiveAcquisition(acquisition.state)) {
    return { kind: "working", progress: acquisition.progress };
  }
  if (acquisition?.state === "needs_attention") {
    return { kind: "attention", runId: acquisition.runId };
  }
  if (item.librarySongId || item.inLibrary || acquisition?.state === "ready") {
    return { kind: "ready" };
  }
  if (acquisition?.state === "failed") {
    return { kind: "failed", message: acquisition.error?.message ?? "" };
  }
  return { kind: "add" };
}

/**
 * The item a preview song plays, read from its media path: a Discovery
 * preview names its provider and external ID. Null for a run's file, a file
 * of the music folder and any other song.
 */
export function companionPreviewItem(
  path: string | null | undefined,
): { provider: string; externalId: string } | null {
  if (!path?.startsWith("/v1/discovery/preview?")) return null;
  const query = path.slice(path.indexOf("?") + 1).split("#")[0];
  const value = (name: string) => {
    const pair = query.split("&").find((part) => part.startsWith(`${name}=`));
    if (!pair) return null;
    try {
      return decodeURIComponent(
        pair.slice(name.length + 1).replaceAll("+", " "),
      );
    } catch {
      return null;
    }
  };
  const provider = value("provider");
  const externalId = value("externalId");
  return provider && externalId ? { provider, externalId } : null;
}

const plainTitle = (title: string) =>
  title
    .normalize("NFKC")
    .toLowerCase()
    .replace(/[^\p{L}\p{N}]/gu, "");

/**
 * Whether a library song can be the one that was added. The device's
 * Navidrome may be another than the Companion Server's, where the ID could
 * name any song. A source often adds words to a title, so one title only has
 * to hold the other.
 */
export function isSameTitle(added: string, library: string): boolean {
  const a = plainTitle(added);
  const b = plainTitle(library);
  if (!a || !b) return added.trim() === library.trim();
  return a.includes(b) || b.includes(a);
}
