import { afterAll, describe, expect, test } from "bun:test";
import { cpSync, mkdtempSync, rmSync } from "node:fs";
import os from "node:os";
import path from "node:path";
import { iconProblem, readIcon } from "../src/providers/icon";
import {
  loadPlugins,
  PluginProvider,
  parseManifest,
} from "../src/providers/plugin";
import type { Provider } from "../src/providers/types";

const root = mkdtempSync(path.join(os.tmpdir(), "companion-plugins-"));
cpSync(path.join(import.meta.dir, "fixtures", "plugins"), root, {
  recursive: true,
});

const options = {
  callTimeoutMs: 1500,
  downloadTimeoutMs: 5000,
  serviceUrls: () => ({}),
  failureThreshold: 2,
  cooldownMs: 60_000,
  livenessTimeoutMs: 1000,
};
const loaded = await loadPlugins(root, new Set(["yt-dlp"]), options);
const fake = loaded.plugins.find((plugin) => plugin.id === "fake");
if (!fake) throw new Error("fake plugin did not load");

afterAll(() => {
  for (const plugin of loaded.plugins) plugin.dispose();
  rmSync(root, { recursive: true, force: true });
});

const signal = () => new AbortController().signal;

describe("plugin manifests", () => {
  test("loads valid plugins and reports broken ones", () => {
    expect(loaded.plugins.map((p) => p.id)).toEqual(["fake"]);
    expect(loaded.errors.map((e) => e.dir)).toEqual(["broken"]);
  });

  test("validates manifests", () => {
    expect(() => parseManifest({ id: "ok", command: [] })).toThrow();
    expect(() => parseManifest({ id: "UPPER", command: ["x"] })).toThrow();
    expect(
      parseManifest({ id: "ok", command: ["bun", "x.ts"] }).capabilities.search,
    ).toBe(false);
  });

  test("refuses ids that clash with built-ins", async () => {
    const again = await loadPlugins(root, new Set(["fake"]), options);
    expect(again.plugins).toHaveLength(0);
    expect(again.errors.some((e) => e.error.includes("duplicate"))).toBe(true);
  });
});

describe("mediaFrom", () => {
  const finder = (media: Provider | null) =>
    new PluginProvider(
      parseManifest({ id: "finder", command: ["x"], mediaFrom: "player" }),
      root,
      { ...options, provider: (id) => (id === "player" ? media : null) },
    );
  const player = (mediaFrom: string | null) =>
    ({
      id: "player",
      mediaFrom,
      info: () => ({ supportsInstantPreview: true }),
      preview: async (id: string) => ({ url: `https://example.com/${id}` }),
    }) as unknown as Provider;

  test("plays through the plugin it names", async () => {
    const provider = finder(player(null));
    expect(provider.info().supportsInstantPreview).toBe(true);
    expect(await provider.preview("abc", signal())).toEqual({
      url: "https://example.com/abc",
    });
  });

  test("plays nothing without it, and says why", async () => {
    // One that hands on itself counts as missing, so nothing can loop.
    for (const media of [null, player("finder")]) {
      const provider = finder(media);
      expect(provider.info().supportsInstantPreview).toBe(false);
      expect(provider.info().message).toContain("player");
      await expect(provider.preview("abc", signal())).rejects.toThrow("player");
    }
  });

  test("must name another plugin", () => {
    const manifest = { id: "a", command: ["x"] };
    expect(parseManifest(manifest).mediaFrom).toBeNull();
    expect(() => parseManifest({ ...manifest, mediaFrom: "a" })).toThrow();
    expect(() => parseManifest({ ...manifest, mediaFrom: "../b" })).toThrow();
  });
});

