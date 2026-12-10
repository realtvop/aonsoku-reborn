// Zustand store for coordination state (design §5.2, §12.1).
// Bridges the CoordinationManager with React components.

import { create } from "zustand";
import { immer } from "zustand/middleware/immer";
import type { CoordinationCredentials } from "./httpClient";
import { CoordinationManager } from "./manager";
import { useAppStore } from "@/store/app.store";
import type { DeviceDto, DeviceId, PlaybackSnapshot } from "./types";
import type { ConnectionState } from "./wsClient";

interface CoordinationState {
  manager: CoordinationManager;
  isConnected: boolean;
  connectionState: ConnectionState;
  devices: DeviceDto[];
  deviceId: DeviceId | null;
  lastSyncAt: number | null;
  error: string | null;
  deviceSnapshots: Record<
    DeviceId,
    {
      snapshot: PlaybackSnapshot;
      isOnline: boolean;
      generation: number;
      snapshotRevision: number;
      lastUpdatedAt: number;
      serverTime: number;
      lastConfirmedAt: number;
      receivedAtPerformance: number;
    }
  >;
  controlledDeviceId: DeviceId | null;

  loadState: () => Promise<void>;
  saveConfig: (config: {
    serverUrl: string;
    identityUrl: string;
  }) => Promise<void>;
  connect: (
    creds: CoordinationCredentials,
    deviceName: string,
    platform: string,
    clientVersion: string,
  ) => Promise<void>;
  disconnectCurrentDevice: () => Promise<void>;
  endSession: () => Promise<void>;
  deleteAccount: () => Promise<void>;
  renameDevice: (id: DeviceId, name: string) => Promise<void>;
  revokeDevice: (id: DeviceId) => Promise<void>;
  setError: (error: string | null) => void;
  setControlledDevice: (id: DeviceId | null) => void;
  setLocalDeviceSnapshot: (
    snapshot: PlaybackSnapshot,
    generation: number,
    snapshotRevision: number,
  ) => void;
  /** Forgets this device's own snapshot after it withdrew it. */
  clearLocalDeviceSnapshot: () => void;
}

const callbacks = {
  onConnectionStateChange: () => {},
  onDevicesChanged: () => {},
  onDeviceSnapshot: () => {},
  onRemoteCommand: () => {},
  onHandoffCandidate: () => {},
  onPrepareRelinquish: () => {},
  onHandoffCommitted: () => {},
  onHandoffFailed: () => {},
  onSessionSuperseded: () => {},
  onError: () => {},
};

