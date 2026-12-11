import { RpcPayload } from "../main/core/discordRpc";
import { ISettingPayload } from "../main/core/settings";

export enum IpcChannels {
  FullscreenStatus = "fullscreen-status",
  ToggleFullscreen = "toggle-fullscreen",
  IsFullScreen = "is-fullscreen",
  IsMaximized = "is-maximized",
  MaximizedStatus = "maximized-status",
  ToggleMaximize = "toggle-maximize",
  ToggleMinimize = "toggle-minimize",
  CloseWindow = "close-window",
  ThemeChanged = "theme-changed",
  UpdateNativeTheme = "update-native-theme",
  UpdatePlayerState = "update-player-state",
  PlayerStateListener = "player-state-listener",
  SetDiscordRpcActivity = "set-discord-rpc-activity",
  ClearDiscordRpcActivity = "clear-discord-rpc-activity",
  SaveAppSettings = "save-app-settings",
  // Mini Player
  OpenMiniPlayer = "open-mini-player",
  CloseMiniPlayer = "close-mini-player",
  IsMiniPlayerOpen = "is-mini-player-open",
  MiniPlayerStatus = "mini-player-status",
  SetAlwaysOnTop = "set-always-on-top",
  IsAlwaysOnTop = "is-always-on-top",
  FocusMainWindow = "focus-main-window",
  // Native Player Debug (desktop only)
  OpenNativeDebug = "open-native-debug",
  // macOS menu bar
  UpdateAppMenu = "update-app-menu",
  AppMenuAction = "app-menu-action",
}

export type OverlayColors = {
  color: string;
  symbol: string;
  bgColor: string;
};

export type PlayerStatePayload = {
  isPlaying: boolean;
  hasPrevious: boolean;
  hasNext: boolean;
  hasSonglist: boolean;
};

export type PlayerStateListenerActions =
  | "togglePlayPause"
  | "skipBackwards"
  | "skipForward"
  | "toggleShuffle"
  | "toggleRepeat";

/**
 * A menu bar command the renderer carries out. The menu bar has the layout
 * of the native Mac and iPad apps' (`MacMainMenu`, `AppCommandsState`).
 */
export type AppMenuAction =
  | "settings"
  | "newPlaylist"
  | "toggleSidebar"
  | "home"
  | "library"
  | "search"
  | "back"
  | "forward"
  | "toggleNowPlaying"
  | "toggleLyrics"
  | "toggleQueue"
  | "togglePlayPause"
  | "next"
  | "previous"
  | "seekForward"
  | "seekBackward"
  | "volumeUp"
  | "volumeDown"
  | "toggleShuffle"
  | "setRepeat"
  | "goToCurrentSong"
  | "toggleLike"
  | "sleepTimer"
  | "sleepTimerEndOfSong"
  | "cancelSleepTimer"
  | "syncNow"
  | "cancelSync";

/** `value`: the repeat mode for setRepeat, the minutes for sleepTimer. */
export type AppMenuActionPayload = { action: AppMenuAction; value?: number };

/** The menu bar's titles, in the renderer's language. */
export type AppMenuLabels = {
  file: string;
  edit: string;
  view: string;
  window: string;
  help: string;
  about: string;
  settings: string;
  newPlaylist: string;
  sidebar: string;
  home: string;
  library: string;
  search: string;
  back: string;
  forward: string;
  nowPlaying: string;
  lyrics: string;
  queue: string;
  playback: string;
  playPause: string;
  next: string;
  previous: string;
  seekForward: string;
  seekBackward: string;
  increaseVolume: string;
  decreaseVolume: string;
  shuffle: string;
  repeat: string;
  repeatModes: [string, string, string];
  goToCurrentSong: string;
  like: string;
  sleepTimer: string;
  sleepTimerPresets: { minutes: number; label: string }[];
  sleepTimerEndOfSong: string;
  sleepTimerCancel: string;
  syncNow: string;
  cancelSync: string;
  debug: string;
  website: string;
};

/** What the menu bar shows: its titles, enablement and check marks. */
export type AppMenuState = {
  labels: AppMenuLabels;
  isSignedIn: boolean;
  hasMedia: boolean;
  isRadio: boolean;
  canSeek: boolean;
  canGoBack: boolean;
  canGoForward: boolean;
  isNowPlayingOpen: boolean;
  isLyricsOpen: boolean;
  isQueueOpen: boolean;
  isShuffleActive: boolean;
  /** 0 off, 1 all, 2 one. */
  repeatMode: number;
  hasAlbum: boolean;
  canLike: boolean;
  sleepTimer: "off" | "duration" | "endOfTrack";
  isSyncing: boolean;
  canSync: boolean;
};

export interface IAonsokuAPI {
  enterFullScreen: () => void;
  exitFullScreen: () => void;
  isFullScreen: () => Promise<boolean>;
  fullscreenStatusListener: (func: (status: boolean) => void) => void;
  removeFullscreenStatusListener: () => void;
  isMaximized: () => Promise<boolean>;
  maximizedStatusListener: (func: (status: boolean) => void) => void;
  removeMaximizedStatusListener: () => void;
  toggleMaximize: (isMaximized: boolean) => void;
  toggleMinimize: () => void;
  closeWindow: () => void;
  setTitleBarOverlayColors: (colors: OverlayColors) => void;
  setNativeTheme: (isDark: boolean) => void;
  updatePlayerState: (payload: PlayerStatePayload) => void;
  playerStateListener: (
    func: (action: PlayerStateListenerActions) => void,
  ) => void;
  setDiscordRpcActivity: (payload: RpcPayload) => void;
  clearDiscordRpcActivity: () => void;
  saveAppSettings: (payload: ISettingPayload) => void;
  focusMainWindow: () => void;
  // Mini Player
  openMiniPlayer: () => void;
  closeMiniPlayer: () => void;
  isMiniPlayerOpen: () => Promise<boolean>;
  miniPlayerStatusListener: (func: (isOpen: boolean) => void) => void;
  removeMiniPlayerStatusListener: () => void;
  setAlwaysOnTop: (isAlwaysOnTop: boolean) => void;
  isAlwaysOnTop: () => Promise<boolean>;
  // Native Player Debug (desktop only)
  openNativeDebug: () => void;
  // macOS menu bar
  updateAppMenu: (state: AppMenuState) => void;
  appMenuActionListener: (
    func: (payload: AppMenuActionPayload) => void,
  ) => () => void;
  // App Update
  update: {
    checkForUpdates: () => Promise<void>;
    getVersion: () => Promise<string>;
  };
}
