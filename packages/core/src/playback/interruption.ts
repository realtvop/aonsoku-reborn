/** How far before its end a stream may stop and still count as finished. */
const END_TOLERANCE_SECONDS = 5;
/** Playing on this far makes the next interruption a new one. */
const NEW_INTERRUPTION_SECONDS = 10;
const MAX_RELOADS = 2;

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

  /** Records an interruption and says whether to load the stream again. */
  shouldReload(position: number): boolean {
    if (Math.abs(position - this.#position) >= NEW_INTERRUPTION_SECONDS) {
      this.#reloads = 0;
    }
    this.#position = position;
    if (this.#reloads >= MAX_RELOADS) return false;
    this.#reloads += 1;
    return true;
  }
}
