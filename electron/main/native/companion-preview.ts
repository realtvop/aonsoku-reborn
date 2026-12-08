import {
  companionMediaUrl,
  companionPreviewPath,
  isCompanionPreviewId,
} from "@aonsoku/core/companion-shared";
import { desktopNativePreferencesService } from "./preferences/ipc";

/**
 * Companion previews in the main process. A preview song or cover art ID
 * (`companion-preview:<path>`) reaches main token-free, in queue songs and
 * `aonsoku-media://` URLs; the URL with the Companion address and token is
 * built here, when libmpv or the media protocol loads it, from the
 * connection the renderer persists. It is never stored, logged or handed to
 * a system media surface; logs redact it with `redactMediaSecrets`.
 */

/** The renderer persists its Companion connection under this preference. */
const COMPANION_STORE_KEY = "companion_store";

interface CompanionConnection {
  url: string;
  token: string;
}

export { isCompanionPreviewId };

/** This device's Companion connection, or null when there is none. */
function readCompanionConnection(): CompanionConnection | null {
  const raw =
    desktopNativePreferencesService.getPreferenceValue(COMPANION_STORE_KEY);
  if (!raw) return null;
  try {
    const state = (JSON.parse(raw) as { state?: Partial<CompanionConnection> })
      .state;
    if (!state || typeof state.url !== "string" || !state.url) return null;
    return {
      url: state.url,
      token: typeof state.token === "string" ? state.token : "",
    };
  } catch {
    return null;
  }
}

/**
 * The URL to load for a preview song or cover art ID; null when it is no
 * preview or no Companion is connected.
 */
export function companionPreviewUrl(
  id: string | null | undefined,
): string | null {
  const path = companionPreviewPath(id);
  if (path === null) return null;
  const connection = readCompanionConnection();
  if (!connection) return null;
  try {
    return companionMediaUrl(connection, path);
  } catch {
    return null;
  }
}

/**
 * Artwork a system media surface may show for a preview: a provider URL on
 * another origin than the Companion, which carries no token. Undefined for
 * the Companion's own artwork and when there is none.
 */
export function companionPreviewPublicArtworkUrl(
  coverArtId: string | null | undefined,
): string | undefined {
  const path = companionPreviewPath(coverArtId);
  if (!path || !/^https?:\/\//i.test(path)) return undefined;
  try {
    const target = new URL(path);
    const connection = readCompanionConnection();
    if (connection && target.origin === new URL(`${connection.url}/`).origin)
      return undefined;
    return target.toString();
  } catch {
    return undefined;
  }
}
