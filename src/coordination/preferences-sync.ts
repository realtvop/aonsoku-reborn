// Account preference sync over a coordination server (capability
// PREFERENCES, `/v1/preferences`). The merge rules are the shared pure ones
// in `@aonsoku/core/coordination-shared`; this drives them for Web and
// Electron from `CoordinationManager`: on every `welcome` that negotiated
// the capability it pushes this device's pending edits and then pulls, it
// pulls again on `preferences_changed`, pushes local edits right away, and
// retries on the manager's periodic tick. Without the capability (an older
// server, or no coordination at all) edits stay local and pending.

import {
  ALBUM_TRACK_COVERS_NAMESPACE,
  applyPreferencePull,
  applyPreferencePush,
  CoordinationCapability,
  decodePreferencePull,
  decodePreferencePush,
  hasPendingPreferences,
  isPreferenceSyncUnsupported,
  type PreferenceDocument,
  type PreferenceOperation,
  pendingPreferenceOperations,
  preferenceSyncScope,
  preferencesChangeConcerns,
  rebasePreferenceDocument,
  SHUFFLE_EXCLUSIONS_NAMESPACE,
} from "@aonsoku/core/coordination-shared";
import {
  subscribeAlbumTrackCoverEdits,
  useAlbumTrackCoversStore,
} from "@/store/album-track-covers.store";
import { useAppStore } from "@/store/app.store";
import {
  subscribeShuffleExclusionEdits,
  useShuffleExclusionsStore,
} from "@/store/shuffle-exclusions.store";
import { CoordinationApiError } from "./httpClient";

/** One namespace of account preferences as this device keeps it. */
export interface PreferenceNamespaceStore {
  namespace: string;
  /** False until the persisted document has been read. */
  isReady(): boolean;
  getDocument(): PreferenceDocument;
  /** Stores (and persists) a sync result; not a local edit. */
  setDocument(document: PreferenceDocument): void;
  /** Calls `listener` after every local edit. */
  subscribeLocalEdits(listener: () => void): () => void;
}

/** `/v1/preferences` over the current connection's HTTP client. */
export interface PreferenceSyncTransport {
  pull(namespace: string, afterRevision: number): Promise<unknown>;
  push(operations: PreferenceOperation[]): Promise<unknown>;
}

export const albumTrackCoversPreferences: PreferenceNamespaceStore = {
  namespace: ALBUM_TRACK_COVERS_NAMESPACE,
  isReady: () => useAlbumTrackCoversStore.persist.hasHydrated(),
  getDocument: () => useAlbumTrackCoversStore.getState().document,
  setDocument: (document) =>
    useAlbumTrackCoversStore.getState().actions.replaceDocument(document),
  subscribeLocalEdits: subscribeAlbumTrackCoverEdits,
};

export const shuffleExclusionsPreferences: PreferenceNamespaceStore = {
  namespace: SHUFFLE_EXCLUSIONS_NAMESPACE,
  isReady: () => useShuffleExclusionsStore.persist.hasHydrated(),
  getDocument: () => useShuffleExclusionsStore.getState().document,
  setDocument: (document) =>
    useShuffleExclusionsStore.getState().actions.replaceDocument(document),
  subscribeLocalEdits: subscribeShuffleExclusionEdits,
};

/**
 * The server-side copy a document syncs with: the coordination server and
 * the account there (the username when no account id is stored).
 */
export function coordinationPreferenceScope(
  serverUrl: string,
  accountId: string | null | undefined,
): string | null {
  const account = accountId || useAppStore.getState().data.username;
  return account ? preferenceSyncScope(serverUrl, account) : null;
}

const UNLIMITED = Number.POSITIVE_INFINITY;

export class PreferenceSync {
  /** Bumped per connection, so a sync of an older one stops writing. */
  private connection = 0;
  private transport: PreferenceSyncTransport | null = null;
  private scope: string | null = null;
  private pullOwed = false;
  private wanted = false;
  private running = false;

  constructor(private readonly stores: readonly PreferenceNamespaceStore[]) {
    for (const store of stores) {
      store.subscribeLocalEdits(() => this.flush());
    }
  }

