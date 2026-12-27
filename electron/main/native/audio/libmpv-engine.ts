import { EventEmitter } from "node:events";
import type {
  NativeAudioMetadata,
  NativeAudioRemoteCommand,
} from "@aonsoku/audio-contract";
import { endedEarly } from "@aonsoku/core/playback-shared";
import { nativeLogger, redactMediaSecrets } from "../debug/native-logger";
import type {
  MpvPlayer,
  MpvPlayerEvent,
  MpvPlayerFactory,
  MpvPropertyFormat,
} from "./mpv-player";
import type {
  DesktopAudioEngine,
  DesktopAudioEngineDiagnostics,
  DesktopAudioEngineEvent,
  DesktopAudioEngineEventListener,
  DesktopAudioEngineLoadOptions,
} from "./types";

interface ObservedMpvProperty {
  name: string;
  format: MpvPropertyFormat;
}

export interface LibMpvAudioEngineOptions {
  playerFactory: MpvPlayerFactory;
  diagnostics?: DesktopAudioEngineDiagnostics;
}

export class LibMpvAudioEngineError extends Error {
  readonly code: string;

  constructor(code: string, message: string) {
    super(message);
    this.name = "LibMpvAudioEngineError";
    this.code = code;
  }
}

export const LIBMPV_ENGINE_OPTIONS: Record<string, string> = {
  "audio-display": "no",
  "force-window": "no",
  idle: "yes",
  terminal: "no",
  vid: "no",
};

export const LIBMPV_OBSERVED_PROPERTIES: ObservedMpvProperty[] = [
  { name: "time-pos", format: "number" },
  { name: "duration", format: "number" },
  { name: "pause", format: "boolean" },
  { name: "paused-for-cache", format: "boolean" },
  { name: "cache-buffering-state", format: "number" },
];

export class LibMpvAudioEngine implements DesktopAudioEngine {
  readonly #events = new EventEmitter();
  readonly #playerFactory: MpvPlayerFactory;
  readonly #diagnostics: DesktopAudioEngineDiagnostics | undefined;
  #player: MpvPlayer | null = null;
  #unsubscribeFromPlayer: (() => void) | null = null;
  #currentTime = 0;
  #duration = 0;
  #metadata: NativeAudioMetadata = {};
  #isPaused = true;
  /**
   * The system's media session shows this engine's source: from the moment
   * a load hands it to libmpv, as on iOS, until it ends, stops or fails.
   */
  #hasSource = false;
  #hasLoadedSource = false;
  /** The source is a song from the server, perhaps transcoded as it plays. */
  #isSongStream = false;
  /** libmpv is on its way to a position other than where it plays. */
  #isSeeking = false;
  /** The last `bufferingChanged` this engine reported. */
  #isBuffering = false;
  #destroyed = false;
  #remoteProjectionActive = false;

  constructor(options: LibMpvAudioEngineOptions) {
    this.#playerFactory = options.playerFactory;
    this.#diagnostics = options.diagnostics;
  }

