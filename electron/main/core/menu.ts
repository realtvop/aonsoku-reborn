import { platform } from "@electron-toolkit/utils";
import {
  app,
  ipcMain,
  KeyboardEvent,
  Menu,
  MenuItemConstructorOptions,
  shell,
} from "electron";
import { repository } from "../../../package.json";
import {
  AppMenuAction,
  AppMenuLabels,
  AppMenuState,
  IpcChannels,
} from "../../preload/types";
import { openNativeDebugWindow } from "../native/debug/native-debug-window";
import { mainWindow } from "../window";
import { aboutDialog } from "./about";

/**
 * The macOS menu bar. It has the layout of the native Mac app's
 * (`ios/Aonsoku/Mac/App/MacMainMenu.swift`) and the iPad's
 * (`ios/Aonsoku/iOS/App/AppCommands.swift`): the app, File, Edit, View,
 * Playback, Library, Window and Help menus, with the same shortcuts. The
 * renderer sends the titles in its language and the state the items follow
 * (`src/app/observers/app-menu-observer.tsx`), and carries out the commands.
 */

const SLEEP_TIMER_PRESETS = [5, 10, 15, 30, 45, 60];

/** The titles until the renderer sends its own. */
const DEFAULT_LABELS: AppMenuLabels = {
  file: "File",
  edit: "Edit",
  view: "View",
  window: "Window",
  help: "Help",
  about: `About ${app.name}`,
  settings: "Settings…",
  newPlaylist: "New Playlist",
  sidebar: "Collapse sidebar",
  home: "Home",
  library: "Library",
  search: "Search",
  back: "Back",
  forward: "Forward",
  nowPlaying: "Show Now Playing",
  lyrics: "Lyrics",
  queue: "Queue",
  playback: "Playback",
  playPause: "Play",
  next: "Next",
  previous: "Previous",
  seekForward: "Forward 10 Seconds",
  seekBackward: "Back 10 Seconds",
  increaseVolume: "Increase Volume",
  decreaseVolume: "Decrease Volume",
  shuffle: "Shuffle",
  repeat: "Repeat",
  repeatModes: ["Off", "All", "One"],
  goToCurrentSong: "Go to Current Song",
  like: "Like",
  sleepTimer: "Sleep Timer",
  sleepTimerPresets: SLEEP_TIMER_PRESETS.map((minutes) => ({
    minutes,
    label: `${minutes} Minutes`,
  })),
  sleepTimerEndOfSong: "End of Current Song",
  sleepTimerCancel: "Cancel Timer",
  syncNow: "Sync Now",
  cancelSync: "Cancel",
  debug: "Native Player Debug…",
  website: `${app.name} on GitHub`,
};

const DEFAULT_STATE: AppMenuState = {
  labels: DEFAULT_LABELS,
  isSignedIn: false,
  hasMedia: false,
  isRadio: false,
  canSeek: false,
  canGoBack: false,
  canGoForward: false,
  isNowPlayingOpen: false,
  isLyricsOpen: false,
  isQueueOpen: false,
  isShuffleActive: false,
  repeatMode: 0,
  hasAlbum: false,
  canLike: false,
  sleepTimer: "off",
  isSyncing: false,
  canSync: false,
};

let menuState = DEFAULT_STATE;

export function createAppMenu() {
  if (!platform.isMacOS) return;

  ipcMain.removeAllListeners(IpcChannels.UpdateAppMenu);
  ipcMain.on(IpcChannels.UpdateAppMenu, (_, state: AppMenuState) => {
    menuState = state;
    Menu.setApplicationMenu(buildMenu(menuState));
  });

  Menu.setApplicationMenu(buildMenu(menuState));
}

function send(action: AppMenuAction, value?: number) {
  if (!mainWindow || mainWindow.isDestroyed()) return;
  if (!mainWindow.isVisible()) mainWindow.show();
  mainWindow.webContents.send(IpcChannels.AppMenuAction, { action, value });
}

type CommandOptions = {
  accelerator?: string;
  enabled?: boolean;
  checked?: boolean;
  value?: number;
  /**
   * The renderer binds the shortcut itself (`useAudioHotkeys`, the command
   * menu, the settings hotkey): the page gets the key first, so the menu
   * only shows it and acts on clicks.
   */
  rendererKey?: boolean;
};

function command(
  label: string,
  action: AppMenuAction,
  options: CommandOptions = {},
): MenuItemConstructorOptions {
  const { accelerator, enabled = true, checked, value, rendererKey } = options;
  return {
    label,
    accelerator,
    enabled,
    ...(checked === undefined ? {} : { type: "checkbox", checked }),
    click: (_item, _window, event: KeyboardEvent) => {
      if (rendererKey && event.triggeredByAccelerator) return;
      send(action, value);
    },
  };
}

