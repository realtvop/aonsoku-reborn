// Play history sync over a coordination server (capability HISTORY_SYNC,
// `/v1/history`). The rules are the shared pure ones in
// `@aonsoku/core/coordination-shared` (history.ts); this drives them for Web
// and Electron from `CoordinationManager`: on every `welcome` that negotiated
// the capability, after each local edit and on `history_changed` it pushes
// what the server does not know and then pulls, and it retries on the
// manager's periodic tick. Without the capability the history stays local.

import {
  applyHistoryPull,
  applyHistoryPush,
  CoordinationCapability,
  decodeHistoryPull,
  decodeHistoryPush,
  type HistoryPushRequest,
  historyChangeConcerns,
  pendingHistoryPush,
  rebaseHistory,
} from "@aonsoku/core/coordination-shared";
import {
  receivedHistorySong,
  subscribePlayHistoryEdits,
  usePlayHistoryStore,
} from "@/store/playHistory.store";

/** `/v1/history` over the current connection's HTTP client. */
export interface HistorySyncTransport {
  pull(afterRevision: number): Promise<unknown>;
  push(request: HistoryPushRequest): Promise<unknown>;
}

interface Connection {
  scope: string;
  transport: HistorySyncTransport;
}

const isReady = () => usePlayHistoryStore.persist.hasHydrated();
const getDocument = () => usePlayHistoryStore.getState().document;
const { replaceDocument } = usePlayHistoryStore.getState().actions;

export class HistorySync {
  /** Null while no connection supports the sync. */
  private connection: Connection | null = null;
  /** A sync is owed: requested, or failed and to be tried again. */
  private owed = false;
  private running = false;

  constructor() {
    subscribePlayHistoryEdits(() => this.request());
  }

  /** A `welcome`: syncs when the connection negotiated HISTORY_SYNC. */
  connected(
    negotiated: number,
    scope: string | null,
    transport: HistorySyncTransport,
  ): void {
    const supported =
      (negotiated & CoordinationCapability.HISTORY_SYNC) !== 0 && scope;
    this.connection = supported ? { scope, transport } : null;
    this.request();
  }

  disconnected(): void {
    this.connection = null;
    this.owed = false;
  }

  /** A `history_changed` notice from another device's write. */
  changed(message: { latestRevision?: unknown }): void {
    if (!isReady() || historyChangeConcerns(getDocument(), message)) {
      this.request();
    }
  }

  /** The periodic retry of a sync that failed. */
  tick(): void {
    if (this.owed) this.request();
  }

  /** Runs one sync at a time; one asked for meanwhile runs after it. */
  private request(): void {
    if (!this.connection) return;
    this.owed = true;
    if (!this.running) this.run();
  }

  private async run(): Promise<void> {
    this.running = true;
    try {
      // Not read from storage yet: the next tick tries again.
      while (this.owed && this.connection && isReady()) {
        this.owed = false;
        await this.sync(this.connection);
      }
    } catch (error) {
      // A connection that was left owes nothing; its successor asks itself.
      if (this.connection) this.owed = true;
      console.warn("[coordination] history sync failed:", error);
    } finally {
      this.running = false;
    }
  }

  private async sync(connection: Connection): Promise<void> {
    const { scope, transport } = connection;
    const current = () => connection === this.connection;
    replaceDocument(rebaseHistory(getDocument(), scope));
    for (;;) {
      const request = pendingHistoryPush(getDocument());
      if (!request) break;
      const response = decodeHistoryPush(await transport.push(request));
      if (!current()) return;
      if (!response) throw new Error("history: malformed push answer");
      replaceDocument(applyHistoryPush(getDocument(), request, response));
    }
    const response = decodeHistoryPull(
      await transport.pull(getDocument().cursor),
    );
    if (!current()) return;
    if (!response) throw new Error("history: malformed pull answer");
    replaceDocument(
      applyHistoryPull(getDocument(), response, receivedHistorySong),
    );
  }
}
