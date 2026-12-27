import {
  RendererLoopState as LoopState,
  type RendererContextQueue,
  type RendererQueueSource,
} from "@aonsoku/core/queue";
import { LanControlMessageType, RemoteDeviceInfo } from "./lanControl";
import { Radio } from "./responses/radios";
import { ISong } from "./responses/song";

export { RendererLoopState as LoopState } from "@aonsoku/core/queue";
export type QueueSourceId = RendererQueueSource;
export type IContextQueue = RendererContextQueue<ISong>;

export interface IUserQueue {
  songs: ISong[];
}

export interface ISongList {
  sourceQueue: IContextQueue;
  contextQueue: IContextQueue;
  userQueue: IUserQueue;
  originalContextSongs: ISong[];
  originalUserSongs?: ISong[];
  currentSong: ISong | null;
  radioList: Radio[];
  isShuffleActive: boolean;
  isInUserQueue: boolean;
  playedUserQueueHistory: ISong[];
  shuffleHistory: string[];
  shuffleStartHistory: string[];
}

export type FullscreenPlayerTab =
  | "queue"
  | "playing"
  | "lyrics"
  | "customLyrics";
export type DesktopFullscreenPanelView =
  | "queue"
  | "lyrics"
  | "customLyrics"
  | null;
export type QueueTier = "context" | "user";

export interface QueueReplacementOptions {
  bypassQueueConfirmation?: boolean;
}

export interface IPlayerState {
  isPlaying: boolean;
  loopState: LoopState;
  isSongStarred: boolean;
  volume: number;
  currentDuration: number;
  mediaType: "song" | "radio";
  audioPlayerRef: HTMLAudioElement | null;
  radioPlayerRef: HTMLAudioElement | null;
  mainDrawerState: boolean;
  queueState: boolean;
  lyricsState: boolean;
  fullscreenPlayerOpen: boolean;
  fullscreenPlayerTab: FullscreenPlayerTab;
  desktopFullscreenPanelView: DesktopFullscreenPanelView;
  hasPrev: boolean;
  hasNext: boolean;
  isBuffering: boolean;
  areLyricsAligned: boolean;
  seekToStart: boolean;
  isTransitioning: boolean;
  pipWindowOpen: boolean;
}

export interface IPlayerProgress {
  progress: number;
  bufferedProgress: number;
  isScrubbing: boolean;
  scrubbingProgress: number;
  seekCount: number;
}

export interface IVolumeSettings {
  min: number;
  max: number;
  step: number;
  wheelStep: number;
}

export type ReplayGainType = "track" | "album";

export type LyricsSource = "navidrome" | "lrclib" | "custom";

export interface SelectedCustomLyrics {
  key: string;
  id?: string;
  title?: string;
  artist?: string;
  disabled?: boolean;
  /** Manual lyrics timing offset in seconds. Positive delays the lyrics. */
  offset?: number;
}

export interface SelectedCustomLyricsInput extends SelectedCustomLyrics {
  lyrics: string;
  /** Optional romanization track persisted alongside the lyrics body. */
  romaji?: string;
}

export const MAX_SELECTED_CUSTOM_LYRICS = 50;

export const LYRICS_OFFSET_MIN = -2;
export const LYRICS_OFFSET_MAX = 2;
export const LYRICS_OFFSET_STEP = 0.1;

interface IReplayGainData {
  enabled: boolean;
  type: ReplayGainType;
  preAmp: number;
  error: boolean;
  defaultGain: number;
}

interface IReplayGainActions {
  setReplayGainEnabled: (value: boolean) => void;
  setReplayGainType: (value: ReplayGainType) => void;
  setReplayGainPreAmp: (value: number) => void;
  setReplayGainError: (value: boolean) => void;
  setReplayGainDefaultGain: (value: number) => void;
}

interface IReplayGain {
  values: IReplayGainData;
  actions: IReplayGainActions;
}

interface IFullscreen {
  dynamicArtworkEnabled: boolean;
  setDynamicArtworkEnabled: (value: boolean) => void;
  autoFullscreenEnabled: boolean;
  setAutoFullscreenEnabled: (value: boolean) => void;
}

interface ICoverArtSettings {
  useAlbumCoverForSongs: boolean;
  setUseAlbumCoverForSongs: (value: boolean) => void;
}

interface ILyrics {
  preferSyncedLyrics: boolean;
  setPreferSyncedLyrics: (value: boolean) => void;
  showTranslation: boolean;
  setShowTranslation: (value: boolean) => void;
  sourcePriority: LyricsSource[];
  setSourcePriority: (value: LyricsSource[]) => void;
  customServerEnabled: boolean;
  setCustomServerEnabled: (value: boolean) => void;
  customServerUrl: string;
  setCustomServerUrl: (value: string) => void;
  customServerPassword: string;
  setCustomServerPassword: (value: string) => void;
  selectedCustomLyrics?: Record<string, SelectedCustomLyrics>;
  setSelectedCustomLyrics: (
    songKey: string,
    lyrics: SelectedCustomLyricsInput,
  ) => Promise<void>;
  setSongLyricsDisabled: (songKey: string, disabled: boolean) => Promise<void>;
  setSongLyricsOffset: (songKey: string, offset: number) => void;
}

export interface IPrivacySettings {
  lrcLibEnabled: boolean;
  setLrcLibEnabled: (value: boolean) => void;
}

interface IColorsSettings {
  currentSongColor: string | null;
  currentSongColorIntensity: number;
}

