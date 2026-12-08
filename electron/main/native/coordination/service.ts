import { COORDINATION_PROTOCOL_VERSION, coordinationTicketUrl } from "@aonsoku/core/coordination-shared";
import { randomUUID } from "node:crypto";
import type {
  CoordinationConfigOptions,
  CoordinationConnectOptions,
  CoordinationHttpRequestOptions,
  CoordinationSnapshotOptions,
  CoordinationTokenOptions,
} from "@aonsoku/capacitor-native/coordination";
import WebSocket from "ws";
import type { Envelope } from "../../../../src/coordination/types";
import { AonsokuStore } from "../../core/store";
import { ProtectedValue } from "../../core/protected-value";
import {
  DesktopCoordinationPlayback,
  type DesktopCoordinationPlaybackState,
} from "./playback";

interface CoordinationStore {
  encryptedTokens?: string;
  tokens?: CoordinationTokenOptions;
  config?: CoordinationConfigOptions;
  lastSeq?: number;
  playback?: DesktopCoordinationPlaybackState;
}

type Emit = (event: string, payload: unknown) => void;

export class DesktopNativeCoordinationService {
  private readonly store = new AonsokuStore<CoordinationStore>({
    name: "native-coordination",
  });
  private readonly tokens = new ProtectedValue<CoordinationTokenOptions>({
    readEncrypted: () => this.store.get("encryptedTokens"),
    writeEncrypted: (value) => this.store.set("encryptedTokens", value),
    clearEncrypted: () => this.store.delete("encryptedTokens"),
    readLegacy: () => this.store.get("tokens"),
    clearLegacy: () => this.store.delete("tokens"),
  });
  private ws: WebSocket | null = null;
  private state:
    | "disconnected"
    | "connecting"
    | "connected"
    | "reconnecting"
    | "error" = "disconnected";
  private heartbeat: ReturnType<typeof setInterval> | null = null;
  private generationByDevice = new Map<string, number>();
  private revisionByDevice = new Map<string, number>();
  private activeControlTarget: string | null = null;
  private readonly playback: DesktopCoordinationPlayback | null;

  constructor(
    private readonly emit: Emit,
    playbackOptions?: Omit<
      ConstructorParameters<typeof DesktopCoordinationPlayback>[0],
      "send" | "loadState" | "saveState"
    >,
  ) {
    this.playback = playbackOptions
      ? new DesktopCoordinationPlayback({
          ...playbackOptions,
          send: (message) => this.send(message),
          loadState: () => this.store.get("playback"),
          saveState: (state) => this.store.set("playback", state),
        })
      : null;
  }

  storeTokens(options: CoordinationTokenOptions): void {
    this.tokens.set(options);
  }
  loadTokens(): CoordinationTokenOptions | null {
    return this.tokens.get();
  }
  clearTokens(): void {
    this.tokens.clear();
  }
  storeConfig(options: CoordinationConfigOptions): void {
    this.store.set("config", options);
  }
  loadConfig(): CoordinationConfigOptions | null {
    return this.store.get("config") ?? null;
  }

  async request(options: CoordinationHttpRequestOptions) {
    const response = await fetch(options.url, {
      method: options.method,
      headers: options.headers,
      body: options.body,
      signal: AbortSignal.timeout(30_000),
    });
    return {
      status: response.status,
      statusText: response.statusText,
      body: await response.text(),
    };
  }

