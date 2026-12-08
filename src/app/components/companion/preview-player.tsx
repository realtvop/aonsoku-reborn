import { clampLinearGain } from "@aonsoku/core/playback-shared";
import { Loader2, Pause, Play, X } from "lucide-react";
import { useEffect, useMemo, useRef, useState } from "react";
import { useTranslation } from "react-i18next";
import { toast } from "react-toastify";
import { Button } from "@/app/components/ui/button";
import { usePreviewStore } from "@/companion/preview-store";
import { cn } from "@/lib/utils";
import {
  usePlayerIsPlaying,
  usePlayerStore,
  usePlayerVolume,
  useReplayGainState,
} from "@/store/player.store";
import { getPlaybackCapabilities } from "@/utils/capabilities";
import { convertSecondsToTime } from "@/utils/convertSecondsToTime";
import { calculateReplayGain } from "@/utils/replayGain";
import { perceptualToGain } from "@/utils/volume";

/**
 * Floating preview player for Companion search results, staged artifacts and
 * library files. It owns its own <audio> element: pausing the main player is
 * the only interaction with it, through the shared playback action. It plays
 * at the volume an untagged song would: the volume slider and, with
 * ReplayGain on, its default gain and pre-amp (previews carry no tags).
 */
export function CompanionPreviewPlayer() {
  const { t } = useTranslation();
  const audioRef = useRef<HTMLAudioElement>(null);
  const item = usePreviewStore((state) => state.item);
  const playing = usePreviewStore((state) => state.playing);
  const setPlaying = usePreviewStore((state) => state.setPlaying);
  const stop = usePreviewStore((state) => state.stop);
  const mainIsPlaying = usePlayerIsPlaying();
  const { volume } = usePlayerVolume();
  const { replayGainEnabled, replayGainPreAmp, replayGainDefaultGain } =
    useReplayGainState();
  const [time, setTime] = useState(0);
  const [duration, setDuration] = useState(0);
  const [loading, setLoading] = useState(false);

  const outputVolume = useMemo(() => {
    const base = getPlaybackCapabilities().requiresSystemVolume
      ? 1
      : perceptualToGain(volume);
    if (!replayGainEnabled) return clampLinearGain(base);
    // An untagged song: the default gain, a peak of 1 (so never above 1).
    const gain = calculateReplayGain({
      gain: replayGainDefaultGain,
      peak: 1,
      preAmp: replayGainPreAmp,
    });
    return clampLinearGain(base * gain);
  }, [volume, replayGainEnabled, replayGainPreAmp, replayGainDefaultGain]);

  useEffect(() => {
    const audio = audioRef.current;
    if (audio) audio.volume = outputVolume;
  }, [outputVolume]);

  // A new source: load it and start from the beginning.
  useEffect(() => {
    const audio = audioRef.current;
    if (!audio) return;
    if (!item) {
      audio.pause();
      audio.removeAttribute("src");
      audio.load();
      setTime(0);
      setDuration(0);
      return;
    }
    audio.src = item.src;
    setTime(0);
    setDuration(0);
  }, [item]);

  useEffect(() => {
    const audio = audioRef.current;
    if (!audio || !item) return;
    if (playing) {
      const { playerState, actions } = usePlayerStore.getState();
      if (playerState.isPlaying) actions.setPlayingState(false);
      audio.play().catch((error: unknown) => {
        if (error instanceof DOMException && error.name === "AbortError") {
          return;
        }
        setPlaying(false);
      });
    } else {
      audio.pause();
    }
  }, [playing, item, setPlaying]);

  // The main player takes over: the preview steps aside.
  useEffect(() => {
    if (mainIsPlaying && usePreviewStore.getState().playing) {
      setPlaying(false);
    }
  }, [mainIsPlaying, setPlaying]);

  return (
    <>
      <audio
        ref={audioRef}
        preload="auto"
        onTimeUpdate={(event) => setTime(event.currentTarget.currentTime)}
        onDurationChange={(event) => {
          const value = event.currentTarget.duration;
          setDuration(Number.isFinite(value) ? value : 0);
        }}
        onWaiting={() => setLoading(true)}
        onPlaying={() => setLoading(false)}
        onCanPlay={() => setLoading(false)}
        onEnded={() => setPlaying(false)}
        onError={() => {
          if (!usePreviewStore.getState().item) return;
          setLoading(false);
          setPlaying(false);
          toast.error(t("companion.preview.error"));
        }}
      >
        <track kind="captions" />
      </audio>
      {item && (
        <div
          className={cn(
            "fixed z-40 right-4 left-4 md:left-auto md:w-[360px]",
            "bottom-[calc(var(--player-height)+var(--bottom-nav-height)+0.75rem)]",
            "rounded-xl border bg-background/95 backdrop-blur shadow-lg p-3",
          )}
          role="region"
          aria-label={t("companion.preview.label")}
        >
          <div className="flex items-center gap-3">
            <div className="size-11 shrink-0 overflow-hidden rounded-md bg-muted">
              {item.artworkUrl && (
                <img
                  src={item.artworkUrl}
                  alt=""
                  className="size-full object-cover"
                  loading="lazy"
                />
              )}
            </div>
            <div className="min-w-0 flex-1">
              <p className="truncate text-sm font-medium" title={item.title}>
                {item.title}
              </p>
              <p
                className="truncate text-xs text-muted-foreground"
                title={item.subtitle || undefined}
              >
                {item.subtitle || t("companion.preview.notice")}
              </p>
            </div>
            <Button
              size="icon"
              variant="ghost"
              className="size-9 rounded-full"
              onClick={() => setPlaying(!playing)}
              aria-label={t("companion.preview.label")}
            >
              {loading && playing ? (
                <Loader2 className="size-4 animate-spin" />
              ) : playing ? (
                <Pause className="size-4 fill-current" />
              ) : (
                <Play className="size-4 fill-current" />
              )}
            </Button>
            <Button
              size="icon"
              variant="ghost"
              className="size-9 rounded-full"
              onClick={stop}
              aria-label={t("companion.preview.close")}
            >
              <X className="size-4" />
            </Button>
          </div>
          <div className="mt-2 flex items-center gap-2 text-[11px] tabular-nums text-muted-foreground">
            <span>{convertSecondsToTime(time)}</span>
            <input
              type="range"
              min={0}
              max={duration || 0}
              step={0.1}
              value={Math.min(time, duration || 0)}
              disabled={!duration}
              onChange={(event) => {
                const audio = audioRef.current;
                if (!audio) return;
                audio.currentTime = Number(event.target.value);
                setTime(audio.currentTime);
              }}
              className="h-1 flex-1 cursor-pointer accent-primary"
              aria-label={t("companion.preview.label")}
            />
            <span>{duration ? convertSecondsToTime(duration) : "--:--"}</span>
          </div>
        </div>
      )}
    </>
  );
}
