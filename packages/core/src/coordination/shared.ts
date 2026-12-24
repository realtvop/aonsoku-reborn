import { isCompanionPreviewId } from "../companion/preview-song.ts";
import { sanitizePlaybackSeconds } from "../playback/timing.ts";
import type { QueueSourceId } from "../queue/models.ts";
import { normalizeServerUrl } from "../subsonic/shared.ts";

export const COORDINATION_PROTOCOL_VERSION = 1;

// Capability flags (design §9.1).
export const CoordinationCapability = {
  NONE: 0,
  /** An earlier history protocol that nothing used. */
  HISTORY: 1 << 0,
  OBSERVE: 1 << 1,
  CONTROL: 1 << 2,
  HANDOFF: 1 << 3,
  /** Account preferences sync (`/v1/preferences`, see preferences.ts). */
  PREFERENCES: 1 << 4,
  /** Play history sync (`/v1/history`, see history.ts). */
  HISTORY_SYNC: 1 << 5,
} as const;

export * from "./history.ts";
export * from "./preferences.ts";

export const COORDINATION_REPEAT_MODES = ["off", "one", "all"] as const;
type RepeatMode = (typeof COORDINATION_REPEAT_MODES)[number];

export function isCoordinationRepeatMode(mode: string): mode is RepeatMode {
  return COORDINATION_REPEAT_MODES.some((value) => mode === value);
}

