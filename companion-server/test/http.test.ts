import { afterAll, describe, expect, test } from "bun:test";
import { mkdtempSync, rmSync, writeFileSync } from "node:fs";
import os from "node:os";
import path from "node:path";
import { extractToken, tokenMatches } from "../src/http/auth";
import { parseRange, serveFile } from "../src/http/range";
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
