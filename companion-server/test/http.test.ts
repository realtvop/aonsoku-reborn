import { afterAll, describe, expect, test } from "bun:test";
import { mkdtempSync, rmSync, writeFileSync } from "node:fs";
import os from "node:os";
import path from "node:path";
import { createApp } from "../src/app";
import { createContext } from "../src/bootstrap";
import { loadConfig } from "../src/config";
import { openDatabase } from "../src/db";
import { extractToken, tokenMatches } from "../src/http/auth";
import { parseRange, serveFile } from "../src/http/range";
import { AuthThrottle } from "../src/http/throttle";
import { redactText, redactUrl } from "../src/log";

describe("Range parsing", () => {
  test("handles start-end, open and suffix ranges", () => {
    expect(parseRange("bytes=0-99", 1000)).toEqual({ start: 0, end: 99 });
    expect(parseRange("bytes=900-", 1000)).toEqual({ start: 900, end: 999 });
    expect(parseRange("bytes=-100", 1000)).toEqual({ start: 900, end: 999 });
    expect(parseRange("bytes=500-5000", 1000)).toEqual({
      start: 500,
      end: 999,
    });
  });

  test("ignores malformed and multi ranges, flags unsatisfiable ones", () => {
    expect(parseRange(null, 10)).toBeNull();
    expect(parseRange("bytes=0-1,4-5", 10)).toBeNull();
    expect(parseRange("items=0-1", 10)).toBeNull();
    expect(parseRange("bytes=5-1", 10)).toBeNull();
    expect(parseRange("bytes=10-", 10)).toBe("unsatisfiable");
    expect(parseRange("bytes=-0", 10)).toBe("unsatisfiable");
  });

  const dir = mkdtempSync(path.join(os.tmpdir(), "companion-range-"));
  const file = path.join(dir, "a.bin");
  writeFileSync(file, "0123456789");
  afterAll(() => rmSync(dir, { recursive: true, force: true }));

  test("serves 206 with Content-Range and 416 past the end", async () => {
    const partial = await serveFile(
      new Request("http://x/", { headers: { Range: "bytes=2-4" } }),
      file,
      "audio/mpeg",
    );
    expect(partial.status).toBe(206);
    expect(partial.headers.get("content-range")).toBe("bytes 2-4/10");
    expect(await partial.text()).toBe("234");
    const whole = await serveFile(new Request("http://x/"), file, "audio/mpeg");
    expect(whole.status).toBe(200);
    expect(whole.headers.get("accept-ranges")).toBe("bytes");
    const past = await serveFile(
      new Request("http://x/", { headers: { Range: "bytes=20-" } }),
      file,
      "audio/mpeg",
    );
    expect(past.status).toBe(416);
  });
});

describe("tokens and redaction", () => {
  test("reads bearer header first, then ?token=", () => {
    expect(
      extractToken(
        new Request("http://x/?token=q", {
          headers: { Authorization: "Bearer h" },
        }),
      ),
    ).toBe("h");
    expect(extractToken(new Request("http://x/a?token=q"))).toBe("q");
    expect(extractToken(new Request("http://x/a"))).toBeNull();
  });

  test("compares tokens exactly", () => {
    expect(tokenMatches("abc", ["xyz", "abc"])).toBe(true);
    expect(tokenMatches("ab", ["abc"])).toBe(false);
    expect(tokenMatches("", [""])).toBe(false);
  });

  test("redacts secrets from URLs and text", () => {
    expect(redactUrl("/v1/runs/x/events?token=abc&x=1")).toBe(
      "/v1/runs/x/events?token=REDACTED&x=1",
    );
    expect(redactUrl("/rest/ping?u=me&t=hash&s=salt")).toBe(
      "/rest/ping?u=me&t=REDACTED&s=REDACTED",
    );
    expect(
      redactText("GET /a?token=abc failed; Authorization: Bearer xyz"),
    ).toBe("GET /a?token=REDACTED failed; Authorization: Bearer REDACTED");
  });
});

