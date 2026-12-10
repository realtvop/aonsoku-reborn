import {
  ALBUM_TRACK_COVERS_NAMESPACE,
  emptyPreferenceDocument,
  type PreferenceDocument,
  parsePreferenceDocument,
  preferenceKeys,
  setPreference,
} from "@aonsoku/core/coordination-shared";
import { persist, subscribeWithSelector } from "zustand/middleware";
import { createWithEqualityFn } from "zustand/traditional";
import { createNativeStorage } from "@/store/native-storage";

// Albums whose songs keep their own track covers while "Always use album
// covers" is on. Account-private (erased on account reset, see
// src/lib/account-reset.ts) and synced through the coordination server's
// account preferences when it supports them (src/coordination/preferences-sync.ts).

export const ALBUM_TRACK_COVERS_STORE = "album_track_covers_store";

export { ALBUM_TRACK_COVERS_NAMESPACE };

interface AlbumTrackCoversState {
  /** The synced preference document for `ALBUM_TRACK_COVERS_NAMESPACE`. */
  document: PreferenceDocument;
  /** Derived from `document`: the albums that keep their track covers. */
  albumIds: Record<string, true>;
  actions: {
    setAlbumUsesTrackCovers: (albumId: string, enabled: boolean) => void;
    toggle: (albumId: string) => void;
    /** Replaces the document after a sync step; not a local edit. */
    replaceDocument: (document: PreferenceDocument) => void;
  };
}

function albumIdsOf(document: PreferenceDocument): Record<string, true> {
  const albumIds: Record<string, true> = {};
  for (const albumId of preferenceKeys(document, (value) => value === true)) {
    albumIds[albumId] = true;
  }
  return albumIds;
}

function withDocument(document: PreferenceDocument) {
  return { document, albumIds: albumIdsOf(document) };
}

const localEditListeners = new Set<() => void>();

/** Called after every local edit, so a supporting server can get it soon. */
export function subscribeAlbumTrackCoverEdits(listener: () => void) {
  localEditListeners.add(listener);
  return () => {
    localEditListeners.delete(listener);
  };
}

export const useAlbumTrackCoversStore =
  createWithEqualityFn<AlbumTrackCoversState>()(
    subscribeWithSelector(
      persist(
        (set, get) => ({
          ...withDocument(emptyPreferenceDocument()),
          actions: {
            setAlbumUsesTrackCovers: (albumId, enabled) => {
              if (!albumId) return;
              const current = get().document;
              const next = setPreference(
                current,
                albumId,
                enabled ? true : null,
                { now: Date.now(), operationId: crypto.randomUUID() },
              );
              if (next === current) return;
              set(withDocument(next));
              for (const listener of localEditListeners) listener();
            },
            toggle: (albumId) => {
              const enabled = get().albumIds[albumId] !== true;
              get().actions.setAlbumUsesTrackCovers(albumId, enabled);
            },
            replaceDocument: (document) => {
              if (document === get().document) return;
              set(withDocument(document));
            },
          },
        }),
        {
          name: ALBUM_TRACK_COVERS_STORE,
          version: 1,
          storage: createNativeStorage<{ document: PreferenceDocument }>(
            ALBUM_TRACK_COVERS_STORE,
          ),
          merge: (persisted, current) => {
            const raw = (persisted as { document?: unknown } | undefined)
              ?.document;
            if (raw === undefined) return current;
            return {
              ...current,
              ...withDocument(parsePreferenceDocument(raw)),
            };
          },
          partialize: (state) => ({ document: state.document }),
        },
      ),
    ),
  );

export const useAlbumTrackCoversActions = () =>
  useAlbumTrackCoversStore((state) => state.actions);

/** True when the album keeps its songs' own covers. */
export const useAlbumUsesTrackCovers = (albumId: string | undefined) =>
  useAlbumTrackCoversStore((state) =>
    albumId ? state.albumIds[albumId] === true : false,
  );
