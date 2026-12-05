import type { ReplayGainParams } from "@aonsoku/core/playback-shared";
import type { ISong } from "@/types/responses/song";

export {
  calculateReplayGainMultiplier as calculateReplayGain,
  type ReplayGainParams,
} from "@aonsoku/core/playback-shared";

export function resolveReplayGainParams(
  songReplayGain: ISong["replayGain"],
  type: ReplayGainType,
  preAmp: number,
  defaultGain: number,
): ReplayGainParams {
  if (!songReplayGain) {
    return { gain: defaultGain, peak: 1, preAmp };
  }

  if (type === "album") {
    const { albumGain = defaultGain, albumPeak = 1 } = songReplayGain;
    return { gain: albumGain, peak: albumPeak, preAmp };
  }

  const { trackGain = defaultGain, trackPeak = 1 } = songReplayGain;
  return { gain: trackGain, peak: trackPeak, preAmp };
}
