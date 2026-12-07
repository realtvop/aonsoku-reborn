import type { QueueSongReplayGain } from "../queue/models.ts";
import type { ReplayGainSettings } from "./models.ts";

export interface ReplayGainParams {
  gain: number;
  peak: number;
  preAmp: number;
}

/** Applies the ReplayGain adjustment and the track's clipping limit. */
export function calculateReplayGainMultiplier({ gain, peak, preAmp }: ReplayGainParams) {
  const base = 10 ** ((gain + preAmp) / 20);
  const normalizedPeak = finite(peak, 1);
  return normalizedPeak > 0 ? Math.min(base, 1 / normalizedPeak) : base;
}

export const defaultReplayGain: ReplayGainSettings = {
  mode: "off",
  preAmpDb: 0,
  defaultGainDb: -6,
};

function finite(value: number | null | undefined, fallback: number) {
  return typeof value === "number" && Number.isFinite(value) ? value : fallback;
}

export function clampLinearGain(gain: number) {
  return Number.isNaN(gain) ? 0 : Math.max(0, Math.min(1, gain));
}

export function normalizeReplayGain(settings: ReplayGainSettings): ReplayGainSettings {
  // Match the ranges exposed by the existing audio settings.
  return {
    mode: settings.mode,
    preAmpDb: Math.max(-15, Math.min(15, finite(settings.preAmpDb, 0))),
    defaultGainDb: Math.max(-10, Math.min(-1, finite(settings.defaultGainDb, -6))),
  };
}

export function calculateReplayGain(
  settings: ReplayGainSettings,
  metadata?: QueueSongReplayGain | null,
) {
  if (settings.mode === "off") return 1;
  const album = settings.mode === "album";
  const gain = finite(
    album ? metadata?.albumGain : metadata?.trackGain,
    finite(settings.defaultGainDb, defaultReplayGain.defaultGainDb),
  );
  const peak = finite(album ? metadata?.albumPeak : metadata?.trackPeak, 1);
  return calculateReplayGainMultiplier({
    gain,
    peak,
    preAmp: finite(settings.preAmpDb, 0),
  });
}