  async load(options: DesktopAudioEngineLoadOptions): Promise<void> {
    nativeLogger.debug(
      `loadfile target=${redactMediaSecrets(options.source.target).slice(0, 80)}`,
      "libmpv-engine",
    );
    const player = await this.#ensureStarted();
    this.#hasSource = false;
    this.#hasLoadedSource = false;
    this.#isSongStream = options.source.kind === "stream";
    this.#currentTime = Math.max(0, options.startTime ?? 0);
    this.#isSeeking = this.#currentTime > 0;
    this.#duration = normalizeSeconds(options.metadata?.duration);
    this.#metadata = options.metadata ?? {};
    this.#isPaused = options.autoplay !== true;
    this.#emit({ type: "playbackStateChanged", state: "loading" });
    this.#setBuffering(true);

    await this.#setProperty(player, "pause", this.#isPaused);
    await this.updateMetadata(options.metadata ?? {});
    // The system's media controls show the new song at once, rather than
    // the last one, its clock still running, until libmpv opens this one.
    // Not awaited: an unavailable media session must not fail the load.
    this.#hasSource = true;
    this.#syncSystemMediaSession(this.#isPaused ? "paused" : "playing");
    // loadfile returns before the new file opens. An immediate seek can fail
    // with no loaded file or seek the old source during replacement.
    const loadCommand = ["loadfile", options.source.target, "replace"];
    const fileOptions: string[] = [];
    if (this.#currentTime > 0) fileOptions.push(`start=${this.#currentTime}`);
    // A server cannot serve ranges of a song it is still transcoding, and
    // libmpv would refuse to seek in it: `start` would play from 0. Forced,
    // it reads on to the position, and goes back inside its cache.
    if (this.#isSongStream) fileOptions.push("force-seekable=yes");
    if (fileOptions.length > 0) loadCommand.push("-1", fileOptions.join(","));
    await this.#command(player, loadCommand);
    if (this.#currentTime > 0) this.#emitProgress();
  }

  async play(): Promise<void> {
    const player = await this.#ensureStarted();
    this.#isPaused = false;
    await this.#setProperty(player, "pause", false);
    await this.#updateSystemMediaSession("playing");
    this.#emit({ type: "playbackStateChanged", state: "playing" });
  }

  async pause(): Promise<void> {
    const player = await this.#ensureStarted();
    this.#isPaused = true;
    await this.#setProperty(player, "pause", true);
    await this.#updateSystemMediaSession("paused");
    this.#emit({ type: "playbackStateChanged", state: "paused" });
  }

  async stop(): Promise<void> {
    if (!this.#player) return;

    await this.#command(this.#player, ["stop"]);
    await this.#player.clearSystemMediaSession();
    this.#hasSource = false;
    this.#hasLoadedSource = false;
    this.#currentTime = 0;
    this.#emit({ type: "playbackStateChanged", state: "stopped" });
    this.#emit({ type: "ended", reason: "stopped" });
  }

  async seek(position: number): Promise<void> {
    const player = await this.#ensureStarted();
    this.#currentTime = Math.max(0, position);
    if (this.#isSongStream && this.#hasLoadedSource) {
      // The audio there may have yet to arrive.
      this.#isSeeking = true;
      this.#setBuffering(true);
    }
    await this.#command(player, [
      "seek",
      String(this.#currentTime),
      "absolute",
      "exact",
    ]);
    this.#emitProgress();
    // Keep the system media session's elapsed playback time in sync after a
    // seek. macOS extrapolates the displayed position from the last reported
    // elapsed time + playback rate, so without this the Now Playing scrubber
    // would keep advancing from the pre-seek position until the next
    // play/pause/file-loaded update.
    this.#syncSystemMediaSession(this.#isPaused ? "paused" : "playing");
  }

  async setVolume(value: number): Promise<void> {
    const player = await this.#ensureStarted();
    await this.#setProperty(player, "volume", clampUnitVolume(value) * 100);
  }

  async clear(): Promise<void> {
    if (this.#player) {
      await this.#command(this.#player, ["stop"]);
    }

    this.#hasSource = false;
    this.#hasLoadedSource = false;
    this.#currentTime = 0;
    this.#duration = 0;
    this.#isPaused = true;
    this.#metadata = {};
    if (!this.#remoteProjectionActive) {
      await this.#player?.clearSystemMediaSession();
    }
    this.#setBuffering(false);
    this.#emit({ type: "playbackStateChanged", state: "idle" });
  }

  async updateMetadata(metadata: NativeAudioMetadata): Promise<void> {
    if (!this.#player) return;

    this.#metadata = metadata;

    await this.#setProperty(
      this.#player,
      "force-media-title",
      metadata.title ?? "",
    );
    await this.#updateSystemMediaSession(this.#isPaused ? "paused" : "playing");
  }

  async updateRemotePlaybackState(
    options: import("@aonsoku/audio-contract").NativeRemotePlaybackStateOptions,
  ): Promise<void> {
    const player = await this.#ensureStarted();
    this.#remoteProjectionActive = true;
    await player.updateSystemMediaSession(options.metadata, {
      state: options.isPlaying ? "playing" : "paused",
      position: Math.max(0, options.position),
      duration: Math.max(0, options.duration),
      waiting: options.isPlaying && options.isWaiting === true,
    });
  }

  async clearRemotePlaybackState(): Promise<void> {
    if (!this.#remoteProjectionActive) return;
    this.#remoteProjectionActive = false;
    if (!this.#player) return;

    if (this.#hasSource) {
      await this.#updateSystemMediaSession(
        this.#isPaused ? "paused" : "playing",
      );
    } else {
      await this.#player.clearSystemMediaSession();
    }
  }

  async settlePlaybackEnded(): Promise<void> {
    this.#isPaused = true;
    this.#currentTime = 0;
    if (!this.#remoteProjectionActive) {
      await this.#player?.clearSystemMediaSession();
    }
  }

  onEvent(listener: DesktopAudioEngineEventListener): () => void {
    this.#events.on("event", listener);

    return () => {
      this.#events.off("event", listener);
    };
  }

  getDiagnostics(): DesktopAudioEngineDiagnostics | undefined {
    return this.#diagnostics;
  }

  async checkAvailability(): Promise<DesktopAudioEngineDiagnostics> {
    try {
      await verifyLibMpvPlayer(this.#playerFactory);
    } catch (error) {
      nativeLogger.warn(
        `libmpv availability check failed: ${error instanceof Error ? error.message : String(error)}`,
        "libmpv-engine",
      );
      throw error;
    }
    nativeLogger.info(
      `libmpv available platformKey=${process.platform}-${process.arch}`,
      "libmpv-engine",
    );
    return (
      this.#diagnostics ?? {
        backend: "libmpv",
        status: "available",
        platformKey: `${process.platform}-${process.arch}`,
      }
    );
  }

  async destroy(): Promise<void> {
    this.#destroyed = true;
    this.#unsubscribeFromPlayer?.();
    this.#unsubscribeFromPlayer = null;
    const player = this.#player;
    this.#player = null;

    if (player) {
      if (this.#remoteProjectionActive || this.#hasSource) {
        await player.clearSystemMediaSession();
      }
      await player.destroy();
    }
  }

  async #ensureStarted(): Promise<MpvPlayer> {
    if (this.#destroyed) {
      throw new LibMpvAudioEngineError(
        "mpv-engine-destroyed",
        "libmpv audio engine has been destroyed.",
      );
    }

    if (this.#player) return this.#player;

    let player: MpvPlayer;
    try {
      player = this.#playerFactory();
    } catch (error) {
      throw toLibMpvError("libmpv-unavailable", error);
    }

    this.#unsubscribeFromPlayer = player.onEvent((event) =>
      this.#handleMpvEvent(event),
    );

    try {
      await initializeLibMpvPlayer(player);
    } catch (error) {
      this.#unsubscribeFromPlayer?.();
      this.#unsubscribeFromPlayer = null;
      await destroyMpvPlayerSafely(player);
      throw error;
    }

    this.#player = player;
    return player;
  }

  #handleMpvEvent(event: MpvPlayerEvent): void {
    if (this.#destroyed) return;

    switch (event.type) {
      case "start-file":
        this.#emit({ type: "playbackStateChanged", state: "loading" });
        this.#setBuffering(true);
        break;
      case "file-loaded":
        // Before the source counts as loaded, so that the session is
        // published once, below.
        if (!this.#isSongStream || !this.#isSeeking) this.#setBuffering(false);
        this.#hasSource = true;
        this.#hasLoadedSource = true;
        this.#emit({
          type: "playbackStateChanged",
          state: this.#isPaused ? "paused" : "playing",
        });
        this.#syncSystemMediaSession(this.#isPaused ? "paused" : "playing");
        // The metadata's duration may be the only one a stream ever has.
        if (this.#duration > 0) {
          this.#emit({ type: "durationChanged", duration: this.#duration });
        }
        this.#emitProgress();
        break;
      case "playback-restart":
        this.#isSeeking = false;
        this.#setBuffering(false);
        break;
      case "end-file":
        this.#handleEndFile(event);
        break;
      case "property-change":
        this.#handlePropertyChange(event);
        break;
      case "error":
        nativeLogger.error(
          `mpv error: ${event.code ?? ""} ${event.message}`,
          "libmpv-engine",
        );
        this.#settleFatalPlaybackError();
        this.#emitError(event.code ?? "mpv-error", event.message);
        break;
      case "system-media-command":
        this.#handleSystemMediaCommand(event);
        break;
      case "shutdown":
        this.#player = null;
        this.#hasSource = false;
        this.#hasLoadedSource = false;
        break;
    }
  }

  #handleEndFile(event: Extract<MpvPlayerEvent, { type: "end-file" }>): void {
    // All our loadfile commands replace the source; libmpv may report more
    // than one delayed stop when prepare and commit overlap file opening.
    // Explicit stop() already publishes the stopped state itself.
    if (event.reason === "stop") return;

    // libmpv reports a dropped transcode as its end, and a server it cannot
    // reach as an error, also before the stream has opened.
    if (
      this.#isSongStream &&
      (event.reason === "error" ||
        (event.reason === "eof" &&
          this.#hasLoadedSource &&
          endedEarly(this.#currentTime, this.#duration)))
    ) {
      // The source stays the current one while the service loads it again.
      this.#setBuffering(true);
      this.#hasLoadedSource = false;
      this.#emit({
        type: "interrupted",
        position: this.#currentTime,
        ...(event.reason === "error"
          ? { error: event.error ?? "mpv playback error" }
          : {}),
      });
      return;
    }

    this.#hasSource = false;
    this.#hasLoadedSource = false;
    this.#setBuffering(false);

    if (event.reason === "eof") {
      this.#emit({ type: "playbackStateChanged", state: "ended" });
      this.#emit({ type: "ended", reason: "finished" });
      return;
    }

    if (event.reason === "error") {
      this.#clearSystemMediaSession();
      this.#isPaused = true;
      this.#emitError(
        "mpv-playback-error",
        event.error ?? "mpv playback error",
      );
      return;
    }

    this.#clearSystemMediaSession();
    this.#emit({ type: "playbackStateChanged", state: "stopped" });
    this.#emit({ type: "ended", reason: "stopped" });
  }

  #handlePropertyChange(
    event: Extract<MpvPlayerEvent, { type: "property-change" }>,
  ): void {
    switch (event.name) {
      case "time-pos":
        // Between two files there is no position: keep the one a load starts at.
        if (typeof event.data !== "number" && this.#hasSource) return;
        this.#currentTime = normalizeSeconds(event.data);
        this.#emitProgress();
        break;
      case "duration": {
        const duration = normalizeSeconds(event.data);
        // For a transcode libmpv reports what has arrived so far.
        if (
          this.#isSongStream &&
          this.#hasSource &&
          duration < normalizeSeconds(this.#metadata.duration) - 1
        ) {
          return;
        }
        if (duration === this.#duration) return;

        this.#duration = duration;
        this.#emit({ type: "durationChanged", duration });
        this.#emitProgress();
        this.#syncSystemMediaSession(this.#isPaused ? "paused" : "playing");
        break;
      }
      case "pause":
        if (typeof event.data !== "boolean") return;

        this.#isPaused = event.data;
        if (!this.#hasLoadedSource) return;

        this.#emit({
          type: "playbackStateChanged",
          state: this.#isPaused ? "paused" : "playing",
        });
        this.#syncSystemMediaSession(this.#isPaused ? "paused" : "playing");
        break;
      case "paused-for-cache":
        if (typeof event.data === "boolean") {
          this.#setBuffering(event.data);
        }
        break;
      case "cache-buffering-state":
        // libmpv reports 100 unless it is paused for the cache, and 0 while
        // nothing has arrived yet, as on a dead connection.
        if (typeof event.data === "number") {
          this.#setBuffering(event.data < 100);
        }
        break;
    }
  }

  async #command(player: MpvPlayer, args: readonly string[]): Promise<void> {
    try {
      await player.command(args);
    } catch (error) {
      throw toLibMpvError("mpv-command-failed", error);
    }
  }

  async #setProperty(
    player: MpvPlayer,
    name: string,
    value: boolean | number | string | null,
  ): Promise<void> {
    try {
      await player.setProperty(name, value);
    } catch (error) {
      throw toLibMpvError("mpv-property-failed", error);
    }
  }

