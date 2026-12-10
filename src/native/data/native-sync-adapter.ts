import type {
  NativeCoverCacheChangedEvent,
  NativeSyncOptions,
} from "@aonsoku/capacitor-native/data";
import { queryClient } from "@/lib/queryClient";
import { AonsokuNativeData } from "@/native/data/facade";
import { isPlaylistOrderSaving } from "@/queries/playlists";
import { coverKey } from "@/service/cache/cache-keys";
import { playlists as playlistService } from "@/service/playlists";
import { useCacheStore } from "@/store/cache.store";
import {
  getCacheIndexActions,
  getCacheIndexItems,
} from "@/store/cache-index.store";
import type { SyncState } from "@/types/cache";
import {
  FAVORITES_PLAYLIST_ID,
  type PlaylistWithEntries,
} from "@/types/responses/playlist";
import { queryKeys } from "@/utils/queryKeys";

/**
 * Native sync does not write the renderer's playlist copies, so a loaded
 * playlist the native library shows as changed is read from the server
 * again instead of from that stale copy.
 */
async function refreshLoadedPlaylists(): Promise<void> {
  const queries = queryClient
    .getQueryCache()
    .findAll({ queryKey: queryKeys.playlist.single });
  if (queries.length === 0 || !useCacheStore.getState().status.isOnline) return;

  const { items } = await AonsokuNativeData.getPlaylists({
    limit: 100_000,
    offset: 0,
  });
  const summaries = new Map(items.map((playlist) => [playlist.id, playlist]));

  await Promise.all(
    queries.map(async ({ queryKey, state }) => {
      const id = queryKey[2];
      const shown = state.data as PlaylistWithEntries | null | undefined;
      if (typeof id !== "string" || id === FAVORITES_PLAYLIST_ID || !shown)
        return;
      // A dragged order that is saving refreshes its playlist itself.
      if (isPlaylistOrderSaving(id)) return;
      const summary = summaries.get(id);
      if (
        summary &&
        summary.changed === shown.changed &&
        summary.songCount === shown.songCount
      )
        return;
      try {
        const playlist = await playlistService.getOne(id);
        if (isPlaylistOrderSaving(id)) return;
        queryClient.setQueryData(queryKey, playlist);
      } catch (err) {
        console.warn(`[native-sync] failed to refresh playlist ${id}:`, err);
      }
    }),
  );
}

class NativeSyncAdapter {
  private listenerHandles: Array<{ remove: () => Promise<void> }> = [];
  private initialized = false;
  private listenerReady: Promise<void>;

  constructor() {
    this.listenerReady = this.setupListeners();
  }

  private async setupListeners() {
    const syncHandle = await AonsokuNativeData.addListener(
      "syncStateChanged",
      (state: Partial<SyncState>) => {
        useCacheStore.getState().actions.updateSyncState(state);
      },
    );
    this.listenerHandles.push(syncHandle);

    const dataHandle = await AonsokuNativeData.addListener(
      "dataChanged",
      (event: { tables: string[] }) => {
        const queryKeyMap: Record<string, string[][]> = {
          artists: [["artists"]],
          albums: [["albums"]],
          songs: [["songs"], ["favorites", "count"], ["favorites", "list"]],
          genres: [["genres"]],
          favorites: [
            ["favorites", "count"],
            ["favorites", "list"],
          ],
        };

        for (const table of event.tables) {
          const keys = queryKeyMap[table];
          if (keys) {
            for (const key of keys) {
              queryClient.invalidateQueries({ queryKey: key });
            }
          }
        }

        if (event.tables.includes("playlists")) {
          queryClient.invalidateQueries({
            queryKey: queryKeys.playlist.all,
            exact: true,
          });
          refreshLoadedPlaylists().catch((err) =>
            console.warn("[native-sync] failed to refresh playlists:", err),
          );
        }
      },
    );
    this.listenerHandles.push(dataHandle);

    const coverHandle = await AonsokuNativeData.addListener(
      "coverCacheChanged",
      (event: NativeCoverCacheChangedEvent) => {
        const key = coverKey(event.coverArtId);
        if (!event.file) {
          getCacheIndexActions().removeItem(key);
          return;
        }

        const previous = getCacheIndexItems()[key];
        const now = Date.now();
        getCacheIndexActions().addItem(key, {
          id: event.coverArtId,
          type: "cover",
          source: previous?.source ?? "explicit",
          coverSize: event.file.coverSize ?? previous?.coverSize,
          revision: event.file.revision,
          sizeBytes: event.file.sizeBytes ?? previous?.sizeBytes ?? 0,
          cachedAt: Math.max(now, (previous?.cachedAt ?? 0) + 1),
          lastAccessedAt: now,
        });
      },
    );
    this.listenerHandles.push(coverHandle);
  }

  async initialize(): Promise<void> {
    if (this.initialized) return;
    await this.listenerReady;
    await AonsokuNativeData.initialize();
    this.initialized = true;
  }

  async syncAll(options?: Record<string, unknown>): Promise<void> {
    await this.initialize();
    await AonsokuNativeData.syncAll(options);
  }

  async syncIncremental(options?: Record<string, unknown>): Promise<void> {
    await this.initialize();
    await AonsokuNativeData.syncIncremental(
      options as NativeSyncOptions | undefined,
    );
  }

  cancel(): void {
    AonsokuNativeData.cancelSync();
  }
}

export const nativeSyncAdapter = new NativeSyncAdapter();
