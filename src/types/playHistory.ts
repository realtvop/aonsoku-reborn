import type { ISong } from "./responses/song";

/** What the history keeps of one listen, next to the song itself. */
export interface PlayHistoryEvent {
  /** A UUID. Missing on entries of older versions. */
  historyEventId?: string;
  /** When the listen started, in ms. Missing likewise. */
  historyPlayedAt?: number;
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
  setMaxSize: (size: number) => void;
}

export interface IPlayHistoryContext {
  history: PlayHistoryEntry[];
  maxSize: number;
  actions: IPlayHistoryActions;
}