export const useCoordinationStore = create<CoordinationState>()(
  immer((set) => {
    let loadStatePromise: Promise<void> | null = null;
    function getRecoveryCredentials(): CoordinationCredentials | null {
      const config = manager.getConfig();
      const { username, password, authType } = useAppStore.getState().data;
      if (!config?.identityUrl || !username || !password || authType === null) {
        return null;
      }
      return {
        identityUrl: config.identityUrl,
        username,
        password,
        authType,
      };
    }
    const manager = new CoordinationManager(
      {
        ...callbacks,
        onConnectionStateChange: (state) => {
          set((s) => {
            s.connectionState = state;
            s.isConnected = state === "connected";
            if (state !== "connected") s.deviceSnapshots = {};
          });
        },
        onDevicesChanged: (devices) => {
          set((s) => {
            s.devices = devices;
            s.lastSyncAt = Date.now();
          });
        },
        onSnapshotWithdrawn: (deviceId) => {
          set((s) => {
            delete s.deviceSnapshots[deviceId];
          });
        },
        onDeviceSnapshot: (
          deviceId,
          snapshot,
          isOnline,
          generation,
          snapshotRevision,
          serverTime,
          lastConfirmedAt,
        ) => {
          console.info(
            "[CoordinationStore] onDeviceSnapshot:",
            deviceId,
            snapshot,
            isOnline,
          );
          set((s) => {
            s.deviceSnapshots[deviceId] = {
              snapshot,
              isOnline,
              generation,
              snapshotRevision,
              lastUpdatedAt: Date.now(),
              serverTime,
              lastConfirmedAt,
              receivedAtPerformance: performance.now(),
            };
          });
        },
        onError: (code, reason) => {
          set((s) => {
            s.error = `${code}: ${reason}`;
          });
        },
      },
      getRecoveryCredentials,
    );

    return {
      manager,
      isConnected: false,
      connectionState: "disconnected",
      devices: [],
      deviceSnapshots: {},
      controlledDeviceId: null,
      deviceId: null,
      lastSyncAt: null,
      error: null,

      loadState: () => {
        if (!loadStatePromise) {
          loadStatePromise = (async () => {
            try {
              await manager.loadState();
              set((s) => {
                s.deviceId = manager.getDeviceId();
              });
              if (manager.isConfigured() && manager.getDeviceId()) {
                try {
                  await manager.reconnect();
                } catch (err) {
                  set((s) => {
                    s.error = `Auto-reconnect failed: ${String(err)}`;
                  });
                }
              }
            } finally {
              loadStatePromise = null;
            }
          })();
        }
        return loadStatePromise;
      },

      saveConfig: async (config) => {
        await manager.saveConfig(config);
      },

      connect: async (creds, deviceName, platform, clientVersion) => {
        set((s) => {
          s.error = null;
        });
        await manager.connect(creds, deviceName, platform, clientVersion);
        set((s) => {
          s.deviceId = manager.getDeviceId();
          s.isConnected = true;
        });
      },

      disconnectCurrentDevice: async () => {
        if (manager.getDeviceId()) {
          try {
            await manager.revokeDevice(manager.getDeviceId()!);
          } catch (err) {
            console.warn("Failed to revoke device on server:", err);
          }
        }
        await manager.forgetCurrentDevice();
        set((s) => {
          s.isConnected = false;
          s.deviceId = null;
          s.devices = [];
          s.deviceSnapshots = {};
          s.controlledDeviceId = null;
        });
      },

      endSession: async () => {
        // Local sign-out must work offline and never revoke another device.
        await loadStatePromise?.catch(() => {});
        await manager.forgetCurrentDevice();
        set((s) => {
          s.isConnected = false;
          s.connectionState = "disconnected";
          s.deviceId = null;
          s.devices = [];
          s.deviceSnapshots = {};
          s.controlledDeviceId = null;
        });
      },

      deleteAccount: async () => {
        await manager.deleteAccount();
        set((s) => {
          s.isConnected = false;
          s.deviceId = null;
          s.devices = [];
          s.deviceSnapshots = {};
          s.controlledDeviceId = null;
        });
      },

      renameDevice: async (id, name) => {
        await manager.renameDevice(id, name);
      },

      revokeDevice: async (id) => {
        await manager.revokeDevice(id);
      },

      setError: (error) => {
        set((s) => {
          s.error = error;
        });
      },

      setControlledDevice: (id) => {
        set((s) => {
          s.controlledDeviceId = id;
        });
      },

      setLocalDeviceSnapshot: (snapshot, generation, snapshotRevision) => {
        const deviceId = manager.getDeviceId();
        if (!deviceId) return;
        const nowSeconds = Date.now() / 1000;
        set((s) => {
          s.deviceSnapshots[deviceId] = {
            snapshot,
            isOnline: s.isConnected,
            generation,
            snapshotRevision,
            lastUpdatedAt: Date.now(),
            serverTime: nowSeconds,
            lastConfirmedAt: nowSeconds,
            receivedAtPerformance: performance.now(),
          };
        });
      },

      clearLocalDeviceSnapshot: () => {
        const deviceId = manager.getDeviceId();
        if (!deviceId) return;
        set((s) => {
          if (deviceId in s.deviceSnapshots) delete s.deviceSnapshots[deviceId];
        });
      },
    };
  }),
);
