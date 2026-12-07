import { beforeEach, describe, expect, it, vi } from "vitest";
import { HistoryOutbox } from "@/coordination/outbox";
import { useCoordinationStore } from "@/coordination/store";
import { loadTokens } from "@/coordination/tokenStore";
import { AuthType } from "@/types/serverConfig";
import { useAppStore } from "./app.store";

const bridge = vi.hoisted(() => ({
  clearCredentials: vi.fn(async () => {}),
  login: vi.fn(async () => ({ success: true, authType: "token" })),
}));
vi.mock("@/native/bridge/facade", () => ({
  getNativeBridge: () => bridge,
  isNativeBridgeAvailable: () => true,
}));
vi.mock("@/lib/account-reset", () => ({
  markAccountReset: async () => {},
}));
vi.mock("@/utils/discordRpc", () => ({ discordRpc: {} }));

const invalidConfig = {
  serverUrl: "ftp://invalid.test",
  identityUrl: "https://music.test",
};
const outbox = new HistoryOutbox();

describe("account transitions with an invalid saved coordination URL", () => {
  beforeEach(async () => {
    vi.clearAllMocks();
    localStorage.setItem("coordination_config", JSON.stringify(invalidConfig));
    localStorage.setItem(
      "coordination_tokens",
      JSON.stringify({ deviceId: "local" }),
    );
    await outbox.clear();
    await outbox.enqueue({ operationId: "stale", kind: "clear" });
    useAppStore.setState((state) => {
      Object.assign(state.data, {
        isServerConfigured: true,
        url: "https://music.test",
        primaryUrl: "https://music.test",
        username: "old",
        password: "old-token",
        authType: AuthType.TOKEN,
      });
    });
  });

  it("rejects an invalid settings edit before persisting it", async () => {
    const { saveConfig } = useCoordinationStore.getState();
    const validConfig = { ...invalidConfig, serverUrl: "https://coord.test" };
    await saveConfig(validConfig);
    await expect(saveConfig(invalidConfig)).rejects.toThrow(
      "invalid server URL",
    );
    expect(
      JSON.parse(localStorage.getItem("coordination_config") ?? ""),
    ).toEqual(validConfig);
  });

  it("clears tokens, the outbox, and Subsonic credentials after loading the old settings", async () => {
    await useCoordinationStore.getState().loadState();
    await useAppStore.getState().actions.removeConfig();
    expect(bridge.clearCredentials).toHaveBeenCalledOnce();
    expect(useAppStore.getState().data.isServerConfigured).toBe(false);
    await expect(loadTokens()).resolves.toBeNull();
    await expect(outbox.getPending()).resolves.toEqual([]);
  });

  it("clears the old coordination session before starting native login", async () => {
    bridge.login.mockImplementationOnce(async () => {
      await expect(loadTokens()).resolves.toBeNull();
      await expect(outbox.getPending()).resolves.toEqual([]);
      return { success: true, authType: "token" };
    });
    await expect(
      useAppStore.getState().actions.saveConfig({
        url: "https://new.test",
        username: "new",
        password: "secret",
      }),
    ).resolves.toBe(true);
    expect(bridge.login).toHaveBeenCalledOnce();
    expect(useAppStore.getState().data.username).toBe("new");
  });
});
