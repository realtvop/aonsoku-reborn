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

export function pickRandomStartIndex(
  count: number,
  startHistory: readonly string[],
  getId: (index: number) => string,
  random = Math.random,
): number {
  if (count <= 0) return 0;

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