  #emitProgress(): void {
    this.#emit({
      type: "progress",
      currentTime: this.#currentTime,
      duration: this.#duration,
      bufferedTime: this.#currentTime,
    });
  }

  #handleSystemMediaCommand(
    event: Extract<MpvPlayerEvent, { type: "system-media-command" }>,
  ): void {
    if (this.#destroyed) return;

    const command = event.name as NativeAudioRemoteCommand;
    if (!isSupportedSystemMediaCommand(command)) return;

    const position =
      typeof event.data === "number" && Number.isFinite(event.data)
        ? event.data
        : undefined;

    this.#emit({
      type: "systemMediaCommand",
      command,
      ...(position !== undefined ? { position } : {}),
    });
  }

  #emitError(code: string, message: string): void {
    this.#emit({
      type: "error",
      code,
      message,
    });
  }

  #settleFatalPlaybackError(): void {
    this.#hasSource = false;
    this.#hasLoadedSource = false;
    this.#isPaused = true;
    this.#clearSystemMediaSession();
    this.#setBuffering(false);
  }

  /**
   * Reports whether this device waits for audio. While it waits for audio it
   * means to play, the system's media controls keep the playing state, and
   * with it Pause, but their clock stands still, as on iOS, so the session
   * is published again when such a wait begins or ends. A file libmpv has
   * yet to open counts as a wait, whatever its cache reports meanwhile.
   */
  #setBuffering(isBuffering: boolean): void {
    this.#emit({ type: "bufferingChanged", isBuffering });
    if (isBuffering === this.#isBuffering) return;

    this.#isBuffering = isBuffering;
    if (!this.#isPaused && this.#hasLoadedSource) {
      this.#syncSystemMediaSession("playing");
    }
  }

  #emit(event: DesktopAudioEngineEvent): void {
    this.#events.emit("event", event);
  }

  async #updateSystemMediaSession(
    state: "playing" | "paused" | "stopped",
  ): Promise<void> {
    if (!this.#player || !this.#hasSource || this.#remoteProjectionActive) {
      return;
    }

    await this.#player.updateSystemMediaSession(this.#metadata, {
      state,
      position: this.#currentTime,
      duration: this.#duration,
      waiting:
        state === "playing" && (this.#isBuffering || !this.#hasLoadedSource),
    });
  }

  #syncSystemMediaSession(state: "playing" | "paused" | "stopped"): void {
    this.#updateSystemMediaSession(state).catch((error) => {
      this.#emitSystemMediaSessionError(
        "system-media-session-update-failed",
        error instanceof Error ? error.message : String(error),
      );
    });
  }

  #clearSystemMediaSession(): void {
    if (this.#remoteProjectionActive) return;
    Promise.resolve(this.#player?.clearSystemMediaSession()).catch((error) => {
      this.#emitSystemMediaSessionError(
        "system-media-session-clear-failed",
        error instanceof Error ? error.message : String(error),
      );
    });
  }

  #emitSystemMediaSessionError(code: string, message: string): void {
    nativeLogger.error(`${code}: ${message}`, "libmpv-engine");
    this.#emit({ type: "systemMediaSessionError", code, message });
  }
}

