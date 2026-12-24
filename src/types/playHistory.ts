import type {
  HistoryDocument,
  HistoryEntryState,
} from "@aonsoku/core/coordination-shared";
import type { ISong } from "./responses/song";

/** What the history keeps of one listen, next to the song itself. */
export interface PlayHistoryEvent {
  /** A UUID. Missing on stored entries of older versions. */
  historyEventId?: string;
  /** When the listen started, in ms. Missing likewise. */
  historyPlayedAt?: number;
  /** What the coordination server knows of it. Missing likewise. */
  historyState?: HistoryEntryState;
}

/** A song as it was when played, so it shows without looking it up. */
export type PlayHistoryEntry = ISong & PlayHistoryEvent;

export interface IPlayHistoryActions {
  /** Adds a listen that started at `playedAt` (ms). */
  addToHistory: (song: ISong, playedAt: number) => void;
  removeFromHistory: (index: number) => void;
  /** Puts the library's copies in the place of the previews of these IDs. */
  replaceInHistory: (copies: ReadonlyMap<string, ISong>) => void;
  clearHistory: () => void;
  /** Sets how many listens every device of the account keeps. */
  setMaxSize: (size: number) => void;
  /** Replaces the document after a sync step; not a local edit. */
  replaceDocument: (document: HistoryDocument<ISong>) => void;
}

export interface IPlayHistoryContext {
  /** The synced document. */
  document: HistoryDocument<ISong>;
  /** Derived from `document`: the listens, newest first. */
  history: PlayHistoryEntry[];
  /** Derived from `document`. */
  maxSize: number;
  actions: IPlayHistoryActions;
}

/** What is stored of it. */
export interface StoredPlayHistory {
  history: PlayHistoryEntry[];
  maxSize: number;
  /** Missing in what older versions stored. */
  sync?: Pick<
    HistoryDocument,
    "scope" | "cursor" | "limitState" | "clearedAt" | "removed"
  >;
}
