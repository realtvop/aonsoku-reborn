import {
  type CompanionDiscoveryResult,
  companionItemId,
  companionPaths,
  companionPreviewCoverArtId,
  companionPreviewPath,
  companionPreviewSongId,
  isCompanionPreviewId,
} from "@aonsoku/core/companion-shared";
import { companionMediaUrl } from "@/companion/client";
import { useCompanionStore } from "@/store/companion.store";
import type { ISongList } from "@/types/playerContext";
import type { ISong } from "@/types/responses/song";

/**
 * Companion previews (Discovery results, staged run artifacts and library
 * files) play as ordinary queue songs. The scheme lives in
 * `@aonsoku/core/companion-shared` (`preview-song.ts`): the song ID carries
 * the server-relative media path and the cover art ID the artwork path, so
 * neither ever holds the Companion address or token. The URL with the token
 * is built only here, when a player or cover loader loads it.
 */
export { isCompanionPreviewId };

export interface CompanionPreviewSongInput {
  /** The server-relative media path the server returned. */
  mediaPath: string;
  title: string;
  artist?: string | null;
  album?: string | null;
  /** The artwork path or provider URL the server returned. */
  artworkPath?: string | null;
  /** Seconds, when the item knows it. */
  duration?: number | null;
  /** The source's own pages (`companionItemId`), when it has them. */
  albumId?: string | null;
  artistId?: string | null;
}

/** A queue song for a preview. It has no tags. */
export function companionPreviewSong(input: CompanionPreviewSongInput): ISong {
  const duration =
    typeof input.duration === "number" &&
    Number.isFinite(input.duration) &&
    input.duration > 0
      ? input.duration
      : 0;

  return {
    id: companionPreviewSongId(input.mediaPath),
    parent: "",
    isDir: false,
    title: input.title,
    album: input.album ?? "",
    artist: input.artist ?? "",
    track: 0,
    year: 0,
    coverArt: companionPreviewCoverArtId(input.artworkPath) ?? "",
    size: 0,
    contentType: "",
    suffix: "",
    duration,
    bitRate: 0,
    path: "",
    discNumber: 0,
    created: "",
    albumId: input.albumId ?? "",
    artistId: input.artistId ?? "",
    type: "music",
    isVideo: false,
    bpm: 0,
    comment: "",
    sortName: input.title,
    mediaType: "song",
    musicBrainzId: "",
    genres: [],
    // Untagged, so ReplayGain applies its default gain.
    replayGain: {} as ISong["replayGain"],
  };
}

/**
 * The queue song of a source's result. An album's tracks take what they
 * leave out from `album`, the item of their page.
 */
export function companionResultSong(
  result: CompanionDiscoveryResult,
  album?: CompanionDiscoveryResult,
): ISong {
  const { provider } = result;
  return companionPreviewSong({
    mediaPath: companionPaths.preview(
      provider,
      result.externalId,
      result.sourceUrl,
    ),
    title: result.title,
    artist: result.artist ?? album?.artist,
    artistId: companionItemId(
      provider,
      "artist",
      result.artistId ?? (result.artist ? null : album?.artistId),
    ),
    album: result.album ?? album?.title,
    albumId: companionItemId(
      provider,
      "album",
      result.albumId ?? album?.externalId,
    ),
    artworkPath: result.artworkUrl ?? album?.artworkUrl,
    duration: result.durationSec,
  });
}

/** Whether the current song or any queued song is a preview. */
export function songlistHoldsCompanionPreview(
  songlist: Pick<
    ISongList,
    "currentSong" | "contextQueue" | "userQueue" | "playedUserQueueHistory"
  >,
): boolean {
  return (
    isCompanionPreviewId(songlist.currentSong?.id) ||
    [
      songlist.contextQueue.songs,
      songlist.userQueue.songs,
      songlist.playedUserQueueHistory,
    ].some((songs) => songs.some((song) => isCompanionPreviewId(song.id)))
  );
}

/**
 * The URL a player or cover loader loads for a preview song or cover art
 * ID: its path on this device's Companion connection, token included. Built
 * only at load time and never stored, logged or handed to a system media
 * surface. Null when it is no preview or no server is connected.
 */
export function companionPreviewMediaUrl(
  id: string | null | undefined,
): string | null {
  const path = companionPreviewPath(id);
  const { url, token } = useCompanionStore.getState();
  if (path === null || !url) return null;
  try {
    return companionMediaUrl(path, { url, token });
  } catch {
    return null;
  }
}

/**
 * Artwork a system media surface may show for a preview: a provider URL on
 * another origin, which carries no token. Null for the Companion's own
 * artwork (hand over its bytes instead) and when there is none.
 */
export function companionPreviewPublicArtworkUrl(
  coverArtId: string | null | undefined,
): string | null {
  const path = companionPreviewPath(coverArtId);
  if (!path || !/^https?:\/\//i.test(path)) return null;
  try {
    const target = new URL(path);
    const { url } = useCompanionStore.getState();
    if (url && target.origin === new URL(`${url}/`).origin) return null;
    return target.toString();
  } catch {
    return null;
  }
}

/**
 * A preview's artwork as an object URL, for a system media surface that
 * must not see the token. The caller revokes it. Null when it cannot be
 * loaded.
 */
export async function loadCompanionPreviewArtwork(
  coverArtId: string | null | undefined,
): Promise<string | null> {
  const url = companionPreviewMediaUrl(coverArtId);
  if (!url) return null;
  try {
    const response = await fetch(url);
    if (!response.ok) return null;
    const blob = await response.blob();
    if (!blob.type.startsWith("image/")) return null;
    return URL.createObjectURL(blob);
  } catch {
    return null;
  }
}
