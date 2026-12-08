import { afterAll, describe, expect, test } from "bun:test";
import { cpSync, mkdtempSync, rmSync } from "node:fs";
import os from "node:os";
import path from "node:path";
import { loadPlugins, parseManifest } from "../src/providers/plugin";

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