  async connect(options: CoordinationConnectOptions): Promise<void> {
    await this.disconnect();
    this.setState("connecting", options.deviceId);
    const url = coordinationTicketUrl(options.wsUrl, options.ticket);
    await new Promise<void>((resolve, reject) => {
      const ws = new WebSocket(url);
      this.ws = ws;
      ws.once("open", () => {
        if (this.ws !== ws) {
          resolve();
          return;
        }
        this.setState("connected", options.deviceId);
        this.send({
          version: options.protocolVersion,
          messageId: randomUUID(),
          type: "hello",
          protocolVersion: options.protocolVersion,
          capabilities: options.capabilities,
          deviceId: options.deviceId,
          ticket: options.ticket,
          lastSeq: options.lastSeq ?? this.store.get("lastSeq") ?? 0,
        });
        this.heartbeat = setInterval(() => {
          this.send({ version: COORDINATION_PROTOCOL_VERSION, messageId: randomUUID(), type: "heartbeat" });
        }, 15_000);
        resolve();
      });
      ws.on("message", (data) => {
        if (this.ws === ws) this.handleMessage(data.toString());
      });
      ws.once("error", (error) => {
        if (this.ws === ws) this.setState("error", options.deviceId);
        reject(error);
      });
      ws.on("close", () => {
        if (this.ws !== ws) return;
        this.playback?.stop();
        this.stopHeartbeat();
        if (this.ws === ws) this.ws = null;
        this.setState("reconnecting", options.deviceId);
        this.emit("coordinationReconnectNeeded", {});
      });
    });
  }

  async disconnect(): Promise<void> {
    this.playback?.stop();
    this.stopHeartbeat();
    const ws = this.ws;
    this.ws = null;
    if (ws) {
      ws.removeAllListeners("close");
      ws.close();
    }
    this.setState("disconnected", null);
  }

  async destroy(): Promise<void> {
    await this.disconnect();
    this.playback?.destroy();
  }

  getState() {
    return { state: this.state, deviceId: this.loadTokens()?.deviceId ?? null };
  }

  publishSnapshot(options: CoordinationSnapshotOptions): void {
    this.send({
      version: COORDINATION_PROTOCOL_VERSION,
      messageId: randomUUID(),
      type: "snapshot",
      sessionId: options.sessionId,
      generation: options.generation,
      snapshotRevision: options.snapshotRevision,
      snapshot: JSON.parse(options.snapshotJson),
    });
  }

  /** Withdraws this device's published snapshot (renderer-owned playback). */
  withdrawSnapshot(): void {
    this.send({
      version: COORDINATION_PROTOCOL_VERSION,
      messageId: randomUUID(),
      type: "withdraw_snapshot",
    });
  }

  sendCommand(options: {
    targetDeviceId: string;
    expectedGeneration: number;
    commandJson: string;
    messageId?: string;
  }): void {
    this.send({
      version: COORDINATION_PROTOCOL_VERSION,
      messageId: options.messageId ?? randomUUID(),
      type: "command",
      targetDeviceId: options.targetDeviceId,
      expectedGeneration: options.expectedGeneration,
      command: JSON.parse(options.commandJson),
    });
  }

  sendActiveControlCommand(options: { commandJson: string }): void {
    if (!this.activeControlTarget) throw new Error("No active control target");
    const generation = this.generationByDevice.get(this.activeControlTarget);
    if (generation === undefined)
      throw new Error("No generation for active target");
    this.sendCommand({
      targetDeviceId: this.activeControlTarget,
      expectedGeneration: generation,
      commandJson: options.commandJson,
    });
  }

  requestHandoffCandidate(
    sourceDeviceId: string,
    expectedGeneration: number,
    expectedSnapshotRevision: number,
  ): void {
    this.send({
      version: COORDINATION_PROTOCOL_VERSION,
      messageId: randomUUID(),
      type: "handoff_candidate_request",
      sourceDeviceId,
      expectedGeneration,
      expectedSnapshotRevision,
    });
  }

  requestHandoffCandidateFromCache({
    sourceDeviceId,
  }: {
    sourceDeviceId: string;
  }): void {
    const generation = this.generationByDevice.get(sourceDeviceId);
    const revision = this.revisionByDevice.get(sourceDeviceId);
    if (generation === undefined || revision === undefined)
      throw new Error("No cached source snapshot");
    this.requestHandoffCandidate(sourceDeviceId, generation, revision);
  }

  sendTargetReady(
    transactionId: string,
    generation: number,
    snapshotRevision: number,
    sourceDeviceId: string,
    sessionId: string,
  ): void {
    this.send({
      version: COORDINATION_PROTOCOL_VERSION,
      messageId: randomUUID(),
      type: "target_ready",
      transactionId,
      generation,
      snapshotRevision,
      sourceDeviceId,
      sessionId,
    });
  }

