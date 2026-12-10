import {
  companionPreviewPath,
  isCompanionPreviewId,
} from "@aonsoku/core/companion-shared";

export interface DesktopArtworkUrlResolvers {
  isLinux: boolean;
  resolveCachedFile: (coverArtId: string) => string | undefined;
  resolveAuthenticatedUrl: (
    coverArtId: string,
    params: Record<string, string>,
  ) => string;
  /**
   * Artwork for a Companion preview cover art ID that carries no token (a
   * provider URL on another origin), or undefined to omit it.
   */
  resolveCompanionPreview?: (coverArtId: string) => string | undefined;
}

/** The Companion preview cover art ID an artwork reference names, if any. */
function companionPreviewCoverArtId(artworkUrl: string): string | null {
  if (companionPreviewPath(artworkUrl) !== null) return artworkUrl;
  if (!artworkUrl.startsWith("aonsoku-media://")) return null;
  const id = new URL(artworkUrl).searchParams.get("id");
  return isCompanionPreviewId(id) ? id : null;
}

function parseCoverReference(
  artworkUrl: string,
): { coverArtId: string; params: Record<string, string> } | null {
  if (artworkUrl.startsWith("aonsoku-media://")) {
    const parsed = new URL(artworkUrl);
    const operation = parsed.hostname || parsed.pathname.replace(/^\//, "");
    if (operation !== "getCoverArt") return null;
    const coverArtId = parsed.searchParams.get("id");
    if (!coverArtId) return null;
    return {
      coverArtId,
      params: Object.fromEntries(parsed.searchParams),
    };
  }

  if (!/^[a-z][a-z0-9+.-]*:\/\//i.test(artworkUrl)) {
    return { coverArtId: artworkUrl, params: { id: artworkUrl, size: "300" } };
  }

  return null;
}

export function resolveDesktopSystemArtworkUrl(
  artworkUrl: string | undefined,
  resolvers: DesktopArtworkUrlResolvers,
): string | undefined {
  if (!artworkUrl) return undefined;

  try {
    // A preview's artwork is never a Subsonic cover, and its Companion URL
    // carries the token: only a token-free provider URL may pass.
    const previewCoverArtId = companionPreviewCoverArtId(artworkUrl);
    if (previewCoverArtId) {
      return resolvers.resolveCompanionPreview?.(previewCoverArtId);
    }

    const reference = parseCoverReference(artworkUrl);
    if (artworkUrl.startsWith("aonsoku-media://") && !reference) {
      return undefined;
    }
    if (resolvers.isLinux) {
      // MPRIS metadata is visible to every process on the user's session bus.
      // Publish only a local cache URI that contains no replayable server
      // credentials. If the cover is not cached yet, omit it.
      if (!reference) return undefined;
      const cached = resolvers.resolveCachedFile(reference.coverArtId);
      return cached?.startsWith("file://") ? cached : undefined;
    }

    if (!reference) return artworkUrl;
    return resolvers.resolveAuthenticatedUrl(
      reference.coverArtId,
      reference.params,
    );
  } catch {
    return undefined;
  }
}
