import { endedEarly } from "@aonsoku/core/playback-shared";

/** How far from the last sample a clock may stop that ran out of audio. */
const RAN_OUT_TOLERANCE_SECONDS = 0.5;
const ENDED_MS = 3_000;
const RAN_OUT_MS = 10_000;
const STARVED_MS = 20_000;

export type StreamStall =
  /** All the audio that came has played, and no more comes. */
  | "ranOut"
  /** Playback waits for audio further on, and none comes. */
  | "starved";

type MonitoredAudio = Pick<
  HTMLAudioElement,
  "buffered" | "currentTime" | "duration" | "ended" | "paused"
>;

/**
 * Finds a stream that stands still without an event to say so. WebKit never
 * fires `ended` for a stream without a length, which is how a server sends a
 * transcode: the clock stops at the last sample, whether the song is over or
 * the connection dropped. Its `readyState` stays high in every such wait, so
 * only the clock and the arriving audio tell.
 */
export class StreamStallMonitor {
  #currentTime = -1;
  #buffered = 0;
  #idleSince = 0;

  /** Audio arrived: a wait for a position further on is not a stall. */
  noteData(now = Date.now()): void {
    this.#idleSince = now;
  }

  /** `duration` is the one the song's metadata gives. */
  check(
    audio: MonitoredAudio,
    duration: number,
    now = Date.now(),
  ): StreamStall | null {
    const { currentTime } = audio;
    const ranges = audio.buffered;
    const buffered = ranges.length > 0 ? ranges.end(ranges.length - 1) : 0;
    if (
      audio.paused ||
      audio.ended ||
      currentTime !== this.#currentTime ||
      buffered !== this.#buffered
    ) {
      this.#currentTime = currentTime;
      this.#buffered = buffered;
      this.#idleSince = now;
      return null;
    }

    const ranOut =
      !Number.isFinite(audio.duration) &&
      buffered > 0 &&
      Math.abs(currentTime - buffered) <= RAN_OUT_TOLERANCE_SECONDS;
    const limit = !ranOut
      ? STARVED_MS
      : endedEarly(currentTime, duration)
        ? RAN_OUT_MS
        : ENDED_MS;
    if (now - this.#idleSince < limit) return null;

    this.#idleSince = now;
    return ranOut ? "ranOut" : "starved";
  }
}
