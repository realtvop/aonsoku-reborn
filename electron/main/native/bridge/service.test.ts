import { beforeEach, describe, expect, it, vi } from "vitest";
import { subsonicFetch } from "./http-agent";
import { DesktopNativeBridgeService } from "./service";

vi.mock("./http-agent", () => ({ subsonicFetch: vi.fn() }));
vi.mock("../../core/store", () => ({
  AonsokuStore: class {
    private values = new Map<string, unknown>();

    get(key: string) {
      return this.values.get(key);
    }

    set(key: string, value: unknown) {
      this.values.set(key, value);
    }

    delete(key: string) {
      this.values.delete(key);
    }
  },
}));
vi.mock("electron", () => ({
  safeStorage: { isEncryptionAvailable: () => false },
}));

const fetchMock = vi.mocked(subsonicFetch);
const login = {
  url: "https://music.test",
  username: "alice",
  password: "secret",
};
const ping = { ...login, authType: "password" as const };

function replyWith(body: string) {
  fetchMock.mockImplementation(
    async () =>
      new Response(body, {
        headers: { "content-type": "text/plain" },
      }),
  );
}

describe("DesktopNativeBridgeService Subsonic responses", () => {
  let bridge: DesktopNativeBridgeService;
  beforeEach(() => {
    fetchMock.mockReset();
    bridge = new DesktopNativeBridgeService();
  });

  it.each([
    '<subsonic-response version="1.16.0"/>',
    '<subsonic-response status="ok">',
    '<subsonic-response status="ok"><playlist/></subsonic-response>',
    '{"subsonic-response":{"version":"1.16.0"}}',
  ])(
    "refuses to store credentials for an invalid ping response %s",
    async (body) => {
      replyWith(body);
      await expect(bridge.ping(ping)).resolves.toEqual({
        reachable: false,
        error: "server_error",
      });
      await expect(bridge.login(login)).resolves.toMatchObject({
        success: false,
      });
      expect(bridge.getCredentials()).toBeNull();
    },
  );

  it("accepts empty XML for ping and rejects it for a data endpoint", async () => {
    replyWith('<subsonic-response status="ok" version="1.16.1"/>');
    await expect(bridge.login(login)).resolves.toMatchObject({
      success: true,
      protocolVersion: "1.16.1",
    });
    await expect(bridge.request({ path: "/getPlaylist.view" })).rejects.toThrow(
      "parse_error",
    );
  });

  it("reports the authentication error from a failed XML response", async () => {
    replyWith(
      '<subsonic-response status="failed"><error code="40" message="Bad login"/></subsonic-response>',
    );
    await expect(bridge.ping(ping)).resolves.toEqual({
      reachable: false,
      error: "auth_failed",
    });
  });
});
