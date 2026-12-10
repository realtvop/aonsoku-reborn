import clsx from "clsx";
import { RefObject, useState } from "react";
import { useTranslation } from "react-i18next";
import { ProgressSlider } from "@/app/components/ui/slider";
import { useAudioSeeking } from "@/app/hooks/use-audio-seeking";
import {
  useHasQueueSongs,
  useIsRemoteControlActive,
  usePlayerBufferedProgress,
  usePlayerDuration,
  usePlayerMediaType,
  usePlayerProgress,
} from "@/store/player.store";
import { convertSecondsToTime } from "@/utils/convertSecondsToTime";

interface PlayerProgressProps {
  audioRef: RefObject<HTMLAudioElement>;
}

/**
 * The wide bar's progress, as on the Mac (MacMiniPlayerProgress): a thin
 * line along the bottom of the song column, below the artwork. Pointed at,
 * it thickens, the times show just above it and the artwork and titles
 * behind them dim under a blur that grows toward the bottom
 * (`.player-bar-song` and `.player-bar-blur` in index.css).
 */
export function PlayerProgress({ audioRef }: PlayerProgressProps) {
  const { t } = useTranslation();
  const progress = usePlayerProgress();
  const bufferedProgress = usePlayerBufferedProgress();
  const currentDuration = usePlayerDuration();
  const hasQueueSongs = useHasQueueSongs();
  const { isSong } = usePlayerMediaType();
  const isRemoteActive = useIsRemoteControlActive();
  const [isHovered, setIsHovered] = useState(false);

  const { localProgress, isLocalSeeking, handleSeeking, handleSeeked } =
    useAudioSeeking({ audioRef });

  const duration = currentDuration ?? 0;
  const canScrub = !(isSong && !hasQueueSongs) && duration > 0;
  if (!canScrub) return null;

  const position = isLocalSeeking ? localProgress : progress;
  const isExpanded = isHovered || isLocalSeeking;

  return (
    <>
      <div
        className="player-bar-blur"
        data-expanded={isExpanded ? "" : undefined}
        aria-hidden
      >
        <div />
        <div />
        <div />
        <div />
      </div>
      <div
        className="absolute inset-x-0 bottom-0 h-3"
        data-player-progress=""
        data-expanded={isExpanded ? "" : undefined}
        data-track-swipe-ignore=""
        onPointerEnter={() => setIsHovered(true)}
        onPointerLeave={() => setIsHovered(false)}
      >
        <div className="absolute inset-x-0 bottom-0 flex flex-col">
          <div
            className={clsx(
              "pointer-events-none flex justify-between gap-1 text-[11px] font-medium leading-none tabular-nums text-foreground/80 transition-opacity duration-150",
              isExpanded ? "opacity-100" : "opacity-0",
            )}
            aria-hidden={!isExpanded}
          >
            <span data-testid="player-current-time">
              {convertSecondsToTime(position)}
            </span>
            <span data-testid="player-remaining-time">
              −{convertSecondsToTime(Math.max(duration - position, 0))}
            </span>
          </div>
          <ProgressSlider
            defaultValue={[0]}
            value={[position]}
            max={duration}
            step={1}
            hideThumb
            aria-label={t("player.tooltips.progress")}
            className={clsx(
              "transition-[height] duration-150 ease-out before:hidden",
              isExpanded ? "h-3.5" : "h-[9px]",
            )}
            trackClassName={
              isExpanded ? "h-2 bg-foreground/20" : "h-0.5 bg-foreground/15"
            }
            rangeClassName={
              isExpanded
                ? "rounded-none bg-foreground/90"
                : "rounded-none bg-foreground/65"
            }
            bufferedProgress={isRemoteActive ? 0 : bufferedProgress}
            onValueChange={([value]) => handleSeeking(value)}
            onValueCommit={([value]) => handleSeeked(value)}
            data-testid="player-progress-slider"
          />
        </div>
      </div>
    </>
  );
}
