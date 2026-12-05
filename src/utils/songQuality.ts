import type { ISong } from "@/types/responses/song";

/** A sample rate in kHz, as iOS writes it: "96", or "44.1". */
function kilohertz(rate: number) {
  const value = rate / 1000;
  return Number.isInteger(value) ? `${value}` : value.toFixed(1);
}

/**
 * The song's format, as iOS writes it between the full player's times
 * (`Formatters.quality(of:)`): "FLAC · 24-bit/96 kHz", "MP3 · 320 kbps", or
 * null when the server says nothing about it.
 */
export function formatSongQuality(
  song: Pick<ISong, "suffix" | "bitRate" | "bitDepth" | "samplingRate">,
) {
  const parts: string[] = [];
  const codec = song.suffix?.trim().toUpperCase();
  if (codec) parts.push(codec);

  const { bitDepth, samplingRate, bitRate } = song;
  if (bitDepth && bitDepth > 0 && samplingRate && samplingRate > 0) {
    parts.push(`${bitDepth}-bit/${kilohertz(samplingRate)} kHz`);
  } else if (bitRate > 0) {
    parts.push(`${bitRate} kbps`);
  }

  return parts.length > 0 ? parts.join(" · ") : null;
}
