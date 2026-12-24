import {
  companionPreviewItem,
  companionPreviewPath,
  isCompanionPreviewId,
} from "@aonsoku/core/companion-shared";
import {
  addHistory,
  clearHistory,
  emptyHistoryDocument,
  type HistoryDocument,
  type HistoryEntry,
  type HistorySong,
  importHistory,
  limitHistory,
  parseHistoryDocument,
  removeHistory,
  replaceHistorySongs,
} from "@aonsoku/core/coordination-shared";
import { persist } from "zustand/middleware";
import { shallow } from "zustand/shallow";
import { createWithEqualityFn } from "zustand/traditional";
import { subsonic } from "@/service/subsonic";
import type {
  IPlayHistoryContext,
  PlayHistoryEntry,
  StoredPlayHistory,
} from "@/types/playHistory";
import type { ISong } from "@/types/responses/song";
import { randomUuid } from "@/utils/uuid";
import { createNativeStorage } from "./native-storage";

// The account's play history: whole songs, so that they show without looking
// them up. The rules, and how it syncs through a coordination server that
// supports it, are the shared ones of
// `packages/core/src/coordination/history.ts`; `src/coordination/history-sync.ts`
// drives the sync.

const IDB_KEY = "player_history";

type Document = HistoryDocument<ISong>;

/**
 * A source's song stays in the history like a library song. A run's files
 * and those of the music folder do not: they are gone or renamed soon.
 */
const isRemembered = (songId: string) =>
  !isCompanionPreviewId(songId) ||
  companionPreviewItem(companionPreviewPath(songId)) !== null;

/** The song of an entry, for the queue. */
export function playHistorySong({
  historyEventId: _id,
  historyPlayedAt: _at,
  historyState: _state,
  ...song
}: PlayHistoryEntry): ISong {
  return song;
}

/** A song another device played, with what that device sent of it. */
export function receivedHistorySong(sent: HistorySong): ISong {
  return {
    id: sent.id,
    parent: sent.albumId ?? "",
    isDir: false,
    title: sent.title,
    album: sent.album,
    artist: sent.artist,
    track: 0,
    year: 0,
    coverArt: sent.coverArt ?? "",
    size: 0,
    contentType: "",
    suffix: "",
    duration: sent.duration,
    bitRate: 0,
    path: "",
    discNumber: 0,
    created: "",
    albumId: sent.albumId ?? "",
    artistId: sent.artistId ?? undefined,
    type: "music",
    isVideo: false,
    bpm: 0,
    comment: "",
    sortName: sent.title,
    mediaType: "song",
    musicBrainzId: "",
    genres: [],
    replayGain: {} as ISong["replayGain"],
    artists: sent.artists.map(({ id, name }) => ({ id: id ?? "", name })),
  };
}

/**
 * The library's song in the place of one that another device played, which
 * holds little more than its names; the song itself while offline.
 */
export async function fullHistorySong(song: ISong): Promise<ISong> {
  if (song.suffix) return song;
  try {
    return (await subsonic.songs.getSong(song.id)) ?? song;
  } catch {
    return song;
  }
}

const shown = new WeakMap<HistoryEntry<ISong>, PlayHistoryEntry>();

/** The same object for the same entry, so that rows do not render again. */
function shownEntry(entry: HistoryEntry<ISong>): PlayHistoryEntry {
  let result = shown.get(entry);
  if (!result) {
    result = {
      ...entry.song,
      historyEventId: entry.eventId,
      historyPlayedAt: entry.playedAt,
      historyState: entry.state,
    };
    shown.set(entry, result);
  }
  return result;
}

const withDocument = (document: Document) => ({
  document,
  history: document.entries.map(shownEntry),
  maxSize: document.limit,
});

/** Older versions kept only the songs, without a time or an ID. */
function readStored(stored: Partial<StoredPlayHistory>): Document {
  const listens = (stored.history ?? [])
    .filter((entry) => entry && typeof entry.id === "string")
    .map((entry) => ({
      eventId: entry.historyEventId,
      playedAt: entry.historyPlayedAt,
      state: entry.historyState,
      song: playHistorySong(entry),
    }));
  const document = parseHistoryDocument(
    { ...stored.sync, version: 1, limit: stored.maxSize, entries: listens },
    (song) => song as ISong,
  );
  return importHistory(document, listens, Date.now(), randomUuid);
}

const localEditListeners = new Set<() => void>();

/** Called after every local edit, so a supporting server can get it soon. */
export function subscribePlayHistoryEdits(listener: () => void) {
  localEditListeners.add(listener);
  return () => {
    localEditListeners.delete(listener);
  };
}

export const usePlayHistoryStore = createWithEqualityFn<IPlayHistoryContext>()(
  persist(
    (set, get) => {
      const edit = (change: (document: Document) => Document) => {
        const { document } = get();
        const next = change(document);
        if (next === document) return;
        set(withDocument(next));
        for (const listener of localEditListeners) listener();
      };
      return {
        ...withDocument(emptyHistoryDocument<ISong>()),
        actions: {
          addToHistory: (song, playedAt) => {
            if (!isRemembered(song.id)) return;
            edit((document) =>
              addHistory(document, { eventId: randomUuid(), playedAt, song }),
            );
          },
          removeFromHistory: (index) =>
            edit((document) => {
              const entry = document.entries[index];
              return entry
                ? removeHistory(document, [entry.eventId])
                : document;
            }),
          replaceInHistory: (copies) =>
            edit((document) =>
              replaceHistorySongs(
                document,
                new Map(
                  document.entries.flatMap(({ eventId, song }) => {
                    const copy = copies.get(song.id);
                    return copy ? [[eventId, copy] as const] : [];
                  }),
                ),
              ),
            ),
          clearHistory: () =>
            edit((document) => clearHistory(document, Date.now())),
          setMaxSize: (size) =>
            edit((document) => limitHistory(document, size)),
          replaceDocument: (document) => {
            if (document !== get().document) set(withDocument(document));
          },
        },
      };
    },
    {
      name: IDB_KEY,
      version: 1,
      storage: createNativeStorage<StoredPlayHistory>(IDB_KEY),
      merge: (stored, current) =>
        stored ? { ...current, ...withDocument(readStored(stored)) } : current,
      // The Mac app's migration reads `history` and `maxSize`.
      partialize: ({ document, history, maxSize }): StoredPlayHistory => {
        const { scope, cursor, limitState, clearedAt, removed } = document;
        return {
          history,
          maxSize,
          sync: { scope, cursor, limitState, clearedAt, removed },
        };
      },
    },
  ),
  shallow,
);

export const usePlayHistory = () =>
  usePlayHistoryStore((state) => state.history);

export const usePlayHistoryMaxSize = () =>
  usePlayHistoryStore((state) => state.maxSize);

export const usePlayHistoryActions = () =>
  usePlayHistoryStore((state) => state.actions);
