import { Pause, Play, SkipForward } from "lucide-react";
import { memo, useCallback, useEffect, useMemo, useRef, useState } from "react";
import { useTranslation } from "react-i18next";
import { toast } from "react-toastify";
import { MiniPlayerButton } from "@/app/components/mini-player/button";
import { PlayerMoreButton } from "@/app/components/player/more-button";
import { RadioInfo } from "@/app/components/player/radio-info";
import { TrackInfo } from "@/app/components/player/track-info";
import { PlayerDeviceButton } from "@/app/components/remote-control/device-button";
import { DevicePanel } from "@/app/components/remote-control/device-panel";
import { HandoffConfirmationDialog } from "@/app/components/remote-control/handoff-confirmation-dialog";
import { useDevicePlaybackActions } from "@/app/components/remote-control/use-device-playback-actions";
import { useRemotePlaybackProjection } from "@/app/components/remote-control/use-remote-playback-projection";
import { Button } from "@/app/components/ui/button";
import { useAudioSource } from "@/app/hooks/use-audio-source";
import { useCoordinationReconnectOnOpen } from "@/app/hooks/use-coordination-reconnect-on-open";
import { useNativeForegroundSync } from "@/app/hooks/use-native-foreground-sync";
import { getNetworkStatus } from "@/app/hooks/use-network-status";
import { usePlayHistory } from "@/app/hooks/use-play-history";
import { usePlayerBarPull } from "@/app/hooks/use-player-bar-pull";
import { usePlayerBreakpoint } from "@/app/hooks/use-player-breakpoint";
import { usePreloadAudio } from "@/app/hooks/use-preload-audio";
import { useScrobble } from "@/app/hooks/use-scrobble";
import { useSleepTimer } from "@/app/hooks/use-sleep-timer";
import { useTrackSwipe } from "@/app/hooks/use-track-swipe";
import { isCompanionPreviewId } from "@/companion/preview-song";
import { cn } from "@/lib/utils";
import {
  getAudioDurationSeconds,
  getAudioProgressSnapshot,
  getBufferedTime,
  type PlaybackMetadata,
  shouldUseNativePlaybackBackend,
} from "@/player/playback";
import { openFullscreenPlayerWithHistory } from "@/routes/fullscreenRouter";
import {
  type AudioSourceDescriptor,
  audioSourceResolver,
  getAudioSourceUrl,
} from "@/service/cache";
import {
  useIsRemoteControlActive,
  useMainDrawerState,
  usePlayerActions,
  usePlayerAdjacentSongs,
  usePlayerIsPlaying,
  usePlayerIsTransitioning,
  usePlayerLoop,
  usePlayerMediaType,
  usePlayerPrevAndNext,
  usePlayerSonglist,
  usePlayerStore,
  useReplayGainState,
} from "@/store/player.store";
import { useSidebar } from "@/store/ui.store";
import { LoopState } from "@/types/playerContext";
import { hasMiniPlayerSupport } from "@/utils/browser";
import {
  getCoverArtUrlFromSongPreference,
  useSongUsesAlbumCover,
} from "@/utils/coverArt";
import { logger } from "@/utils/logger";
import {
  type ReplayGainParams,
  resolveReplayGainParams,
} from "@/utils/replayGain";
import { AudioPlayer } from "./audio";
import { PlayerClearQueueButton } from "./clear-queue-button";
import { PlayerControls } from "./controls";
import { PlayerLikeButton } from "./like-button";
import { PlayerLyricsButton } from "./lyrics-button";
import { PlayerProgress } from "./progress";
import { PlayerQueueButton } from "./queue-button";
import { PlayerVolume } from "./volume";

