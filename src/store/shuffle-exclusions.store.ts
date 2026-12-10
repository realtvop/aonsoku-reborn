import {
  emptyPreferenceDocument,
  type PreferenceDocument,
  parsePreferenceDocument,
  SHUFFLE_EXCLUSIONS_NAMESPACE,
  setPreference,
  shuffleExclusionKey,
  shuffleExclusionsOf,
} from "@aonsoku/core/coordination-shared";
import { persist, subscribeWithSelector } from "zustand/middleware";
import { createWithEqualityFn } from "zustand/traditional";
import { createNativeStorage } from "@/store/native-storage";

// Songs and albums a shuffle leaves out ("Skip when shuffling"). A song is
// skipped when its id or its album id is marked. Account-private (erased on
// account reset, see src/lib/account-reset.ts) and synced through the
// coordination server's account preferences when it supports them
// (src/coordination/preferences-sync.ts).

export const SHUFFLE_EXCLUSIONS_STORE = "shuffle_exclusions_store";

export { SHUFFLE_EXCLUSIONS_NAMESPACE };

interface ShuffleExclusionsState {
  /** The synced preference document for `SHUFFLE_EXCLUSIONS_NAMESPACE`. */
  document: PreferenceDocument;
  /** Derived from `document`: the marked songs. */
  songIds: Record<string, true>;
  /** Derived from `document`: the marked albums. */
  albumIds: Record<string, true>;
  actions: {
    /** Marks or unmarks every song in one local edit. */
    setSongsSkipped: (songIds: readonly string[], enabled: boolean) => void;
    setAlbumSkipped: (albumId: string, enabled: boolean) => void;
    /** Replaces the document after a sync step; not a local edit. */
    replaceDocument: (document: PreferenceDocument) => void;
  };
}

function withDocument(document: PreferenceDocument) {
  const exclusions = shuffleExclusionsOf(document);
  const songIds: Record<string, true> = {};
  const albumIds: Record<string, true> = {};
  for (const id of exclusions.songIds) songIds[id] = true;
  for (const id of exclusions.albumIds) albumIds[id] = true;
  return { document, songIds, albumIds };
}

const localEditListeners = new Set<() => void>();

/** Called after every local edit, so a supporting server can get it soon. */
export function subscribeShuffleExclusionEdits(listener: () => void) {
  localEditListeners.add(listener);
  return () => {
    localEditListeners.delete(listener);
  };
}

export const useShuffleExclusionsStore =
  createWithEqualityFn<ShuffleExclusionsState>()(
    subscribeWithSelector(
      persist(
        (set, get) => {
          const mark = (
            kind: "song" | "album",
            ids: readonly string[],
            enabled: boolean,
          ) => {
            const current = get().document;
            let next = current;
            for (const id of ids) {
              if (!id) continue;
              next = setPreference(
                next,
                shuffleExclusionKey(kind, id),
                enabled ? true : null,
                { now: Date.now(), operationId: crypto.randomUUID() },
              );
            }
            if (next === current) return;
            set(withDocument(next));
            for (const listener of localEditListeners) listener();
          };
          return {
            ...withDocument(emptyPreferenceDocument()),
            actions: {
              setSongsSkipped: (songIds, enabled) =>
                mark("song", songIds, enabled),
              setAlbumSkipped: (albumId, enabled) =>
                mark("album", [albumId], enabled),
              replaceDocument: (document) => {
                if (document === get().document) return;
                set(withDocument(document));
              },
            },
          };
        },
        {
          name: SHUFFLE_EXCLUSIONS_STORE,
          version: 1,
          storage: createNativeStorage<{ document: PreferenceDocument }>(
            SHUFFLE_EXCLUSIONS_STORE,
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

export const useShuffleExclusionsActions = () =>
  useShuffleExclusionsStore((state) => state.actions);

/** True when the song itself is marked. */
export const useSongSkippedInShuffle = (songId: string | undefined) =>
  useShuffleExclusionsStore((state) =>
    songId ? state.songIds[songId] === true : false,
  );

/** True when the album is marked. */
export const useAlbumSkippedInShuffle = (albumId: string | undefined | null) =>
  useShuffleExclusionsStore((state) =>
    albumId ? state.albumIds[albumId] === true : false,
  );

/** True when every song is itself marked. */
export const useSongsSkippedInShuffle = (songIds: readonly string[]) =>
  useShuffleExclusionsStore(
    (state) =>
      songIds.length > 0 && songIds.every((id) => state.songIds[id] === true),
  );

/** The marked songs and albums, for a shuffle. */
export function getShuffleExclusions(): {
  songIds: string[];
  albumIds: string[];
} {
  const { songIds, albumIds } = useShuffleExclusionsStore.getState();
  return { songIds: Object.keys(songIds), albumIds: Object.keys(albumIds) };
}