function buildMenu(state: AppMenuState) {
  const { labels: l, isSignedIn, hasMedia, isRadio } = state;
  const canQueue = hasMedia && !isRadio;

  const template: MenuItemConstructorOptions[] = [
    {
      label: app.name,
      submenu: [
        { label: l.about, click: () => aboutDialog() },
        { type: "separator" },
        command(l.settings, "settings", {
          accelerator: "Cmd+,",
          rendererKey: true,
        }),
        { type: "separator" },
        { role: "services" },
        { type: "separator" },
        { role: "hide" },
        { role: "hideOthers" },
        { role: "unhide" },
        { type: "separator" },
        { role: "quit" },
      ],
    },
    {
      label: l.file,
      submenu: [
        command(l.newPlaylist, "newPlaylist", {
          accelerator: "Cmd+N",
          enabled: isSignedIn,
        }),
        { type: "separator" },
        { role: "close" },
      ],
    },
    {
      label: l.edit,
      submenu: [
        { role: "undo" },
        { role: "redo" },
        { type: "separator" },
        { role: "cut" },
        { role: "copy" },
        { role: "paste" },
        { role: "pasteAndMatchStyle" },
        { role: "delete" },
        { role: "selectAll" },
      ],
    },
    {
      label: l.view,
      submenu: [
        command(l.sidebar, "toggleSidebar", { accelerator: "Ctrl+Cmd+S" }),
        { type: "separator" },
        command(l.home, "home", { accelerator: "Cmd+1", enabled: isSignedIn }),
        command(l.library, "library", {
          accelerator: "Cmd+2",
          enabled: isSignedIn,
        }),
        command(l.search, "search", {
          accelerator: "Cmd+F",
          enabled: isSignedIn,
          rendererKey: true,
        }),
        { type: "separator" },
        command(l.back, "back", {
          accelerator: "Cmd+[",
          enabled: state.canGoBack && !state.isNowPlayingOpen,
        }),
        command(l.forward, "forward", {
          accelerator: "Cmd+]",
          enabled: state.canGoForward && !state.isNowPlayingOpen,
        }),
        { type: "separator" },
        command(l.nowPlaying, "toggleNowPlaying", {
          accelerator: "Ctrl+Cmd+I",
          enabled: hasMedia || state.isNowPlayingOpen,
        }),
        command(l.lyrics, "toggleLyrics", {
          accelerator: "Alt+Cmd+L",
          enabled: canQueue,
          checked: state.isLyricsOpen,
        }),
        command(l.queue, "toggleQueue", {
          accelerator: "Alt+Cmd+U",
          enabled: canQueue,
          checked: state.isQueueOpen,
        }),
        { type: "separator" },
        { role: "togglefullscreen" },
      ],
    },
    {
      label: l.playback,
      submenu: [
        command(l.playPause, "togglePlayPause", {
          accelerator: "Space",
          enabled: hasMedia,
          rendererKey: true,
        }),
        command(l.next, "next", {
          accelerator: "Cmd+Right",
          enabled: hasMedia,
          rendererKey: true,
        }),
        command(l.previous, "previous", {
          accelerator: "Cmd+Left",
          enabled: hasMedia,
          rendererKey: true,
        }),
        { type: "separator" },
        command(l.seekForward, "seekForward", {
          accelerator: "Alt+Cmd+Right",
          enabled: state.canSeek,
        }),
        command(l.seekBackward, "seekBackward", {
          accelerator: "Alt+Cmd+Left",
          enabled: state.canSeek,
        }),
        { type: "separator" },
        command(l.increaseVolume, "volumeUp", {
          accelerator: "Cmd+Up",
          enabled: isSignedIn,
          rendererKey: true,
        }),
        command(l.decreaseVolume, "volumeDown", {
          accelerator: "Cmd+Down",
          enabled: isSignedIn,
          rendererKey: true,
        }),
        { type: "separator" },
        command(l.shuffle, "toggleShuffle", {
          accelerator: "Cmd+S",
          enabled: canQueue,
          checked: state.isShuffleActive,
          rendererKey: true,
        }),
        {
          label: l.repeat,
          enabled: canQueue,
          submenu: l.repeatModes.map((label, mode) =>
            command(label, "setRepeat", {
              enabled: canQueue,
              checked: state.repeatMode === mode,
              value: mode,
            }),
          ),
        },
        { type: "separator" },
        command(l.goToCurrentSong, "goToCurrentSong", {
          accelerator: "Cmd+L",
          enabled: state.hasAlbum,
        }),
        command(l.like, "toggleLike", { enabled: state.canLike }),
        {
          label: l.sleepTimer,
          enabled: hasMedia,
          submenu: [
            ...l.sleepTimerPresets.map(({ minutes, label }) =>
              command(label, "sleepTimer", {
                enabled: hasMedia,
                value: minutes,
              }),
            ),
            command(l.sleepTimerEndOfSong, "sleepTimerEndOfSong", {
              enabled: hasMedia,
              checked: state.sleepTimer === "endOfTrack",
            }),
            ...(state.sleepTimer === "off"
              ? []
              : [
                  { type: "separator" } as const,
                  command(l.sleepTimerCancel, "cancelSleepTimer"),
                ]),
          ],
        },
      ],
    },
    {
      label: l.library,
      submenu: [
        command(l.syncNow, "syncNow", { enabled: state.canSync }),
        ...(state.isSyncing ? [command(l.cancelSync, "cancelSync")] : []),
      ],
    },
    {
      label: l.window,
      role: "window",
      submenu: [
        { role: "minimize" },
        { role: "zoom" },
        { type: "separator" },
        { label: l.debug, click: () => openNativeDebugWindow() },
        { role: "toggleDevTools" },
        { type: "separator" },
        { role: "front" },
      ],
    },
    {
      label: l.help,
      role: "help",
      submenu: [
        {
          label: l.website,
          click: async () => {
            await shell.openExternal(repository.url);
          },
        },
      ],
    },
  ];

  return Menu.buildFromTemplate(template);
}