const MemoTrackInfo = memo(TrackInfo);
const MemoRadioInfo = memo(RadioInfo);
const MemoPlayerControls = memo(PlayerControls);
const MemoPlayerProgress = memo(PlayerProgress);
const MemoPlayerLikeButton = memo(PlayerLikeButton);
const MemoPlayerQueueButton = memo(PlayerQueueButton);
const MemoPlayerClearQueueButton = memo(PlayerClearQueueButton);
const MemoPlayerVolume = memo(PlayerVolume);
const MemoLyricsButton = memo(PlayerLyricsButton);
const MemoPlayerMoreButton = memo(PlayerMoreButton);
const MemoMiniPlayerButton = memo(MiniPlayerButton);
const MemoAudioPlayer = memo(AudioPlayer);

export function Player() {
  const { t } = useTranslation();
  const isMobile = usePlayerBreakpoint();
  const fullscreenPlayerOpen = usePlayerStore(
    (state) => state.playerState.fullscreenPlayerOpen,
  );
  const [panelOpen, setPanelOpen] = useState(false);
  const reconnectCoordinationOnOpen = useCoordinationReconnectOnOpen();
  const deviceActions = useDevicePlaybackActions();

  const handleDevicePanelOpenChange = useCallback(
    (open: boolean) => {
      setPanelOpen(open);
      reconnectCoordinationOnOpen(open);
    },
    [reconnectCoordinationOnOpen],
  );

  useEffect(() => {
    const handleOpen = () => {
      if (!isMobile || !fullscreenPlayerOpen) handleDevicePanelOpenChange(true);
    };
    window.addEventListener("open-device-panel", handleOpen);
    return () => window.removeEventListener("open-device-panel", handleOpen);
  }, [handleDevicePanelOpenChange, isMobile, fullscreenPlayerOpen]);

  useEffect(() => {
    if (fullscreenPlayerOpen) setPanelOpen(false);
  }, [fullscreenPlayerOpen]);

  const radioLabel = t("radios.label");
  const playerBarRef = useRef<HTMLDivElement>(null);
  const audioRef = useRef<HTMLAudioElement>(null);
  const radioRef = useRef<HTMLAudioElement>(null);
  const {
    setAudioPlayerRef,
    setRadioPlayerRef,
    setCurrentDuration,
    setIsBuffering: setStoreIsBuffering,
    setBufferedProgress,
    setProgress,
    setPlayingState,
    setIsScrubbing,
    setIsTransitioning,
    handleSongEnded,
    getCurrentProgress,
    togglePlayPause,
    playNextSong,
    playPrevSongNow,
  } = usePlayerActions();
  const { currentList, currentSongIndex, radioList } = usePlayerSonglist();
  const isPlaying = usePlayerIsPlaying();
  const { isSong, isRadio } = usePlayerMediaType();
  const loopState = usePlayerLoop();
  const isRemoteControlActive = useIsRemoteControlActive();
  const { replayGainType, replayGainPreAmp, replayGainDefaultGain } =
    useReplayGainState();
  const { hasNext } = usePlayerPrevAndNext();
  const adjacentSongs = usePlayerAdjacentSongs();
  const remoteProjection = useRemotePlaybackProjection();
  const { isCollapsed: isSidebarCollapsed } = useSidebar();
  const { mainDrawerState } = useMainDrawerState();

  usePlayHistory();
  useScrobble();
  usePreloadAudio();
  useNativeForegroundSync();
  useSleepTimer();

  const isTransitioning = usePlayerIsTransitioning();

  useEffect(() => {
    if (!isTransitioning) return;
    const timeout = setTimeout(() => {
      const current = usePlayerStore.getState().playerState.isTransitioning;
      if (current) {
        logger.info(
          `[isTransitioning] timeout fallback, clearing isTransitioning`,
        );
        setIsTransitioning(false);
      }
    }, 5000);
    return () => clearTimeout(timeout);
  }, [isTransitioning, setIsTransitioning]);

  const song = currentList[currentSongIndex] ?? null;
  const radio = radioList[currentSongIndex];
  const displaySong = remoteProjection.song ?? song;
  // Paging by swipe follows this device's own queue.
  const canSwipeTracks =
    isSong && !!song && !isRemoteControlActive && !remoteProjection.active;
  const { strip: trackSwipe, handlers: trackSwipeHandlers } = useTrackSwipe({
    previous: canSwipeTracks ? adjacentSongs.previous : null,
    current: displaySong ?? undefined,
    next: canSwipeTracks ? adjacentSongs.next : null,
    enabled: canSwipeTracks,
    onNext: playNextSong,
    onPrevious: playPrevSongNow,
  });
  usePlayerBarPull(playerBarRef, {
    enabled: !!displaySong || !!radio,
    onOpen: () => openFullscreenPlayerWithHistory("playing"),
  });
  const displayIsPlaying = remoteProjection.active
    ? remoteProjection.isPlaying
    : isPlaying;
  const displayHasNext = remoteProjection.active
    ? remoteProjection.hasNext
    : hasNext;
  const displayLoopState = remoteProjection.active
    ? remoteProjection.loopState
    : loopState;
  const songId = song?.id;
  const { source: audioSource, resolvedSongId } = useAudioSource(song?.id);
  const audioSrc = audioSource ? getAudioSourceUrl(audioSource) : "";
  const radioSource = useMemo<AudioSourceDescriptor | null>(() => {
    if (!radio) return null;

    return audioSourceResolver.resolveRadioSource(radio.streamUrl, radio.id);
  }, [radio]);
  // The artwork follows the song's cover choice, so toggling it updates the
  // system media artwork of the playing song.
  const songUsesAlbumCover = useSongUsesAlbumCover(song?.albumId);
  // biome-ignore lint/correctness/useExhaustiveDependencies: songUsesAlbumCover changes the resolved artwork
  const songMetadata = useMemo<PlaybackMetadata | null>(() => {
    if (!song) return null;

    return {
      title: song.title,
      artist: song.artist,
      album: song.album,
      duration: song.duration,
      // A preview's cover art ID carries no token; the native player
      // resolves it into artwork a system media surface may show.
      artworkUrl: isCompanionPreviewId(song.coverArt)
        ? song.coverArt
        : getCoverArtUrlFromSongPreference({
            coverArt: song.coverArt,
            coverArtType: "song",
            albumId: song.albumId,
            size: "300",
          }),
    };
  }, [song, songUsesAlbumCover]);
  const radioMetadata = useMemo<PlaybackMetadata | null>(() => {
    if (!radio) return null;

    return {
      title: radio.name,
      artist: radioLabel,
      album: "",
    };
  }, [radio, radioLabel]);

  const getAudioRef = useCallback(() => {
    if (isRadio) return radioRef;

    return audioRef;
  }, [isRadio]);

  // A wide bar shows the progress along the bottom of the song column.
  const progressFooter = useMemo(
    () =>
      isSong ? <MemoPlayerProgress audioRef={getAudioRef()} /> : undefined,
    [isSong, getAudioRef],
  );

  useEffect(() => {
    if (!isSong || !songId) return;
    if (isRemoteControlActive) return;
    setBufferedProgress(0);

    const currentAudio = audioRef.current;
    if (
      currentAudio &&
      currentAudio !== usePlayerStore.getState().playerState.audioPlayerRef
    ) {
      setAudioPlayerRef(currentAudio);
    }
  }, [
    isRemoteControlActive,
    isSong,
    setAudioPlayerRef,
    songId,
    setBufferedProgress,
  ]);

  useEffect(() => {
    if (!isSong || isRemoteControlActive) return;

    const currentAudio = audioRef.current;
    if (
      currentAudio &&
      currentAudio !== usePlayerStore.getState().playerState.audioPlayerRef
    ) {
      setAudioPlayerRef(currentAudio);
    }

    return () => {
      const storedRef = usePlayerStore.getState().playerState.audioPlayerRef;
      if (storedRef === currentAudio) {
        setAudioPlayerRef(null);
      }
    };
  }, [isRemoteControlActive, isSong, setAudioPlayerRef]);

  useEffect(() => {
    if (!isRadio || isRemoteControlActive) return;

    const currentRadio = radioRef.current;
    if (
      currentRadio &&
      currentRadio !== usePlayerStore.getState().playerState.radioPlayerRef
    ) {
      setRadioPlayerRef(currentRadio);
    }

    return () => {
      const storedRef = usePlayerStore.getState().playerState.radioPlayerRef;
      if (storedRef === currentRadio) {
        setRadioPlayerRef(null);
      }
    };
  }, [isRemoteControlActive, isRadio, setRadioPlayerRef]);

  const updateAudioDuration = useCallback(() => {
    const audio = getAudioRef().current;
    if (!audio) return;

    const roundedDuration = getAudioDurationSeconds(audio);
    if (roundedDuration !== null) {
      const currentDur = usePlayerStore.getState().playerState.currentDuration;
      if (currentDur !== roundedDuration) {
        setCurrentDuration(roundedDuration);
      }
    }
  }, [getAudioRef, setCurrentDuration]);

  const setupDuration = useCallback(() => {
    const audio = getAudioRef().current;
    if (!audio) return;

    if (isSong) {
      updateAudioDuration();
    }

    const progress = getCurrentProgress();
    audio.currentTime = progress;
  }, [getAudioRef, isSong, updateAudioDuration, getCurrentProgress]);

  const setupProgress = useCallback(() => {
    const audio = getAudioRef().current;
    if (!audio) return;

    if (usePlayerStore.getState().playerProgress.isScrubbing) return;

    const { progress, bufferedProgress } = getAudioProgressSnapshot(audio);
    setProgress(progress);

    if (audio.buffered.length > 0) {
      setBufferedProgress(bufferedProgress);
    }
  }, [getAudioRef, setProgress, setBufferedProgress]);

  const trackReplayGain = useMemo(
    (): ReplayGainParams =>
      resolveReplayGainParams(
        song?.replayGain,
        replayGainType,
        replayGainPreAmp,
        replayGainDefaultGain,
      ),
    [song, replayGainType, replayGainPreAmp, replayGainDefaultGain],
  );

  const handleFooterClick = useCallback(
    (event: React.MouseEvent) => {
      if (!isMobile || window.innerWidth >= 768) return;
      // A pull up may already have opened it.
      if (usePlayerStore.getState().playerState.fullscreenPlayerOpen) return;

      // Check if the click target is a control button or interactive element
      const target = event.target as HTMLElement;
      const isControlButton = target.closest("button") !== null;
      const isSlider = target.closest('[role="slider"]') !== null;
      const isInteractive = isControlButton || isSlider;

      if (!isInteractive) {
        openFullscreenPlayerWithHistory("playing");
      }
    },
    [isMobile],
  );

  const handleAudioPlay = useCallback(
    () => setPlayingState(true),
    [setPlayingState],
  );
  const handleAudioPause = useCallback(
    () => setPlayingState(false),
    [setPlayingState],
  );
  const handleAudioWaiting = useCallback(
    () => setStoreIsBuffering(true),
    [setStoreIsBuffering],
  );
  const handleAudioPlaying = useCallback(
    () => setStoreIsBuffering(false),
    [setStoreIsBuffering],
  );
  const handleAudioCanPlay = useCallback(() => {
    setStoreIsBuffering(false);
    updateAudioDuration();
  }, [setStoreIsBuffering, updateAudioDuration]);

  // biome-ignore lint/correctness/useExhaustiveDependencies: songId and audioRef needed for debug logging
  const handleSongCanPlay = useCallback(() => {
    const audio = audioRef.current;
    logger.info(
      `[onCanPlay] songId=${songId} | duration=${audio?.duration?.toFixed(2)} | isTransitioning=${usePlayerStore.getState().playerState.isTransitioning} | isPlaying=${usePlayerStore.getState().playerState.isPlaying} | audio.paused=${audio?.paused}`,
    );
    setStoreIsBuffering(false);
    updateAudioDuration();
    setIsTransitioning(false);
  }, [
    setStoreIsBuffering,
    updateAudioDuration,
    setIsTransitioning,
    songId,
    audioRef,
  ]);

  const handleAudioSeeked = useCallback(() => {
    if (usePlayerStore.getState().playerProgress.isScrubbing) {
      setIsScrubbing(false);
    }
  }, [setIsScrubbing]);

  const handleAudioProgress = useCallback(
    (e: React.SyntheticEvent<HTMLAudioElement>) => {
      const audio = e.currentTarget;
      if (audio.buffered.length > 0) {
        setBufferedProgress(getBufferedTime(audio));
      }
    },
    [setBufferedProgress],
  );

  // Playback has given up: offer Play, which loads the audio again. Electron's
  // native audio has already reported that it stopped.
  const stopAfterError = useCallback(() => {
    setStoreIsBuffering(false);
    if (!shouldUseNativePlaybackBackend()) setPlayingState(false);
  }, [setPlayingState, setStoreIsBuffering]);

  const handlePlaybackError = useCallback(() => {
    setBufferedProgress(0);
    setIsTransitioning(false);
    stopAfterError();
    toast.error(
      t(
        getNetworkStatus().isOnline
          ? "warnings.songError"
          : "offline.disconnected",
      ),
    );
  }, [t, setBufferedProgress, setIsTransitioning, stopAfterError]);

  const handleRadioPlaybackError = useCallback(() => {
    stopAfterError();
    toast.error(t("radios.error"));
  }, [t, stopAfterError]);

  const handleReplayGainError = useCallback(() => {
    toast.error(t("warnings.songError"));
  }, [t]);

  return (
    <footer
      className={cn(
        "fixed bottom-[--bottom-nav-height] left-0 right-0 z-40 flex h-[--player-height] w-full items-center border-t bg-background pl-safe-left pr-safe-right",
        // A wide window's bar floats over the pages, centered in the content
        // column, as on iPad. Only the bar itself takes the pointer.
        "md:pointer-events-none md:bottom-[max(0.75rem,calc(var(--safe-area-bottom)+0.25rem))] md:left-mini-sidebar md:h-[68px] md:w-auto md:justify-center md:border-t-0 md:bg-transparent md:px-0 md:transition-[right] md:duration-300 md:ease-in-out",
        isSidebarCollapsed ? "xl:left-mini-sidebar" : "xl:left-sidebar",
        mainDrawerState
          ? "md:right-safe-right lg:right-right-panel"
          : "md:right-safe-right",
      )}
      onClick={handleFooterClick}
    >
      <div
        ref={playerBarRef}
        className={cn(
          // Vertical drags pull the player open instead of panning the page.
          "player-bar h-full w-full touch-pinch-zoom",
          "md:pointer-events-auto md:w-player-bar md:rounded-full md:border md:bg-background md:shadow-lg",
          !isSidebarCollapsed && "xl:w-player-bar-docked",
        )}
        data-testid="player-bar"
      >
        <div className="grid h-full w-full grid-cols-[1fr_auto] gap-3 px-3 md:flex md:items-center md:gap-3.5 md:px-4">
          {/* The song: artwork, title and artists, and along the bottom of a
              wide bar the progress, as on the Mac */}
          <div
            className="player-bar-song flex w-full min-w-0 touch-pinch-zoom items-center gap-1 md:relative md:flex-1 md:gap-2 md:self-stretch"
            {...trackSwipeHandlers}
          >
            {(isSong || remoteProjection.active) && (
              <MemoTrackInfo song={displaySong} swipe={trackSwipe} />
            )}
            {!remoteProjection.active && isRadio && (
              <MemoRadioInfo radio={radio} />
            )}
            {progressFooter && (
              <div className="hidden md:contents">{progressFooter}</div>
            )}
          </div>
          {/* The transport, at the leading end of a wide bar as on iPad */}
          <div className="hidden shrink-0 md:order-first md:flex">
            <MemoPlayerControls song={displaySong} radio={radio} />
          </div>
          {/* Mobile Controls - Only Play/Pause and Next */}
          <div className="flex md:hidden items-center gap-0.5">
            <Button
              variant="ghost"
              disabled={!displaySong && !radio}
              onClick={togglePlayPause}
              data-testid={`player-button-${displayIsPlaying ? "pause" : "play"}`}
              className="size-11 p-0"
            >
              {displayIsPlaying ? (
                <Pause className="text-foreground fill-foreground size-5" />
              ) : (
                <Play className="text-foreground fill-foreground size-5" />
              )}
            </Button>
            <Button
              variant="ghost"
              disabled={
                (!displaySong && !radio) ||
                (!displayHasNext && displayLoopState !== LoopState.All)
              }
              onClick={playNextSong}
              data-testid="player-button-next-mobile"
              className="size-11 p-0"
              unfocusable
            >
              <SkipForward className="text-foreground fill-foreground size-5" />
            </Button>
          </div>
          {/* Favorite, lyrics, the queue, the volume and the devices. A
              narrow bar leaves out Favorite and the mini player button. */}
          <div className="hidden shrink-0 items-center gap-0.5 md:flex">
            {isSong && (
              <div className="player-bar-secondary">
                <MemoPlayerLikeButton disabled={!song} />
              </div>
            )}
            <MemoPlayerMoreButton
              song={displaySong}
              disabled={!displaySong && !radio}
            />
            {isSong && (
              <>
                <MemoLyricsButton disabled={!song} />
                <MemoPlayerQueueButton disabled={!song} />
              </>
            )}
            {isRadio && <MemoPlayerClearQueueButton disabled={!radio} />}

            <MemoPlayerVolume
              audioRef={getAudioRef()}
              disabled={!song && !radio}
            />

            {!isMobile && (
              <DevicePanel
                open={panelOpen}
                onOpenChange={handleDevicePanelOpenChange}
                actions={deviceActions}
                trigger={
                  <PlayerDeviceButton isActive={deviceActions.isControlling} />
                }
              />
            )}

            {isSong && hasMiniPlayerSupport && (
              <div className="player-bar-tertiary">
                <MemoMiniPlayerButton />
              </div>
            )}
          </div>
        </div>
      </div>

      {isSong && song && !isRemoteControlActive && (
        <MemoAudioPlayer
          audioSource={audioSource}
          replayGain={trackReplayGain}
          metadata={songMetadata}
          src={audioSrc}
          songId={resolvedSongId}
          autoPlay={isPlaying}
          audioRef={audioRef}
          onPlay={handleAudioPlay}
          onPause={handleAudioPause}
          onLoadedMetadata={setupDuration}
          onDurationChange={updateAudioDuration}
          onTimeUpdate={setupProgress}
          onProgress={handleAudioProgress}
          onEnded={handleSongEnded}
          onWaiting={handleAudioWaiting}
          onPlaying={handleAudioPlaying}
          onCanPlay={handleSongCanPlay}
          onSeeked={handleAudioSeeked}
          onPlaybackError={handlePlaybackError}
          onReplayGainError={handleReplayGainError}
          data-testid="player-song-audio"
        />
      )}

      {isRadio && radio && !isRemoteControlActive && (
        <MemoAudioPlayer
          audioSource={radioSource}
          metadata={radioMetadata}
          src={radio.streamUrl}
          autoPlay={isPlaying}
          audioRef={radioRef}
          onPlay={handleAudioPlay}
          onPause={handleAudioPause}
          onWaiting={handleAudioWaiting}
          onPlaying={handleAudioPlaying}
          onCanPlay={handleAudioCanPlay}
          onPlaybackError={handleRadioPlaybackError}
          data-testid="player-radio-audio"
        />
      )}

      {isMobile && !fullscreenPlayerOpen && (
        <DevicePanel
          open={panelOpen}
          onOpenChange={handleDevicePanelOpenChange}
          actions={deviceActions}
        />
      )}

      <HandoffConfirmationDialog
        open={deviceActions.isConfirmationOpen}
        onOpenChange={deviceActions.setIsConfirmationOpen}
        pendingDevice={deviceActions.pendingDevice}
        onConfirm={deviceActions.confirmLocalReplacement}
        onCancel={deviceActions.cancelPendingHandoff}
      />
    </footer>
  );
}