  /** A `welcome`: syncs when the connection negotiated PREFERENCES. */
  connected(
    negotiated: number,
    scope: string | null,
    transport: PreferenceSyncTransport,
  ): void {
    this.connection++;
    const supported =
      (negotiated & CoordinationCapability.PREFERENCES) !== 0 && !!scope;
    this.transport = supported ? transport : null;
    this.scope = supported ? scope : null;
    this.pullOwed = supported;
    if (supported) this.schedule();
  }

  disconnected(): void {
    this.connection++;
    this.transport = null;
    this.scope = null;
    this.pullOwed = false;
  }

  /** A `preferences_changed` notice from another device's write. */
  changed(message: { latestRevision?: unknown; namespaces?: unknown }): void {
    if (!this.transport) return;
    const concerns = this.stores.some(
      (store) =>
        !store.isReady() ||
        preferencesChangeConcerns(
          store.getDocument(),
          store.namespace,
          message,
        ),
    );
    if (!concerns) return;
    this.pullOwed = true;
    this.schedule();
  }

  /** Sends local edits now when the connection supports it. */
  flush(): void {
    if (this.transport) this.schedule();
  }

  /** The periodic retry of pending edits and of a failed pull. */
  tick(): void {
    if (!this.transport) return;
    const pending = this.stores.some(
      (store) => store.isReady() && hasPendingPreferences(store.getDocument()),
    );
    if (pending || this.pullOwed) this.schedule();
  }

  /** Runs one sync at a time; requests made meanwhile run once after it. */
  private schedule(): void {
    this.wanted = true;
    if (this.running) return;
    this.running = true;
    this.drain().catch((error) => {
      console.warn("[coordination] preference sync failed:", error);
    });
  }

  private async drain(): Promise<void> {
    try {
      while (this.wanted) {
        this.wanted = false;
        await this.sync();
      }
    } finally {
      this.running = false;
    }
  }

  private async sync(): Promise<void> {
    const { transport, scope, connection } = this;
    if (!transport || !scope) return;
    const current = () => connection === this.connection;
    const pull = this.pullOwed;
    this.pullOwed = false;
    try {
      if (this.stores.some((store) => !store.isReady())) {
        // Not read from storage yet: try again on the next tick.
        this.pullOwed = true;
        return;
      }
      for (const store of this.stores) {
        store.setDocument(rebasePreferenceDocument(store.getDocument(), scope));
        await this.push(store, transport, current);
        if (!current()) return;
      }
      if (!pull) return;
      for (const store of this.stores) {
        await this.pull(store, transport, current);
        if (!current()) return;
      }
    } catch (error) {
      if (!current()) return;
      if (
        error instanceof CoordinationApiError &&
        isPreferenceSyncUnsupported(error.httpStatus)
      ) {
        // An older server: stay local until the next welcome.
        this.transport = null;
        this.scope = null;
        return;
      }
      if (pull) this.pullOwed = true;
      console.warn("[coordination] preference sync failed:", error);
    }
  }

  /** Pushes pending edits while there are some and the server settles them. */
  private async push(
    store: PreferenceNamespaceStore,
    transport: PreferenceSyncTransport,
    current: () => boolean,
  ): Promise<void> {
    for (;;) {
      const operations = pendingPreferenceOperations(
        store.getDocument(),
        store.namespace,
      );
      if (operations.length === 0) return;
      const response = decodePreferencePush(await transport.push(operations));
      if (!current()) return;
      if (!response) throw new Error("preferences: malformed push answer");
      const next = applyPreferencePush(
        store.getDocument(),
        store.namespace,
        operations,
        response,
      );
      store.setDocument(next);
      const sent = new Set(operations.map((op) => op.operationId));
      const unsettled = pendingPreferenceOperations(
        next,
        store.namespace,
        UNLIMITED,
      ).filter((op) => sent.has(op.operationId));
      if (unsettled.length === operations.length) return;
    }
  }

  /** Pulls from the document's cursor until the server has no more. */
  private async pull(
    store: PreferenceNamespaceStore,
    transport: PreferenceSyncTransport,
    current: () => boolean,
  ): Promise<void> {
    for (;;) {
      const cursor = store.getDocument().cursor;
      const response = decodePreferencePull(
        await transport.pull(store.namespace, cursor),
      );
      if (!current()) return;
      if (!response) throw new Error("preferences: malformed pull answer");
      const next = applyPreferencePull(
        store.getDocument(),
        store.namespace,
        response,
      );
      store.setDocument(next);
      if (!response.hasMore || next.cursor <= cursor) return;
    }
  }
}
