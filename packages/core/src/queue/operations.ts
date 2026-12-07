import type { UserQueuePosition } from "./models.ts";

export const PREVIOUS_SEEK_THRESHOLD_SECONDS = 3;

export function clampQueueIndex(index: number, length: number): number {
  return Math.max(0, Math.min(index, length - 1));
}

export function currentQueueSong<Song>(
  context: { readonly songs: readonly Song[]; readonly currentIndex: number },
  user: readonly Song[],
  inUserQueue: boolean,
): Song | null {
  return (
    (inUserQueue ? user[0] : undefined) ??
    context.songs[context.currentIndex] ??
    null
  );
}

export function insertUserQueueSongs<Song>(
  existing: readonly Song[],
  incoming: readonly Song[],
  position: UserQueuePosition,
  inUserQueue = false,
): Song[] {
  const index = position === "last" ? existing.length : Number(inUserQueue);
  return [...existing.slice(0, index), ...incoming, ...existing.slice(index)];
}

export function takeUserQueueSongs<Song>(
  songs: readonly Song[],
  history: readonly Song[],
  count: number,
): { songs: Song[]; history: Song[] } {
  return {
    songs: songs.slice(count),
    history: [...history, ...songs.slice(0, count)],
  };
}

export function restorePreviousUserSong<Song>(
  songs: readonly Song[],
  history: readonly Song[],
  contextIndex: number,
  inUserQueue: boolean,
): { songs: Song[]; history: Song[]; contextIndex: number } | null {
  const previous = history[history.length - 1];
  if (previous === undefined) return null;
  return {
    songs: [previous, ...songs],
    history: history.slice(0, -1),
    contextIndex: Math.max(0, contextIndex - Number(!inUserQueue)),
  };
}

export function isValidIndex(index: number, length: number): boolean {
  return Number.isInteger(index) && index >= 0 && index < length;
}

export function moveQueueSong<Song>(
  songs: readonly Song[],
  fromIndex: number,
  toIndex: number,
): Song[] | null {
  if (
    fromIndex === toIndex ||
    !isValidIndex(fromIndex, songs.length) ||
    !isValidIndex(toIndex, songs.length)
  )
    return null;

  const reordered = [...songs];
  const [song] = reordered.splice(fromIndex, 1);
  reordered.splice(toIndex, 0, song);
  return reordered;
}