describe("token throttling", () => {
  test("blocks an address after repeated wrong tokens, with growing delays", () => {
    let now = 1_000_000;
    const throttle = new AuthThrottle(3, 60_000, () => now);
    for (let i = 0; i < 3; i++) throttle.fail("1.2.3.4");
    expect(() => throttle.check("1.2.3.4")).not.toThrow();
    throttle.fail("1.2.3.4");
    expect(() => throttle.check("1.2.3.4")).toThrow(/try again in 1 s/);
    // Another address is not affected.
    expect(() => throttle.check("5.6.7.8")).not.toThrow();
    now += 1001;
    throttle.fail("1.2.3.4");
    expect(() => throttle.check("1.2.3.4")).toThrow(/try again in 2 s/);
    throttle.succeed("1.2.3.4");
    expect(() => throttle.check("1.2.3.4")).not.toThrow();
  });

  test("a blocked address cannot use capabilities to test tokens", async () => {
    const root = mkdtempSync(path.join(os.tmpdir(), "companion-throttle-"));
    const ctx = await createContext(
      loadConfig({
        DATA_DIR: root,
        COMPANION_TOKEN: "right-token",
        PATH: process.env.PATH,
      }),
      { background: false },
    );
    const app = createApp(ctx);
    try {
      const ask = (token: string) =>
        app.fetch(
          new Request("http://companion/v1/capabilities", {
            headers: { Authorization: `Bearer ${token}` },
          }),
        );
      for (let i = 0; i < 10; i++) {
        const body = (await (await ask("guess")).json()) as {
          auth: { authenticated: boolean };
        };
        expect(body.auth.authenticated).toBe(false);
      }
      expect((await ask("guess")).status).toBe(200);
      const blocked = await ask("right-token");
      expect(blocked.status).toBe(429);
      expect(blocked.headers.get("retry-after")).toBe("1");
      // Without credentials the public answer still works.
      expect(
        (await app.fetch(new Request("http://companion/v1/capabilities")))
          .status,
      ).toBe(200);
    } finally {
      ctx.dispose();
      rmSync(root, { recursive: true, force: true });
    }
  });
});

describe("request limits and shutdown", () => {
  test("refuses oversized bodies with the error envelope", async () => {
    const root = mkdtempSync(path.join(os.tmpdir(), "companion-limits-"));
    const ctx = await createContext(
      loadConfig({
        DATA_DIR: root,
        COMPANION_TOKEN: "t",
        PATH: process.env.PATH,
      }),
      { background: false },
    );
    const app = createApp(ctx);
    try {
      const response = await app.fetch(
        new Request("http://companion/v1/workflows/x/runs", {
          method: "POST",
          headers: {
            Authorization: "Bearer t",
            "Content-Type": "application/json",
          },
          body: JSON.stringify({
            inputs: { big: "x".repeat(2 * 1024 * 1024) },
          }),
        }),
      );
      expect(response.status).toBe(413);
      expect(
        ((await response.json()) as { error: { code: string } }).error.code,
      ).toBe("PAYLOAD_TOO_LARGE");
      // After shutdown starts, new runs are refused rather than lost.
      await ctx.runs.close(100);
      await expect(ctx.runs.trigger("yt-dlp-standard", {})).rejects.toThrow(
        /shutting down/,
      );
    } finally {
      ctx.dispose();
      rmSync(root, { recursive: true, force: true });
    }
  });

  test("migrations are versioned and can run again", () => {
    const root = mkdtempSync(path.join(os.tmpdir(), "companion-db-"));
    try {
      const first = openDatabase(root);
      const version = (
        first.query("PRAGMA user_version").get() as { user_version: number }
      ).user_version;
      first.close();
      const second = openDatabase(root);
      expect(
        (second.query("PRAGMA user_version").get() as { user_version: number })
          .user_version,
      ).toBe(version);
      expect(version).toBeGreaterThan(0);
      second.close();
    } finally {
      rmSync(root, { recursive: true, force: true });
    }
  });
});
