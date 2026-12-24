import { isCompanionPreviewId } from "@aonsoku/core/companion-shared";
import { getCoverArtUrl } from "@/api/httpClient";
// TODO: CachedImage provides lazy loading only — no application-level caching.
// Consider adding a CacheFirst strategy for /rest/getCoverArt in the service worker,
// or an in-memory LRU URL cache to avoid recomputing cover art URLs every render.
import { useAlbumTrackCoversStore } from "@/store/album-track-covers.store";
import { usePlayerStore } from "@/store/player/store";
import { CoverArt } from "@/types/coverArtType";
import { ISong } from "@/types/responses/song";

/**
 * The cover rule: a song shows its album's cover when "Always use album
 * covers" is on, it has an album, and that album is not set to keep its
 * track covers.
 */
export function songUsesAlbumCover(
  albumId: string | undefined,
  useAlbumCoverForSongs: boolean,
  trackCoverAlbumIds: Readonly<Record<string, true>>,
): boolean {
  return (
    useAlbumCoverForSongs &&
    !!albumId &&
    !isCompanionPreviewId(albumId) &&
    trackCoverAlbumIds[albumId] !== true
  );
}

/** `songUsesAlbumCover` with the current settings (not reactive). */
export function getSongUsesAlbumCover(albumId: string | undefined): boolean {
  return songUsesAlbumCover(
    albumId,
    usePlayerStore.getState().settings.coverArt.useAlbumCoverForSongs,
    useAlbumTrackCoversStore.getState().albumIds,
  );
}

/**
 * `songUsesAlbumCover` for one album, re-rendering only when the answer for
 * that album changes.
 */
export function useSongUsesAlbumCover(albumId: string | undefined): boolean {
  const useAlbumCoverForSongs = usePlayerStore(
    (state) => state.settings.coverArt.useAlbumCoverForSongs,
  );

  return useAlbumTrackCoversStore((state) =>
    songUsesAlbumCover(albumId, useAlbumCoverForSongs, state.albumIds),
  );
}

function resolveSongCoverArtId(
  song: Pick<ISong, "albumId" | "coverArt">,
  usesAlbumCover: boolean,
) {
  if (usesAlbumCover && song.albumId) {
    return song.albumId;
  }

  return song.coverArt;
}

export function getSongCoverArtId(song: Pick<ISong, "albumId" | "coverArt">) {
  return resolveSongCoverArtId(song, getSongUsesAlbumCover(song.albumId));
}

export function getSongCoverArtUrl(
  song: Pick<ISong, "albumId" | "coverArt">,
  size = "300",
) {
  return getCoverArtUrl(getSongCoverArtId(song), "song", size);
}

export function useSongCoverArtUrl(
  song: Pick<ISong, "albumId" | "coverArt">,
  size = "300",
) {
  const usesAlbumCover = useSongUsesAlbumCover(song.albumId);

  return getCoverArtUrl(
    resolveSongCoverArtId(song, usesAlbumCover),
    "song",
    size,
  );
}

export function getCoverArtUrlFromSongPreference({
  coverArt,
  coverArtType,
  albumId,
  size = "300",
}: {
  coverArt?: string;
  coverArtType?: CoverArt;
  albumId?: string;
  size?: string;
}) {
  const id =
    coverArtType === "song" && albumId
      ? getSongCoverArtId({ albumId, coverArt: coverArt ?? "" })
      : coverArt;

  return getCoverArtUrl(id, coverArtType, size);
}

export function useCoverArtUrlFromSongPreference({
  coverArt,
  coverArtType,
  albumId,
  size = "300",
}: {
  coverArt?: string;
  coverArtType?: CoverArt;
  albumId?: string;
  size?: string;
}) {
  const usesAlbumCover = useSongUsesAlbumCover(
    coverArtType === "song" ? albumId : undefined,
  );

  const id =
    coverArtType === "song" && albumId
      ? resolveSongCoverArtId(
          { albumId, coverArt: coverArt ?? "" },
          usesAlbumCover,
        )
      : coverArt;

  return getCoverArtUrl(id, coverArtType, size);
}

export function getDefaultArtUrl(_coverArtType?: CoverArt): undefined {
  return undefined;
}

/**
 * Cache keys to look a cover up by, best first. `usesAlbumCover` is the
 * song's `songUsesAlbumCover` answer (ignored for other cover types): the
 * album key first, else the track key first with the album key as the
 * offline fallback.
 */
export function resolveCacheKeys(
  coverArtId: string | undefined,
  coverArtType: CoverArt | undefined,
  albumId: string | undefined,
  usesAlbumCover: boolean,
): string[] {
  // A Companion preview's album ID leads to a page and is no cover.
  if (coverArtType === "song" && albumId && !isCompanionPreviewId(albumId)) {
    if (usesAlbumCover) {
      const alternateId =
        coverArtId && coverArtId !== albumId ? coverArtId : undefined;
      return alternateId ? [albumId, alternateId] : [albumId];
    }

    // Prefer the song cover but always fall back to the album cover.
    const preferredId = coverArtId || albumId;
    const alternateId =
      coverArtId && coverArtId !== albumId ? albumId : undefined;
    return alternateId ? [preferredId, alternateId] : [preferredId];
  }
  if (!coverArtId) return [];
  return [coverArtId];
}
