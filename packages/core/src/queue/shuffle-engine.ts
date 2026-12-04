import type { QueueSong } from "./models.ts";

export class ShuffleEngine {
  private readonly random: () => number;

  constructor(random: () => number = Math.random) {
    this.random = random;
  }

  shuffleWithGapAvoidance(
    songs: readonly QueueSong[],
    history: readonly string[],
  ): QueueSong[] {
    const historyIndex = new Map(history.map((id, index) => [id, index]));
    const fresh: QueueSong[] = [];
    const recent: QueueSong[] = [];

    for (const song of songs) {
      (historyIndex.has(song.id) ? recent : fresh).push(song);
    }

    for (let index = fresh.length - 1; index > 0; index--) {
      const swapIndex = Math.floor(this.random() * (index + 1));
      [fresh[index], fresh[swapIndex]] = [fresh[swapIndex], fresh[index]];
    }

    // Fresh tracks come first, followed by the least recently played.
    recent.sort(
      (a, b) => (historyIndex.get(a.id) ?? 0) - (historyIndex.get(b.id) ?? 0),
    );
    return [...fresh, ...recent];
  }

  pickRandomStartIndex(
    count: number,
    startHistory: readonly string[],
    getId: (index: number) => string,
  ): number {
    if (count <= 0) return 0;

    const recent = new Set(startHistory);
    const attempts = Math.min(count, startHistory.length + 10);
    for (let attempt = 0; attempt < attempts; attempt++) {
      const index = Math.floor(this.random() * count);
      if (!recent.has(getId(index))) return index;
    }

    for (let index = 0; index < count; index++) {
      if (!recent.has(getId(index))) return index;
    }

    return Math.floor(this.random() * count);
  }

  pushShuffleHistory(
    history: readonly string[],
    id: string,
    contextLength: number,
  ): string[] {
    return pushToHistory(
      history,
      id,
      Math.max(20, Math.min(Math.floor(contextLength / 2), 200)),
    );
  }

  pushShuffleStartHistory(
    history: readonly string[],
    id: string,
    contextLength: number,
  ): string[] {
    return pushToHistory(
      history,
      id,
      Math.max(10, Math.min(Math.floor(contextLength / 4), 50)),
    );
  }
}

function pushToHistory(
  history: readonly string[],
  id: string,
  limit: number,
): string[] {
  return [...history.filter((item) => item !== id), id].slice(-limit);
}
