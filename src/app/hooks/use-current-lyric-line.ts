import { useQuery } from "@tanstack/react-query";
import { useCallback, useEffect, useMemo, useRef, useState } from "react";
import {
  useRemotePlaybackProjection,
  useSmoothRemoteProgress,
} from "@/app/components/remote-control/use-remote-playback-projection";
import { isCompanionPreviewId } from "@/companion/preview-song";
import { shouldUseNativePlaybackBackend } from "@/player/playback";
import {
  getCustomLyricsSongKey,
  getSelectedCustomLyrics,
} from "@/service/lyrics";
import { subsonic } from "@/service/subsonic";
import { useIsOnline } from "@/store/cache.store";
import {
  useIsRemoteControlActive,
  useLyricsSettings,
  usePlayerCurrentSong,
  usePlayerIsPlaying,
  usePlayerRef,
  usePlayerStore,
} from "@/store/player.store";
import type { IStructuredLyric } from "@/types/responses/song";
import {
  areLyricsSynced,
  convertLrcToAMLL,
  convertStructuredToAMLL,
} from "@/utils/lrc-converter";
import { queryKeys } from "@/utils/queryKeys";

const STALE_TIME = 5 * 60 * 1000;

interface SyncedLine {
  startTime: number;
  endTime: number;
  text: string;
}

function extractSyncedLinesFromStructured(
  structured: IStructuredLyric[],
  songDurationMs?: number,
): SyncedLine[] {
  const synced = structured.find((s) => s.synced);
  if (!synced) return [];

  const amlLines = convertStructuredToAMLL(synced, undefined, songDurationMs);
  return amlLines.map((l) => ({
    startTime: l.startTime,
    endTime: l.endTime,
    text: l.words.map((w) => w.word).join(""),
  }));
}

function extractSyncedLinesFromLrc(
  lrc: string,
  songDurationMs?: number,
): SyncedLine[] {
  const lines = convertLrcToAMLL(lrc, songDurationMs);
  return lines.map((line) => ({
    startTime: line.startTime,
    endTime: line.endTime,
    text: line.words.map((w) => w.word).join(""),
  }));
}

function findCurrentLine(
  lines: SyncedLine[],
  currentTimeMs: number,
): string | null {
  let bestLine: SyncedLine | null = null;

  for (const line of lines) {
    if (currentTimeMs >= line.startTime && currentTimeMs < line.endTime) {
      return line.text || null;
    }
    if (line.startTime <= currentTimeMs) {
      bestLine = line;
    }
  }

  // Return the closest previous line when no exact match is found
  // (covers gaps between lyrics, before first line, and after last line)
  return bestLine?.text || lines[0]?.text || null;
}

