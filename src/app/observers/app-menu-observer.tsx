import { useEffect, useRef, useState } from "react";
import { useTranslation } from "react-i18next";
import { requestCommandMenuOpen } from "@/app/components/command/open-request";
import {
  cancelSleepTimer,
  startEndOfTrackTimer,
  startSleepTimer,
} from "@/app/hooks/use-sleep-timer";
import { useSystemVolume } from "@/app/hooks/use-system-volume";
import { useLibraryCategories } from "@/app/layout/sidebar-items";
import { router } from "@/routes/router";
import { ROUTES } from "@/routes/routesList";
import { syncService } from "@/service/cache/sync-worker-adapter";
import { useAppStore } from "@/store/app.store";
import { useCacheStore } from "@/store/cache.store";
import { usePlayerStore } from "@/store/player.store";
import { usePlaylistsStore } from "@/store/playlists.store";
import { useSleepTimerStore } from "@/store/sleep-timer.store";
import { useUiStore } from "@/store/ui.store";
import { isDesktop } from "@/utils/desktop";
import type {
  AppMenuActionPayload,
  AppMenuState,
} from "../../../electron/preload/types";

const SLEEP_TIMER_PRESETS = [5, 10, 15, 30, 45, 60];
const SEEK_SECONDS = 10;

function historyState() {
  const index = window.history.state?.idx ?? 0;
  return {
    canGoBack: index > 0,
    canGoForward: index < window.history.length - 1,
  };
}

/**
 * Keeps the Electron app's macOS menu bar (`electron/main/core/menu.ts`)
 * in the renderer's language and state, and carries out its commands.
 */
export function AppMenuObserver() {
  if (!isDesktop() || !window.api?.updateAppMenu) return null;
  return <AppMenuBridge />;
}

function AppMenuBridge() {
  const { t, i18n } = useTranslation();
  const isSignedIn = useAppStore((s) => s.data.isServerConfigured);
  const isSidebarCollapsed = useUiStore((s) => s.sidebar.isCollapsed);
  const isPlaying = usePlayerStore((s) => s.playerState.isPlaying);
  const isRadio = usePlayerStore((s) => s.playerState.mediaType === "radio");
  const hasMedia = usePlayerStore(
    (s) =>
      s.songlist.contextQueue.songs.length > 0 ||
      s.songlist.userQueue.songs.length > 0 ||
      s.playerState.mediaType === "radio",
  );
  const duration = usePlayerStore((s) => s.playerState.currentDuration);
  const isShuffleActive = usePlayerStore((s) => s.songlist.isShuffleActive);
  const repeatMode = usePlayerStore((s) => s.playerState.loopState);
  const isSongStarred = usePlayerStore((s) => s.playerState.isSongStarred);
  const currentSong = usePlayerStore((s) => s.songlist.currentSong);
  const isNowPlayingOpen = usePlayerStore(
    (s) => s.playerState.fullscreenPlayerOpen,
  );
  const isDrawerOpen = usePlayerStore((s) => s.playerState.mainDrawerState);
  const isLyricsShown = usePlayerStore((s) => s.playerState.lyricsState);
  const isQueueShown = usePlayerStore((s) => s.playerState.queueState);
  const sleepTimer = useSleepTimerStore((s) =>
    !s.isActive ? "off" : s.mode === "end-of-track" ? "endOfTrack" : "duration",
  );
  const isSyncing = useCacheStore((s) => s.status.syncState.isSyncing);
  const isOnline = useCacheStore((s) => s.status.isOnline);
  const { visible: libraryCategories } = useLibraryCategories();
  const systemVolume = useSystemVolume();
  const [history, setHistory] = useState(historyState);

  useEffect(() => router.subscribe(() => setHistory(historyState())), []);

  const songId = currentSong?.id ?? "";
  const isPreview = songId.startsWith("companion-preview:");

  const state: AppMenuState = {
    labels: {
      file: t("appMenu.file"),
      edit: t("appMenu.edit"),
      view: t("appMenu.view"),
      window: t("appMenu.window"),
      help: t("appMenu.help"),
      about: t("appMenu.about"),
      settings: t("appMenu.settings"),
      newPlaylist: t("appMenu.newPlaylist"),
      sidebar: t(isSidebarCollapsed ? "sidebar.expand" : "sidebar.collapse"),
      home: t("sidebar.home"),
      library: t("sidebar.library"),
      search: t("sidebar.miniSearch"),
      back: t("navigation.back"),
      forward: t("appMenu.forward"),
      nowPlaying: t(
        isNowPlayingOpen ? "appMenu.hideNowPlaying" : "appMenu.showNowPlaying",
      ),
      lyrics: t("fullscreen.lyrics"),
      queue: t("fullscreen.queue"),
      playback: t("shortcuts.playback.label"),
      playPause: t(
        isPlaying ? "player.tooltips.pause" : "player.tooltips.play",
      ),
      next: t("player.tooltips.next"),
      previous: t("player.tooltips.previous"),
      seekForward: t("appMenu.seekForward"),
      seekBackward: t("appMenu.seekBackward"),
      increaseVolume: t("appMenu.increaseVolume"),
      decreaseVolume: t("appMenu.decreaseVolume"),
      shuffle: t("shortcuts.playback.shuffle"),
      repeat: t("shortcuts.playback.repeat"),
      repeatModes: [
        t("appMenu.repeatOff"),
        t("appMenu.repeatAll"),
        t("appMenu.repeatOne"),
      ],
      goToCurrentSong: t("appMenu.goToCurrentSong"),
      like: t(isSongStarred ? "options.unlike" : "options.like"),
      sleepTimer: t("appMenu.sleepTimer"),
      sleepTimerPresets: SLEEP_TIMER_PRESETS.map((minutes) => ({
        minutes,
        label: t("appMenu.sleepTimerMinutes", { count: minutes }),
      })),
      sleepTimerEndOfSong: t("appMenu.sleepTimerEndOfSong"),
      sleepTimerCancel: t("appMenu.sleepTimerCancel"),
      syncNow: t("settings.storage.sync.syncNow"),
      cancelSync: t("settings.storage.sync.cancel"),
      debug: t("appMenu.debug"),
      website: t("appMenu.website"),
    },
    isSignedIn,
    hasMedia: isSignedIn && hasMedia,
    isRadio,
    canSeek: isSignedIn && hasMedia && !isRadio && duration > 0,
    canGoBack: isSignedIn && history.canGoBack,
    canGoForward: isSignedIn && history.canGoForward,
    isNowPlayingOpen,
    isLyricsOpen: isDrawerOpen && isLyricsShown,
    isQueueOpen: isDrawerOpen && isQueueShown,
    isShuffleActive,
    repeatMode,
    hasAlbum: isSignedIn && !!currentSong?.albumId && !isRadio,
    canLike: isSignedIn && !!songId && !isPreview && !isRadio,
    sleepTimer,
    isSyncing,
    canSync: isSignedIn && !isSyncing && isOnline,
  };

  const serialized = JSON.stringify(state);
  // biome-ignore lint/correctness/useExhaustiveDependencies: serialized is the state
  useEffect(() => {
    window.api.updateAppMenu(state);
  }, [serialized, i18n.language]);

  // The latest values for the command handler, which is installed once.
  const latest = useRef({ libraryCategories, systemVolume, currentSong });
  latest.current = { libraryCategories, systemVolume, currentSong };

  useEffect(
    () =>
      window.api.appMenuActionListener((payload) =>
        perform(payload, latest.current),
      ),
    [],
  );

  return null;
}