function toLibMpvError(code: string, error: unknown): LibMpvAudioEngineError {
  if (error instanceof LibMpvAudioEngineError) return error;

  const message =
    error instanceof Error ? error.message : "libmpv audio engine failed.";

  return new LibMpvAudioEngineError(code, message);
}

export interface InitializeLibMpvPlayerOptions {
  // When false, the player is initialized without claiming the system media
  // command handler. The throwaway availability-check player uses this so it
  // cannot clobber the real playback player's handler.
  registerSystemMediaSession?: boolean;
}

export async function initializeLibMpvPlayer(
  player: MpvPlayer,
  options: InitializeLibMpvPlayerOptions = {},
): Promise<void> {
  try {
    await player.initialize({
      options: LIBMPV_ENGINE_OPTIONS,
      registerSystemMediaSession: options.registerSystemMediaSession ?? true,
    });
  } catch (error) {
    throw toLibMpvError("mpv-init-failed", error);
  }

  try {
    for (const property of LIBMPV_OBSERVED_PROPERTIES) {
      await player.observeProperty(property.name, property.format);
    }
  } catch (error) {
    throw toLibMpvError("mpv-observer-failed", error);
  }
}

export async function verifyLibMpvPlayer(
  playerFactory: MpvPlayerFactory,
): Promise<void> {
  let player: MpvPlayer;

  try {
    player = playerFactory();
  } catch (error) {
    throw toLibMpvError("libmpv-unavailable", error);
  }

  try {
    // The verification player is throwaway; it must not register (and on
    // destroy clear) the global system media command handler, or it races
    // with the real playback player and leaves macOS commands undelivered.
    await initializeLibMpvPlayer(player, { registerSystemMediaSession: false });
  } finally {
    await destroyMpvPlayerSafely(player);
  }
}

async function destroyMpvPlayerSafely(player: MpvPlayer): Promise<void> {
  try {
    await player.destroy();
  } catch {
    // Preserve the original startup/load failure; destroy is best-effort here.
  }
}

function normalizeSeconds(value: unknown): number {
  if (typeof value !== "number" || !Number.isFinite(value)) return 0;

  return Math.max(0, value);
}

function clampUnitVolume(value: number): number {
  if (!Number.isFinite(value)) return 1;
  return Math.max(0, Math.min(1, value));
}

const SUPPORTED_SYSTEM_MEDIA_COMMANDS: ReadonlySet<NativeAudioRemoteCommand> =
  new Set([
    "play",
    "pause",
    "stop",
    "togglePlayPause",
    "next",
    "previous",
    "seek",
  ]);

function isSupportedSystemMediaCommand(
  command: string,
): command is NativeAudioRemoteCommand {
  return SUPPORTED_SYSTEM_MEDIA_COMMANDS.has(
    command as NativeAudioRemoteCommand,
  );
}