export function useCurrentLyricLine() {
  const localCurrentSong = usePlayerCurrentSong();
  const remoteProjection = useRemotePlaybackProjection();
  const smoothRemoteProgress = useSmoothRemoteProgress({
    active: remoteProjection.active,
    isPlaying: remoteProjection.isPlaying,
    isWaiting: remoteProjection.isWaiting,
    progress: remoteProjection.progress,
    duration: remoteProjection.duration,
  });
  const currentSong = remoteProjection.song ?? localCurrentSong;
  const playerRef = usePlayerRef();
  const isOnline = useIsOnline();
  const localIsPlaying = usePlayerIsPlaying();
  const isRemoteControlActive = useIsRemoteControlActive();
  const isPlaying = remoteProjection.active
    ? remoteProjection.isPlaying
    : localIsPlaying;
  const {
    sourcePriority,
    customServerEnabled,
    customServerUrl,
    selectedCustomLyrics,
  } = useLyricsSettings();

  const {
    id: songId,
    artist,
    title,
    album,
    duration,
    path,
  } = currentSong || {};
  // The library knows no lyrics of a Companion preview; the sources that go
  // by title and artist are asked as usual.
  const isPreview = isCompanionPreviewId(songId);
  const songDurationMs = duration ? duration * 1000 : undefined;
  const selectedCustomLyricsEntry = currentSong
    ? getSelectedCustomLyrics(
        selectedCustomLyrics,
        getCustomLyricsSongKey({
          artist: currentSong.artist,
          title: currentSong.title,
          album: currentSong.album,
          duration: currentSong.duration,
          path: currentSong.path,
        }),
      )
    : undefined;
  const selectedCustomLyricsKey = selectedCustomLyricsEntry?.key;
  const lyricsOffsetMs = (selectedCustomLyricsEntry?.offset ?? 0) * 1000;
  const offsetMsRef = useRef(lyricsOffsetMs);
  offsetMsRef.current = lyricsOffsetMs;
  const lyricsSettingsKey = [
    sourcePriority.join(","),
    customServerEnabled,
    customServerUrl,
    selectedCustomLyricsKey,
  ];

  const { data: lyrics } = useQuery({
    queryKey: [
      ...queryKeys.lyrics.plain,
      artist,
      title,
      album,
      duration,
      path,
      ...lyricsSettingsKey,
    ],
    queryFn: () =>
      artist && title
        ? subsonic.lyrics.getLyrics({ artist, title, album, duration, path })
        : Promise.resolve(null),
    enabled: isOnline && !!artist && !!title,
    staleTime: STALE_TIME,
  });

  const { data: structuredLyrics } = useQuery({
    queryKey: [...queryKeys.lyrics.structured, songId],
    queryFn: () =>
      songId
        ? subsonic.lyrics.getStructuredLyrics(songId)
        : Promise.resolve([]),
    enabled: !!songId && !isPreview,
    staleTime: STALE_TIME,
  });

  const syncedLines = useMemo((): SyncedLine[] => {
    if (!currentSong) return [];

    if (structuredLyrics && structuredLyrics.length > 0) {
      const lines = extractSyncedLinesFromStructured(
        structuredLyrics,
        songDurationMs,
      );
      if (lines.length > 0) return lines;
    }

    if (lyrics?.value && areLyricsSynced(lyrics.value)) {
      return extractSyncedLinesFromLrc(lyrics.value, songDurationMs);
    }

    return [];
  }, [structuredLyrics, lyrics, currentSong, songDurationMs]);

  const [currentLine, setCurrentLine] = useState<string | null>(null);
  const animationFrameRef = useRef<number>();
  const lastLineRef = useRef<string | null>(null);
  const syncedLinesRef = useRef(syncedLines);
  syncedLinesRef.current = syncedLines;

  const lastProgressRef = useRef(0);
  const lastProgressTimeRef = useRef(0);
  // A native backend leaves the audio element idle: follow the store's clock.
  const useNativeTime = shouldUseNativePlaybackBackend();
  const useStoreTime = useNativeTime || isRemoteControlActive;

  // biome-ignore lint/correctness/useExhaustiveDependencies: interpolate from resume, not from the pause
  useEffect(() => {
    lastProgressTimeRef.current = performance.now();
  }, [isPlaying]);

  useEffect(() => {
    const currentProgress = usePlayerStore.getState().playerProgress.progress;
    lastProgressRef.current = currentProgress * 1000;
    lastProgressTimeRef.current = performance.now();

    return usePlayerStore.subscribe(
      (state) => state.playerProgress.progress,
      (progress) => {
        lastProgressRef.current = progress * 1000;
        lastProgressTimeRef.current = performance.now();
      },
    );
  }, []);

  useEffect(() => {
    if (!remoteProjection.active) return;
    lastProgressRef.current = smoothRemoteProgress * 1000;
    lastProgressTimeRef.current = performance.now();
  }, [remoteProjection.active, smoothRemoteProgress]);

  const tick = useCallback(() => {
    if (!playerRef && !useStoreTime) return;

    const lines = syncedLinesRef.current;
    if (lines.length === 0) {
      if (lastLineRef.current !== null) {
        lastLineRef.current = null;
        setCurrentLine(null);
      }
      return;
    }

    let timeMs = 0;
    if (isRemoteControlActive) {
      timeMs = Math.floor(lastProgressRef.current);
    } else if (useNativeTime) {
      // Advance between the backend's progress reports, not past a stall.
      timeMs = Math.floor(
        isPlaying
          ? lastProgressRef.current +
              Math.min(performance.now() - lastProgressTimeRef.current, 1000)
          : lastProgressRef.current,
      );
    } else {
      timeMs = Math.floor((playerRef?.currentTime || 0) * 1000);
    }

    const line = findCurrentLine(lines, timeMs - offsetMsRef.current);
    if (line !== lastLineRef.current) {
      lastLineRef.current = line;
      setCurrentLine(line);
    }

    animationFrameRef.current = requestAnimationFrame(tick);
  }, [
    playerRef,
    isPlaying,
    isRemoteControlActive,
    useNativeTime,
    useStoreTime,
  ]);

  useEffect(() => {
    if (!isPlaying || syncedLines.length === 0) {
      if (animationFrameRef.current) {
        cancelAnimationFrame(animationFrameRef.current);
        animationFrameRef.current = undefined;
      }
      return;
    }

    animationFrameRef.current = requestAnimationFrame(tick);
    return () => {
      if (animationFrameRef.current) {
        cancelAnimationFrame(animationFrameRef.current);
      }
    };
  }, [isPlaying, syncedLines.length, tick]);

  // Set initial line position when paused with synced lyrics available
  useEffect(() => {
    if (isPlaying || (!playerRef && !useStoreTime) || syncedLines.length === 0)
      return;

    const updatePausedLine = () => {
      const timeMs = useStoreTime
        ? Math.floor(usePlayerStore.getState().playerProgress.progress * 1000)
        : Math.floor((playerRef?.currentTime || 0) * 1000);
      const line = findCurrentLine(syncedLines, timeMs - offsetMsRef.current);
      if (line !== lastLineRef.current) {
        lastLineRef.current = line;
        setCurrentLine(line);
      }
    };

    updatePausedLine();

    if (useStoreTime) {
      return usePlayerStore.subscribe(
        (state) => state.playerProgress.progress,
        () => {
          if (!usePlayerStore.getState().playerState.isPlaying) {
            updatePausedLine();
          }
        },
      );
    }
  }, [isPlaying, playerRef, syncedLines, useStoreTime]);

  // biome-ignore lint/correctness/useExhaustiveDependencies: reset on song change
  useEffect(() => {
    lastLineRef.current = null;
    setCurrentLine(null);
  }, [songId]);

  return { currentLine };
}
