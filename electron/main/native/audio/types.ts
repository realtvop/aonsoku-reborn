import type {
  NativeAudioEventName,
  NativeAudioEvents,
  NativeAudioMetadata,
  NativeAudioRemoteCommand,
  NativeRemotePlaybackStateOptions,
} from "@aonsoku/audio-contract";

export type NativeAudioServiceEvent = {
  [TEvent in NativeAudioEventName]: {
    eventName: TEvent;
    event: NativeAudioEvents[TEvent];
  };
}[NativeAudioEventName];

export type NativeAudioServiceEventListener = (
  payload: NativeAudioServiceEvent,
) => void;

export type DesktopAudioEngineEvent =
  | {
      type: "playbackStateChanged";
      state: NativeAudioEvents["playbackStateChanged"]["state"];
    }
  | {
      type: "progress";
      currentTime: number;
      duration: number;
      bufferedTime?: number;
    }
  | {
      type: "durationChanged";
      duration: number;
    }
  | {
      type: "bufferingChanged";
      isBuffering: boolean;
    }
  | {
      type: "ended";
      reason?: NativeAudioEvents["ended"]["reason"];
    }
  | {
      /**
       * A song's stream stopped before the song did, or, with an `error`,
       * may not have opened at all.
       */
      type: "interrupted";
      position: number;
      error?: string;
    }
  | {
      type: "error";
      code?: string;
      message: string;
    }
  | {
      type: "systemMediaSessionError";
      code: string;
      message: string;
    }
  | {
      type: "systemMediaCommand";
      command: NativeAudioRemoteCommand;
      position?: number;
    };

export type DesktopAudioEngineEventListener = (
  event: DesktopAudioEngineEvent,
) => void;

export interface ResolvedNativeAudioSource {
  kind: "stream" | "radio" | "native-file";
  target: string;
}

export interface DesktopAudioEngineLoadOptions {
  source: ResolvedNativeAudioSource;
  metadata?: NativeAudioMetadata;
  autoplay?: boolean;
  startTime?: number;
}

export type DesktopAudioEngineDiagnostics =
  | {
      backend: "libmpv";
      status: "available";
      platformKey: string;
      runtimeInfo?: Record<string, string>;
    }
  | {
      backend: "libmpv";
      status: "unavailable";
      code: string;
      message: string;
      platformKey?: string;
      searchedPaths?: string[];
    };

export interface DesktopAudioEngine {
  load(options: DesktopAudioEngineLoadOptions): Promise<void>;
  play(): Promise<void>;
  pause(): Promise<void>;
  stop(): Promise<void>;
  seek(position: number): Promise<void>;
  setVolume(value: number): Promise<void>;
  clear(): Promise<void>;
  updateMetadata(metadata: NativeAudioMetadata): Promise<void>;
  updateRemotePlaybackState(
    options: NativeRemotePlaybackStateOptions,
  ): Promise<void>;
  clearRemotePlaybackState(): Promise<void>;
  settlePlaybackEnded(): Promise<void>;
  onEvent(listener: DesktopAudioEngineEventListener): () => void;
  getDiagnostics?(): DesktopAudioEngineDiagnostics | undefined;
  checkAvailability?(): Promise<DesktopAudioEngineDiagnostics>;
  destroy?(): Promise<void> | void;
}
