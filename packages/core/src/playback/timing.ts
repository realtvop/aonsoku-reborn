export function sanitizePlaybackSeconds(seconds: number): number {
  return Number.isFinite(seconds) ? Math.max(0, seconds) : 0;
}

/** Counts time spent playing across pauses, in the caller's elapsed-time unit. */
export class PlaybackTimeTracker<Instant> {
  #startedAt: Instant | null = null;
  #played: number;

  constructor(
    private readonly elapsed: (start: Instant, end: Instant) => number,
    carried = 0,
  ) {
    this.#played = Math.max(0, carried);
  }

  get isPlaying() {
    return this.#startedAt !== null;
  }

  setPlaying(playing: boolean, now: Instant) {
    if (playing) {
      this.#startedAt ??= now;
    } else {
      this.#played = this.total(now);
      this.#startedAt = null;
    }
  }

  total(now: Instant) {
    return this.#startedAt === null
      ? this.#played
      : this.#played + Math.max(0, this.elapsed(this.#startedAt, now));
  }
}

export function meetsScrobbleThreshold(
  playedSeconds: number,
  durationSeconds: number,
  { allowUnknownDuration = true }: { allowUnknownDuration?: boolean } = {},
) {
  const threshold = durationSeconds > 0
    ? Math.min(durationSeconds / 2, 240)
    : allowUnknownDuration ? 240 : 0;
  return threshold > 0 && playedSeconds >= threshold;
}