function perform(
  { action, value }: AppMenuActionPayload,
  context: {
    libraryCategories: { route: string }[];
    systemVolume: ReturnType<typeof useSystemVolume>;
    currentSong: { albumId?: string } | undefined;
  },
) {
  const player = usePlayerStore.getState();
  const actions = player.actions;

  switch (action) {
    case "settings":
      useAppStore.getState().settings.setOpenDialog(true);
      break;
    case "newPlaylist":
      usePlaylistsStore.getState().setPlaylistDialogState(true);
      break;
    case "toggleSidebar":
      useUiStore.getState().sidebar.toggleSidebar();
      break;
    case "home":
      actions.closeFullscreenPlayer();
      router.navigate(ROUTES.LIBRARY.HOME);
      break;
    case "library":
      actions.closeFullscreenPlayer();
      router.navigate(
        context.libraryCategories[0]?.route ?? ROUTES.LIBRARY.ALBUMS,
      );
      break;
    case "search":
      actions.closeFullscreenPlayer();
      requestCommandMenuOpen();
      break;
    case "back":
      router.navigate(-1);
      break;
    case "forward":
      router.navigate(1);
      break;
    case "toggleNowPlaying":
      if (player.playerState.fullscreenPlayerOpen) {
        actions.closeFullscreenPlayer();
      } else {
        actions.openFullscreenPlayer();
      }
      break;
    case "toggleLyrics":
      actions.closeFullscreenPlayer();
      actions.toggleLyricsAction();
      break;
    case "toggleQueue":
      actions.closeFullscreenPlayer();
      actions.toggleQueueAction();
      break;
    case "togglePlayPause":
      actions.togglePlayPause();
      break;
    case "next":
      actions.playNextSong();
      break;
    case "previous":
      actions.playPrevSong();
      break;
    case "seekForward":
    case "seekBackward": {
      const step = action === "seekForward" ? SEEK_SECONDS : -SEEK_SECONDS;
      const duration = player.playerState.currentDuration;
      const target = player.playerProgress.progress + step;
      actions.setProgress(Math.min(Math.max(target, 0), duration), true);
      break;
    }
    case "volumeUp":
    case "volumeDown": {
      const isDown = action === "volumeDown";
      if (context.systemVolume.supportsSystemVolumeControl) {
        context.systemVolume.handleVolumeWheel(isDown);
      } else {
        actions.handleVolumeWheel(isDown);
      }
      break;
    }
    case "toggleShuffle":
      actions.toggleShuffle();
      break;
    case "setRepeat": {
      // The player only steps through the modes: off, all, one.
      const target = value ?? 0;
      const steps = (target - player.playerState.loopState + 3) % 3;
      for (let step = 0; step < steps; step++) actions.toggleLoop();
      break;
    }
    case "goToCurrentSong": {
      const albumId = context.currentSong?.albumId;
      if (!albumId) break;
      actions.closeFullscreenPlayer();
      router.navigate(ROUTES.ALBUM.PAGE(albumId));
      break;
    }
    case "toggleLike":
      actions.starCurrentSong();
      break;
    case "sleepTimer":
      if (value) startSleepTimer(value * 60);
      break;
    case "sleepTimerEndOfSong": {
      const timer = useSleepTimerStore.getState();
      if (timer.isActive && timer.mode === "end-of-track") {
        cancelSleepTimer();
      } else {
        startEndOfTrackTimer();
      }
      break;
    }
    case "cancelSleepTimer":
      cancelSleepTimer();
      break;
    case "syncNow":
      syncService.syncIncremental({
        includeCoverArt: useCacheStore.getState().settings.syncCoverArt,
        includeFullSongs: true,
      });
      break;
    case "cancelSync":
      syncService.cancel();
      break;
  }
}
