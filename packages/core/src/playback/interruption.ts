/** How far before its end a stream may stop and still count as finished. */
const END_TOLERANCE_SECONDS = 5;
/** Playing on this far makes the next interruption a new one. */
const NEW_INTERRUPTION_SECONDS = 10;
/** How often a stream that broke is loaded again at one place. */
export const MAX_STREAM_RELOADS = 2;

/**
 * How long to wait before a stream that failed is loaded again, after
 * `reloads` earlier attempts: a server or network that just refused a
 * connection mostly refuses the next one too when it comes at once.
 */
export function streamReloadDelayMs(reloads: number): number {
  return reloads === 0 ? 1_000 : 3_000;
}

/**
 * Whether a stream that reports its end stopped too early to have finished.
 * A server transcodes without a known length, so a player takes a dropped
 * connection for the end of the song.
 */
export function endedEarly(position: number, duration: number): boolean {
  return (
    Number.isFinite(position) &&
    Number.isFinite(duration) &&
    duration > 0 &&
    position < duration - END_TOLERANCE_SECONDS
  );
}

/**
 * Limits how often an interrupted stream is loaded again at its position. A
 * song that is shorter than its metadata says stops at the same place every
 * time, and has to count as finished in the end.
 */
export class StreamInterruptions {
  #position = 0;
  #reloads = 0;

  reset(): void {
    this.#position = 0;
    this.#reloads = 0;
  }

  /** How long to wait before the reload that `shouldReload` just allowed. */
  get reloadDelayMs(): number {
    return streamReloadDelayMs(this.#reloads - 1);
  }

  /** Records an interruption and says whether to load the stream again. */
  shouldReload(position: number): boolean {
    if (Math.abs(position - this.#position) >= NEW_INTERRUPTION_SECONDS) {
      this.#reloads = 0;
    }
    this.#position = position;
    if (this.#reloads >= MAX_STREAM_RELOADS) return false;
    this.#reloads += 1;
    return true;
  }
}