export function normalizeCoordinationUrl(value: string): string | null {
  return /[?#]/.test(value) ? null : normalizeServerUrl(value);
}

export function coordinationWebSocketUrl(serverUrl: string): string {
  return `${serverUrl.replace(/^http/, "ws")}/v1/realtime`;
}

export function coordinationTicketUrl(url: string, ticket: string): string {
  const separator = url.includes("?") ? "&" : "?";
  return `${url}${separator}ticket=${encodeURIComponent(ticket)}`;
}

type SnapshotSource = { type: QueueSourceId["_tag"]; id: string };

export function encodeSnapshotSource(
  source: SnapshotSource | null,
): string | null {
  return source ? `${source.type}:${source.id}` : null;
}

export function decodeSnapshotSource(
  raw: string | null | undefined,
): SnapshotSource | null {
  const separator = raw?.indexOf(":") ?? -1;
  if (!raw || separator < 1) return null;
  const type = raw.slice(0, separator);
  const id = raw.slice(separator + 1);
  switch (type) {
    case "album":
    case "playlist":
    case "artist":
    case "genre":
    case "radio":
      return id ? { type, id } : null;
    default:
      return null;
  }
}

export function repeatModeToLoopState(mode: string | undefined): number {
  switch (mode) {
    case "all":
      return 1;
    case "one":
      return 2;
    default:
      return 0;
  }
}

export function wireCommandName(value: string): string {
  return value.replace(/[A-Z]/g, (letter) => `_${letter.toLowerCase()}`);
}

export function commandFieldName(value: string): string {
  return value.replace(/_([a-z])/g, (_, letter: string) =>
    letter.toUpperCase(),
  );
}

export type WireRemoteCommand =
  | { type: "play" }
  | { type: "pause" }
  | { type: "toggle_play_pause" }
  | { type: "previous" }
  | { type: "next" }
  | { type: "seek"; seconds: number }
  | { type: "set_volume"; volume: number }
  | { type: "set_shuffle"; enabled: boolean }
  | { type: "set_repeat"; mode: string }
  | { type: "toggle_like" }
  | { type: "play_song"; song_id: string }
  | { type: "play_album"; album_id: string; index?: number; shuffle?: boolean }
  | {
      type: "play_playlist";
      playlist_id: string;
      index?: number;
      shuffle?: boolean;
    }
  | { type: "add_to_queue_next"; song_ids: string[] }
  | { type: "add_to_queue_last"; song_ids: string[] }
  | { type: "remove_from_queue"; song_ids: string[] }
  | { type: "reorder_queue"; from: number; to: number }
  | { type: "clear_queue" }
  | { type: "play_at_index"; song_ids: string[]; index: number };

export function normalizeNativeRemoteCommand(
  command: Record<string, unknown>,
): WireRemoteCommand | null {
  switch (command.type) {
    case "play":
      return { type: "play" };
    case "pause":
      return { type: "pause" };
    case "toggle":
    case "toggle_play_pause":
      return { type: "toggle_play_pause" };
    case "previous":
      return { type: "previous" };
    case "next":
      return { type: "next" };
    case "seek":
      return numberCommand(command.seconds, (seconds) => ({
        type: "seek",
        seconds: Math.max(0, seconds),
      }));
    case "set_volume":
      return numberCommand(command.volume, (volume) => ({
        type: "set_volume",
        volume: Math.max(0, Math.min(1, volume)),
      }));
    case "set_shuffle":
      return typeof command.enabled === "boolean"
        ? { type: "set_shuffle", enabled: command.enabled }
        : null;
    case "set_repeat":
      return typeof command.mode === "string"
        ? { type: "set_repeat", mode: command.mode }
        : null;
    case "toggle_like":
      return { type: "toggle_like" };
    case "play_song":
      return typeof command.song_id === "string"
        ? { type: "play_song", song_id: command.song_id }
        : null;
    case "play_album":
      return typeof command.album_id === "string"
        ? {
            type: "play_album",
            album_id: command.album_id,
            index: optionalNumber(command.index),
            shuffle: optionalBoolean(command.shuffle),
          }
        : null;
    case "play_playlist":
      return typeof command.playlist_id === "string"
        ? {
            type: "play_playlist",
            playlist_id: command.playlist_id,
            index: optionalNumber(command.index),
            shuffle: optionalBoolean(command.shuffle),
          }
        : null;
    case "add_to_queue_next":
    case "add_to_queue_last":
    case "remove_from_queue":
      return stringArrayCommand(command.type, command.song_ids);
    case "reorder_queue":
      return typeof command.from === "number" && typeof command.to === "number"
        ? { type: "reorder_queue", from: command.from, to: command.to }
        : null;
    case "clear_queue":
      return { type: "clear_queue" };
    case "play_at_index":
      return Array.isArray(command.song_ids) &&
        command.song_ids.every((id) => typeof id === "string") &&
        typeof command.index === "number"
        ? {
            type: "play_at_index",
            song_ids: command.song_ids,
            index: command.index,
          }
        : null;
    default:
      return null;
  }
}

function numberCommand<T>(
  value: unknown,
  build: (value: number) => T,
): T | null {
  return typeof value === "number" && Number.isFinite(value)
    ? build(value)
    : null;
}

function optionalNumber(value: unknown): number | undefined {
  return typeof value === "number" && Number.isFinite(value)
    ? value
    : undefined;
}

function optionalBoolean(value: unknown): boolean | undefined {
  return typeof value === "boolean" ? value : undefined;
}

function stringArrayCommand(
  type: "add_to_queue_next" | "add_to_queue_last" | "remove_from_queue",
  value: unknown,
): WireRemoteCommand | null {
  if (!Array.isArray(value) || !value.every((id) => typeof id === "string")) {
    return null;
  }

  return {
    type,
    song_ids: value,
  };
}

export interface PlaybackProgressAnchor {
  snapshot: {
    progressSeconds: number;
    durationSeconds: number;
    isPlaying: boolean;
    isWaiting?: boolean;
  };
  serverTime: number;
  lastConfirmedAt: number;
  receivedAtPerformance: number;
}

export function projectPlaybackProgress(
  anchor: PlaybackProgressAnchor,
  nowPerformance = performance.now(),
): number {
  const duration = sanitizePlaybackSeconds(anchor.snapshot.durationSeconds);
  const progress = sanitizePlaybackSeconds(anchor.snapshot.progressSeconds);
  // A device waiting for audio stands still until its next snapshot.
  if (!anchor.snapshot.isPlaying || anchor.snapshot.isWaiting) {
    return Math.min(progress, duration);
  }

  const snapshotAge = Math.max(
    0,
    sanitizePlaybackSeconds(anchor.serverTime) -
      sanitizePlaybackSeconds(anchor.lastConfirmedAt),
  );
  const localElapsed =
    Math.max(
      0,
      sanitizePlaybackSeconds(nowPerformance) -
        sanitizePlaybackSeconds(anchor.receivedAtPerformance),
    ) / 1000;
  return Math.min(progress + snapshotAge + localElapsed, duration);
}

interface SnapshotQueueSong {
  id: string;
  duration?: number | null;
}

interface NativeSnapshotState {
  contextQueue: {
    songs: readonly SnapshotQueueSong[];
    currentIndex: number;
    sourceId: SnapshotSource | null;
    sourceName: string | null;
  };
  userQueue: readonly SnapshotQueueSong[];
  playedUserQueueHistory: readonly SnapshotQueueSong[];
  currentSongId: string | null;
  duration: number;
  currentTime: number;
  isPlaying: boolean;
  isWaiting?: boolean;
  isInUserQueue: boolean;
  isShuffleActive: boolean;
  loopState: RepeatMode;
}

/** Whether the current song or any queued song is a Companion preview. */
export function hasCompanionPreview(
  state: Pick<
    NativeSnapshotState,
    "contextQueue" | "userQueue" | "playedUserQueueHistory"
  >,
  currentSongId: string | null = null,
): boolean {
  return (
    isCompanionPreviewId(currentSongId) ||
    [
      state.contextQueue.songs,
      state.userQueue,
      state.playedUserQueueHistory,
    ].some((songs) => songs.some((song) => isCompanionPreviewId(song.id)))
  );
}

export interface NativeFullStateSnapshotOptions {
  volume: number | null;
  sampledAt?: number;
}

/**
 * The snapshot this device publishes, or null when it has nothing to share
 * (the caller withdraws its snapshot then): no current song, or a queue that
 * holds a Companion preview. Previews stay on this device, and a controller's
 * index-based commands must never meet a queue it was shown only in part.
 */
export function buildPlaybackSnapshotFromNativeFullState(
  sessionId: string,
  state: NativeSnapshotState,
  options: NativeFullStateSnapshotOptions,
) {
  const currentSongId =
    state.currentSongId ??
    state.contextQueue.songs[state.contextQueue.currentIndex]?.id ??
    null;

  if (!currentSongId || hasCompanionPreview(state, currentSongId)) return null;

  const currentSong =
    state.contextQueue.songs.find((song) => song.id === currentSongId) ??
    state.userQueue.find((song) => song.id === currentSongId) ??
    state.playedUserQueueHistory.find((song) => song.id === currentSongId) ??
    null;
  const duration =
    state.duration > 0 ? state.duration : (currentSong?.duration ?? 0);

  return {
    sessionId,
    logicalPlaybackSessionId: sessionId,
    mediaKind: "song" as const,
    songId: currentSongId,
    progressSeconds: Math.max(0, state.currentTime),
    durationSeconds: Math.max(0, duration),
    isPlaying: state.isPlaying,
    isWaiting: state.isPlaying && state.isWaiting === true,
    sampledAt: options.sampledAt ?? Date.now() / 1000,
    contextQueue: state.contextQueue.songs.map((song) => song.id),
    contextIndex:
      state.contextQueue.songs.length > 0
        ? state.contextQueue.currentIndex
        : null,
    sourceId: encodeSnapshotSource(state.contextQueue.sourceId),
    sourceName: state.contextQueue.sourceName,
    userQueue: state.userQueue.map((song) => song.id),
    inUserQueue: state.isInUserQueue,
    restorePrevious: state.playedUserQueueHistory.map((song) => song.id),
    shuffle: state.isShuffleActive,
    repeat: state.loopState,
    volume:
      typeof options.volume === "number"
        ? Math.max(0, Math.min(1, options.volume / 100))
        : null,
    accumulatedPlaySeconds: 0,
    historyWritten: false,
    nowPlayingSent: false,
    scrobbleSent: false,
  };
}
