/**
 * Companion previews (Discovery search results, staged run artifacts and
 * library files) play as ordinary queue songs. Such a song is told apart by
 * its ID alone, which carries the server-relative media path, so queues,
 * persistence and every player can resolve it without a new field:
 *
 * - song ID: `companion-preview:<media path>`, e.g.
 *   `companion-preview:/v1/discovery/preview?provider=yt-dlp&externalId=abc`;
 * - cover art ID: `companion-preview:<artwork path or provider URL>`, or none.
 *
 * Neither ever holds the Companion address or token: a player turns the path
 * into a URL with the device's own connection only when it loads it
 * (`companionMediaUrl`). Previews stay on the device that plays them: they are
 * never scrobbled, written to history, cached for offline use or handed off,
 * and a coordination snapshot leaves them out (see
 * `buildPlaybackSnapshotFromNativeFullState`).
 */
export const COMPANION_PREVIEW_ID_PREFIX = "companion-preview:";

/** Whether a song or cover art ID belongs to a Companion preview. */
export function isCompanionPreviewId(
  id: string | null | undefined,
): id is string {
  return (
    typeof id === "string" &&
    id.startsWith(COMPANION_PREVIEW_ID_PREFIX) &&
    id.length > COMPANION_PREVIEW_ID_PREFIX.length
  );
}

/** The song ID of a preview of `mediaPath` (a path the server returned). */
export function companionPreviewSongId(mediaPath: string): string {
  return `${COMPANION_PREVIEW_ID_PREFIX}${mediaPath}`;
}

/** The cover art ID of a preview's artwork; null when it has none. */
export function companionPreviewCoverArtId(
  artworkPath: string | null | undefined,
): string | null {
  return artworkPath ? `${COMPANION_PREVIEW_ID_PREFIX}${artworkPath}` : null;
}

/**
 * The media path in a preview song ID, or the artwork path or provider URL in
 * a preview cover art ID; null for any other ID.
 */
export function companionPreviewPath(
  id: string | null | undefined,
): string | null {
  return isCompanionPreviewId(id)
    ? id.slice(COMPANION_PREVIEW_ID_PREFIX.length)
    : null;
}