interface IHapticSettings {
  hapticFeedbackEnabled: boolean;
  setHapticFeedbackEnabled: (value: boolean) => void;
}

interface IPipSettings {
  acceptBrowserPipRequest: boolean;
  setAcceptBrowserPipRequest: (value: boolean) => void;
}

export interface IShuffleSettings {
  /** Skip marked songs when shuffling playlists too (per device). */
  skipInPlaylists: boolean;
  setSkipInPlaylists: (value: boolean) => void;
}

export interface IPlayerSettings {
  volume: IVolumeSettings;
  fullscreen: IFullscreen;
  coverArt: ICoverArtSettings;
  lyrics: ILyrics;
  replayGain: IReplayGain;
  privacy: IPrivacySettings;
  colors: IColorsSettings;
  hapticFeedback: IHapticSettings;
  pip: IPipSettings;
  shuffle: IShuffleSettings;
}

export interface IRemoteControlState {
  active: boolean;
  device: RemoteDeviceInfo | null;
  sendCommand: ((type: LanControlMessageType, data?: unknown) => void) | null;
}

export interface IPlayerActions {
  playSong: (
    song: ISong,
    sourceName?: string,
    options?: QueueReplacementOptions,
  ) => void;
  setSongList: (
    songlist: ISong[],
    index?: number | null,
    shuffle?: boolean,
    sourceId?: QueueSourceId | { albumId: string } | { playlistId: string },
    sourceName?: string,
    options?: QueueReplacementOptions,
  ) => void;
  playFromQueue: (contextSongs: ISong[], contextIndex: number) => void;
  playFromUserQueue: (userQueueIndex: number) => void;
  setCurrentSong: () => void;
  checkIsSongStarred: () => void;
  starSongInQueue: (id: string) => void;
  starCurrentSong: () => Promise<void>;
  setPlayingState: (status: boolean) => void;
  togglePlayPause: () => void;
  toggleLoop: () => void;
  toggleShuffle: () => void;
  checkActiveSong: (id: string) => boolean;
  /**
   * On Web, goes on with the next queued song kept on this device; with
   * `ifNextUnreachable` only when the plain next one needs the server that
   * cannot be reached. False when there is none.
   */
  skipToReachableSong: (options?: { ifNextUnreachable?: boolean }) => boolean;
  playNextSong: () => void;
  playPrevSong: () => void;
  /**
   * Goes back to the previous song even when the current one has played for
   * more than three seconds, as the player bar's track swipe does.
   */
  playPrevSongNow: () => void;
  hasNextSong: () => boolean;
  hasPrevSong: () => boolean;
  isPlayingOneSong: () => boolean;
  clearPlayerState: () => void;
  clearUserQueue: () => void;
  resetProgress: () => void;
  setProgress: (progress: number, isSeek?: boolean) => void;
  setIsScrubbing: (value: boolean) => void;
  setScrubbingProgress: (value: number) => void;
  setVolume: (volume: number) => void;
  handleVolumeWheel: (isScrollingDown: boolean) => void;
  setCurrentDuration: (duration: number) => void;
  setIsBuffering: (value: boolean) => void;
  setBufferedProgress: (value: number) => void;
  setPlayRadio: (list: Radio[], index: number) => void;
  setAudioPlayerRef: (ref: HTMLAudioElement | null) => void;
  setRadioPlayerRef: (ref: HTMLAudioElement | null) => void;
  setNextOnQueue: (
    songlist: ISong[],
    sourceId?: QueueSourceId | { albumId: string } | { playlistId: string },
    sourceName?: string,
  ) => void;
  setLastOnQueue: (
    songlist: ISong[],
    sourceId?: QueueSourceId | { albumId: string } | { playlistId: string },
    sourceName?: string,
  ) => void;
  /**
   * Adds songs to the end of the playing list, keeping the current song:
   * a Companion station refilling itself. Ignored while controlling another
   * device.
   */
  appendToContextQueue: (songs: ISong[]) => void;
  removeSongFromQueue: (
    id: string,
    tier?: QueueTier,
    queueIndex?: number,
  ) => void;
  reorderQueue: (fromIndex: number, toIndex: number) => void;
  setMainDrawerState: (state: boolean) => void;
  setQueueState: (state: boolean) => void;
  toggleQueueAction: () => void;
  setLyricsState: (state: boolean) => void;
  toggleLyricsAction: () => void;
  toggleQueueAndLyrics: () => void;
  closeDrawer: () => void;
  openFullscreenPlayer: (tab?: FullscreenPlayerTab) => void;
  closeFullscreenPlayer: () => void;
  setFullscreenPlayerTab: (tab: FullscreenPlayerTab) => void;
  setDesktopFullscreenPanelView: (view: DesktopFullscreenPanelView) => void;
  handleSongEnded: () => void;
  getCurrentProgress: () => number;
  resetConfig: () => void;
  updateQueueChecks: () => void;
  setAreLyricsAligned: (aligned: boolean) => void;
  setIsTransitioning: (value: boolean) => void;
  setCurrentSongColor: (value: string | null) => void;
  setCurrentSongIntensity: (value: number) => void;
  openPipWindow: () => void;
  closePipWindow: () => void;
}

export interface IPlayerContext {
  songlist: ISongList;
  playerState: IPlayerState;
  playerProgress: IPlayerProgress;
  settings: IPlayerSettings;
  remoteControl: IRemoteControlState;
  actions: IPlayerActions;
}