  sendRelinquishAck(options: {
    transactionId: string;
    snapshotJson: string;
  }): void {
    this.send({
      version: COORDINATION_PROTOCOL_VERSION,
      messageId: randomUUID(),
      type: "relinquish_ack",
      transactionId: options.transactionId,
      snapshot: JSON.parse(options.snapshotJson),
    });
  }

  sendControlSessionBegin({
    targetDeviceId,
  }: {
    targetDeviceId: string;
  }): void {
    this.activeControlTarget = targetDeviceId;
    this.playback?.setControlling(true);
    this.send({
      version: COORDINATION_PROTOCOL_VERSION,
      messageId: randomUUID(),
      type: "control_session_begin",
      targetDeviceId,
    });
  }

  sendControlSessionEnd(): void {
    this.activeControlTarget = null;
    this.playback?.setControlling(false);
    this.send({
      version: COORDINATION_PROTOCOL_VERSION,
      messageId: randomUUID(),
      type: "control_session_end",
    });
  }

  requestSnapshots(): void {
    this.send({
      version: COORDINATION_PROTOCOL_VERSION,
      messageId: randomUUID(),
      type: "request_snapshots",
    });
  }

  private send(envelope: Record<string, unknown>): void {
    if (this.ws?.readyState === WebSocket.OPEN)
      this.ws.send(JSON.stringify(envelope));
  }

  private handleMessage(raw: string): void {
    let envelope: Record<string, unknown>;
    try {
      envelope = JSON.parse(raw) as Record<string, unknown>;
    } catch {
      return;
    }
    if (envelope.type === "welcome") this.playback?.start();
    if (typeof envelope.seq === "number")
      this.store.set("lastSeq", envelope.seq);
    if (
      envelope.type === "snapshot_projection" &&
      typeof envelope.deviceId === "string"
    ) {
      if (typeof envelope.generation === "number")
        this.generationByDevice.set(envelope.deviceId, envelope.generation);
      if (typeof envelope.snapshotRevision === "number")
        this.revisionByDevice.set(envelope.deviceId, envelope.snapshotRevision);
    }
    if (envelope.type === "snapshot_withdrawn" && typeof envelope.deviceId === "string") {
      this.generationByDevice.delete(envelope.deviceId);
      this.revisionByDevice.delete(envelope.deviceId);
    }
    if (envelope.type === "command_ack") {
      this.emit("coordinationAck", {
        messageId: envelope.messageId,
        resultJson: JSON.stringify(envelope.result),
      });
      return;
    }
    if (
      this.playback &&
      [
        "command",
        "handoff_candidate",
        "prepare_relinquish",
        "handoff_committed",
        "handoff_failed",
        "session_superseded",
      ].includes(String(envelope.type))
    ) {
      this.playback
        .handle(envelope as unknown as Envelope)
        .then(() => {
          // UI completion still needs the committed event; playback has already
          // been applied by the native owner.
          if (envelope.type !== "command")
            this.emit("coordinationEvent", { envelopeJson: raw });
        })
        .catch((error) => {
          this.emit("coordinationEvent", {
            envelopeJson: JSON.stringify({
              version: COORDINATION_PROTOCOL_VERSION,
              messageId: randomUUID(),
              type: "handoff_failed",
              transactionId: envelope.transactionId,
              code: "unsupported_media",
            }),
          });
          console.error(
            "Native coordination playback failed",
            error instanceof Error ? error.message : "unknown error",
          );
        });
      return;
    }
    if (!this.playback && envelope.type === "command") {
      // Web Audio fallback uses the same immediate ACK behavior as wsClient.
      this.send({
        version: COORDINATION_PROTOCOL_VERSION,
        messageId: envelope.messageId,
        type: "command_ack",
        result: { status: "ok" },
      });
    }
    this.emit("coordinationEvent", { envelopeJson: raw });
  }

  private setState(state: typeof this.state, deviceId: string | null): void {
    this.state = state;
    this.emit("coordinationStateChange", { state, deviceId });
  }

  private stopHeartbeat(): void {
    if (this.heartbeat) clearInterval(this.heartbeat);
    this.heartbeat = null;
  }
}
