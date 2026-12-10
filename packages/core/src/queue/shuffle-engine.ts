import type { QueueSourceId } from "./models.ts";

export function fisherYatesInPlace<T>(items: T[], random = Math.random): void {
  for (let index = items.length - 1; index > 0; index--) {
    const swapIndex = Math.floor(random() * (index + 1));
    [items[index], items[swapIndex]] = [items[swapIndex], items[index]];
  }
}

export function shuffleWithGapAvoidance<Song extends { id: string }>(
  songs: readonly Song[],
  history: readonly string[],
  random = Math.random,
): Song[] {
  const historyIndex = new Map(history.map((id, index) => [id, index]));
  const fresh: Song[] = [];
  const recent: Song[] = [];

  for (const song of songs) {
    (historyIndex.has(song.id) ? recent : fresh).push(song);
  }

  fisherYatesInPlace(fresh, random);
  recent.sort(
    (a, b) => (historyIndex.get(a.id) ?? 0) - (historyIndex.get(b.id) ?? 0),
  );
  return [...fresh, ...recent];
}

export function reshuffleUpcoming<Song extends { id: string }>(
  upcoming: readonly Song[],
  history: readonly string[],
  lastId: string | undefined,
  random = Math.random,
): Song[] {
  const reshuffled = shuffleWithGapAvoidance(upcoming, history, random);
  const lastIndex = reshuffled.findIndex((song) => song.id === lastId);
  if (lastIndex !== -1) {
    const [last] = reshuffled.splice(lastIndex, 1);
    reshuffled.push(last);
  }
  return reshuffled;
}

/**
 * Picks where a shuffled play starts, avoiding recent starts. With
 * `isEligible`, only eligible indexes are picked (songs skipped in shuffle
 * are not); when none is, every index is.
 */
export function pickRandomStartIndex(
  count: number,
  startHistory: readonly string[],
  getId: (index: number) => string,
  random = Math.random,
  isEligible?: (index: number) => boolean,
): number {
  if (count <= 0) return 0;

  if (isEligible) {
    const eligible: number[] = [];
    for (let index = 0; index < count; index++) {
      if (isEligible(index)) eligible.push(index);
    }
    if (eligible.length > 0 && eligible.length < count) {
      return eligible[
        pickRandomStartIndex(
          eligible.length,
          startHistory,
          (index) => getId(eligible[index]),
          random,
        )
      ];
    }
  }

  const recent = new Set(startHistory);
  const attempts = Math.min(count, startHistory.length + 10);
  for (let attempt = 0; attempt < attempts; attempt++) {
    const index = Math.floor(random() * count);
    if (!recent.has(getId(index))) return index;
  }

  for (let index = 0; index < count; index++) {
    if (!recent.has(getId(index))) return index;
  }

  return Math.floor(random() * count);
}

export function getMaxShuffleHistory(queueLength: number): number {
  return Math.max(20, Math.min(Math.floor(queueLength / 2), 200));
}

export function getMaxShuffleStartHistory(queueLength: number): number {
  return Math.max(10, Math.min(Math.floor(queueLength / 4), 50));
}

export function pushToHistory(
  history: readonly string[],
  id: string,
  limit: number,
): string[] {
  const result = [...history.filter((item) => item !== id), id];
  return result.length > limit ? result.slice(result.length - limit) : result;
}

/** The virtual Favorites playlist, shuffled like any other song list. */
const FAVORITES_PLAYLIST_ID = "__aonsoku_favorites__";

/**
 * Songs a shuffle leaves out: the account's marked songs and albums
 * (`Coordination.watchShuffleExclusions`), and this device's choice of
 * honouring them in playlists.
 */
export type ShuffleSkip = {
  readonly songIds: ReadonlySet<string>;
  readonly albumIds: ReadonlySet<string>;
  readonly skipInPlaylists: boolean;
};

export const NO_SHUFFLE_SKIP: ShuffleSkip = {
  songIds: new Set(),
  albumIds: new Set(),
  skipInPlaylists: false,
};

export function makeShuffleSkip(input: {
  readonly songIds: readonly string[];
  readonly albumIds: readonly string[];
  readonly skipInPlaylists: boolean;
}): ShuffleSkip {
  return {
    songIds: new Set(input.songIds),
    albumIds: new Set(input.albumIds),
    skipInPlaylists: input.skipInPlaylists,
  };
}

/**
 * Whether a shuffle of this source leaves marked songs out: never for an
 * album or radio, for a playlist only with `skipInPlaylists`, and always for
 * anything else (no source, artist, genre, the Favorites playlist). Takes
 * the core's `{_tag, id}` source or the renderer's `{type, id}` one.
 */
export function shuffleSkipApplies(
  sourceId:
    | QueueSourceId
    | { readonly type: QueueSourceId["_tag"]; readonly id: string }
    | null
    | undefined,
  skipInPlaylists: boolean,
): boolean {
  if (!sourceId) return true;
  const kind = "_tag" in sourceId ? sourceId._tag : sourceId.type;
  switch (kind) {
    case "album":
    case "radio":
      return false;
    case "playlist":
      return skipInPlaylists || sourceId.id === FAVORITES_PLAYLIST_ID;
    default:
      return true;
  }
}

/** The song, or its album, is marked to be skipped in shuffle. */
export function isSkippedInShuffle(
  song: { readonly id: string; readonly albumId?: string | null },
  skip: ShuffleSkip,
): boolean {
  return (
    skip.songIds.has(song.id) ||
    (song.albumId != null && skip.albumIds.has(song.albumId))
  );
}

/**
 * Drops skipped songs, always keeping the one at `keepIndex` (the current
 * entry). Returns every song when nothing else would remain.
 */
export function withoutShuffleSkipped<T>(
  songs: readonly T[],
  isSkipped: (song: T) => boolean,
  keepIndex?: number,
): T[] {
  let kept = 0;
  const remaining = songs.filter((song, index) => {
    if (index === keepIndex) return true;
    if (isSkipped(song)) return false;
    kept++;
    return true;
  });
  return kept > 0 ? remaining : [...songs];
}
