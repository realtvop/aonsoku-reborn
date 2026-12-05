import { clsx } from "clsx";
import { useEffect, useMemo, useState } from "react";
import { useTranslation } from "react-i18next";
import {
  useRemotePlaybackProjection,
  useSmoothRemoteProgress,
} from "@/app/components/remote-control/use-remote-playback-projection";
import { ProgressSlider } from "@/app/components/ui/slider";
import { useAudioSeeking } from "@/app/hooks/use-audio-seeking";
import { useFullscreenContrast } from "@/app/hooks/use-fullscreen-contrast";
import {
  useIsRemoteControlActive,
  usePlayerBufferedProgress,
  usePlayerDuration,
  usePlayerIsBuffering,
  usePlayerIsPlaying,
  usePlayerMediaType,
  usePlayerProgress,
  usePlayerRef,
  usePlayerStore,
} from "@/store/player.store";
import { convertSecondsToTime } from "@/utils/convertSecondsToTime";
import { formatSongQuality } from "@/utils/songQuality";

/** How long playback waits for audio before the track shows it. */
const BUFFERING_DELAY_MS = 800;

/** True once `isWaiting` has held for `delay` milliseconds. */
function useHasWaited(isWaiting: boolean, delay: number) {
  const [hasWaited, setHasWaited] = useState(false);

  useEffect(() => {
    setHasWaited(false);
    if (!isWaiting) return;
    const timer = window.setTimeout(() => setHasWaited(true), delay);
    return () => window.clearTimeout(timer);
  }, [isWaiting, delay]);

  return isWaiting && hasWaited;
}

export function FullscreenProgress({
  thin = false,
  stacked = false,
}: {
  thin?: boolean;
  stacked?: boolean;
}) {
  const progress = usePlayerProgress();
  const bufferedProgress = usePlayerBufferedProgress();
  const audioPlayerRef = usePlayerRef();
  const currentDuration = usePlayerDuration();
  const isBuffering = usePlayerIsBuffering();
  const isPlaying = usePlayerIsPlaying();
  const { isSong } = usePlayerMediaType();
  const isRemoteActive = useIsRemoteControlActive();
  const remoteProjection = useRemotePlaybackProjection();
  const { t } = useTranslation();
  const contrast = useFullscreenContrast();

  const audioRef = useMemo(
    () => ({ current: audioPlayerRef }),
    [audioPlayerRef],
  );
  const {
    localProgress,
    isLocalSeeking: isSeeking,
    handleSeeking,
    handleSeeked,
  } = useAudioSeeking({ audioRef });

  // As on iOS, only this device's songs, once playback has waited a moment
  // for audio while meant to play; Pause stays meanwhile. Dragging hides it.
  const hasWaitedForAudio = useHasWaited(
    isSong && !isRemoteActive && isPlaying && isBuffering,
    BUFFERING_DELAY_MS,
  );

  const smoothRemoteProgress = useSmoothRemoteProgress({
    active: remoteProjection.active,
    isPlaying: remoteProjection.isPlaying,
    isWaiting: remoteProjection.isWaiting,
    progress: remoteProjection.progress,
    duration: remoteProjection.duration,
  });

  const effectiveProgress = remoteProjection.active
    ? smoothRemoteProgress
    : progress;
  const effectiveDuration = remoteProjection.active
    ? remoteProjection.duration
    : currentDuration;
  const position = isSeeking ? localProgress : effectiveProgress;
  const currentTime = convertSecondsToTime(position);

  const songDuration = useMemo(
    () => convertSecondsToTime(effectiveDuration ?? 0),
    [effectiveDuration],
  );
  // iOS counts down what is left; without a duration, as for a radio, the
  // total stays.
  const remainingTime =
    effectiveDuration && Number.isFinite(effectiveDuration)
      ? `-${convertSecondsToTime(Math.max(effectiveDuration - position, 0))}`
      : songDuration;

  const currentSong = usePlayerStore(
    (state) => state.songlist.currentSong,
    (a, b) => a?.id === b?.id,
  );
  const qualitySong = remoteProjection.active
    ? remoteProjection.song
    : isSong
      ? currentSong
      : null;
  const quality = qualitySong ? formatSongQuality(qualitySong) : null;

  const sliderProps = {
    variant: "secondary" as const,
    defaultValue: [0] as [number],
    value: (isSeeking ? [localProgress] : [effectiveProgress]) as [number],
    max: effectiveDuration ?? 0,
    step: 1,
    showsBuffering: hasWaitedForAudio && !isSeeking,
    bufferedProgress: isRemoteActive ? 0 : bufferedProgress,
    className: "w-full h-2 md:h-3",
    onValueChange: ([value]: [number]) => handleSeeking(value),
    onValueCommit: ([value]: [number]) => handleSeeked(value),
    "data-vaul-no-drag": true,
    "aria-label": t("player.tooltips.progress"),
    contrast,
  };

  if (stacked) {
    return (
      <div className="w-full">
        <ProgressSlider {...sliderProps} />
        {/* As on iOS, the song's format sits between the times. */}
        <div className="mt-1 grid grid-cols-[1fr_auto_1fr] items-center gap-2">
          <div className="tabular-nums text-foreground/50 text-xs">
            {currentTime}
          </div>
          {quality ? (
            <div
              className={clsx(
                "min-w-0 truncate rounded-full px-1.5 py-0.5 text-[11px] font-semibold leading-[13px]",
                contrast.isBackdropDark
                  ? "bg-white/[0.12] text-white/60"
                  : "bg-foreground/[0.12] text-foreground/60",
              )}
              data-testid="fullscreen-song-quality"
            >
              {quality}
            </div>
          ) : (
            <div />
          )}
          <div className="text-right tabular-nums text-foreground/50 text-xs">
            {remainingTime}
          </div>
        </div>
      </div>
    );
  }

  return (
    <div className="flex items-center gap-2 md:gap-3 w-full">
      <div
        className={`min-w-[36px] md:min-w-[42px] text-right tabular-nums text-foreground/70 ${
          thin ? "text-xs" : "text-xs md:text-sm"
        }`}
      >
        {currentTime}
      </div>

      <ProgressSlider {...sliderProps} />

      <div
        className={`min-w-[36px] md:min-w-[42px] text-left tabular-nums text-foreground/70 ${
          thin ? "text-xs" : "text-xs md:text-sm"
        }`}
      >
        {songDuration}
      </div>
    </div>
  );
}