describe("plugin icons", () => {
  const bundled = path.join(import.meta.dir, "..", "plugins", "yt-dlp");
  const header = (width: number, height: number) => {
    const bytes = new Uint8Array(24);
    bytes.set([0x89, 0x50, 0x4e, 0x47, 0x0d, 0x0a, 0x1a, 0x0a]);
    const view = new DataView(bytes.buffer);
    view.setUint32(16, width);
    view.setUint32(20, height);
    return bytes;
  };

  test("takes square PNGs of a usable size only", () => {
    expect(iconProblem(header(256, 256))).toBeNull();
    expect(iconProblem(header(256, 128))).toContain("square");
    expect(iconProblem(header(64, 64))).toContain("pixels");
    expect(iconProblem(header(1024, 1024))).toContain("pixels");
    expect(iconProblem(new TextEncoder().encode("<svg/>"))).toContain("PNG");
    expect(iconProblem(new Uint8Array(300 * 1024))).toContain("256 KiB");
  });

  test("reads the bundled icon and stays inside the plugin", async () => {
    expect(iconProblem(await readIcon(bundled, "icon.png"))).toBeNull();
    await expect(
      readIcon(bundled, "../_template/icon.png"),
    ).rejects.toMatchObject({ code: "INVALID_INPUT" });
  });
});

describe("plugin isolation (each case on a fresh process)", () => {
  test("search returns valid items and drops malformed ones", async () => {
    const items = await fake.search("hello", {
      type: "track",
      limit: 5,
      signal: signal(),
    });
    expect(items).toHaveLength(1);
    expect(items[0]).toMatchObject({
      externalId: "one",
      title: "Result for hello",
      artist: "Tester",
    });
  });

  test("ignores garbage lines on stdout", async () => {
    const items = await fake.search("garbage", {
      type: "track",
      limit: 5,
      signal: signal(),
    });
    expect(items).toHaveLength(1);
  });

  test("a clean error reply is an upstream error, not a crash", async () => {
    await expect(
      fake.search("fail", { type: "track", limit: 5, signal: signal() }),
    ).rejects.toMatchObject({
      code: "UPSTREAM_ERROR",
    });
    expect(fake.info().status).not.toBe("unavailable");
  });

  test("local preview paths must stay inside the plugin directory", async () => {
    const location = await fake.preview("ok", signal());
    expect(
      "path" in location && location.path.endsWith("media/preview.bin"),
    ).toBe(true);
    await expect(fake.preview("escape", signal())).rejects.toThrow();
  });

  test("a crash rejects the call and the next call restarts the plugin", async () => {
    await expect(
      fake.search("crash", { type: "track", limit: 5, signal: signal() }),
    ).rejects.toMatchObject({
      code: "PROVIDER_UNAVAILABLE",
    });
    const items = await fake.search("again", {
      type: "track",
      limit: 5,
      signal: signal(),
    });
    expect(items[0].title).toBe("Result for again");
  });

  const pid = async () =>
    (await fake.search("pid", { type: "track", limit: 5, signal: signal() }))[0]
      .title;

  test("a slow call times out without restarting a plugin that answers", async () => {
    const before = await pid();
    await expect(
      fake.search("hang", { type: "track", limit: 5, signal: signal() }),
    ).rejects.toThrow(/timed out/);
    // Past the liveness check: the process answered it and kept running.
    await Bun.sleep(1200);
    expect(await pid()).toBe(before);
  }, 10_000);

  test("a plugin that stops answering is restarted", async () => {
    const before = await pid();
    await expect(
      fake.search("freeze", { type: "track", limit: 5, signal: signal() }),
    ).rejects.toThrow(/timed out/);
    await Bun.sleep(1500);
    expect(await pid()).not.toBe(before);
  }, 10_000);

  test("an exit that cuts off several calls is one failure", async () => {
    const search = (query: string) =>
      fake.search(query, { type: "track", limit: 5, signal: signal() });
    const cut = await Promise.allSettled([
      search("crash-later"),
      search("hang"),
      search("hang"),
    ]);
    expect(cut.every((result) => result.status === "rejected")).toBe(true);
    expect(fake.info().status).not.toBe("unavailable");
    expect((await search("again"))[0].title).toBe("Result for again");
  }, 10_000);

  test("hangs time out and repeated failures open the circuit", async () => {
    await expect(
      fake.search("hang", { type: "track", limit: 5, signal: signal() }),
    ).rejects.toThrow(/timed out/);
    await expect(
      fake.search("hang", { type: "track", limit: 5, signal: signal() }),
    ).rejects.toThrow();
    expect(fake.info().status).toBe("unavailable");
    await expect(
      fake.search("hello", { type: "track", limit: 5, signal: signal() }),
    ).rejects.toThrow(/cooling down/);
  }, 10_000);
});
