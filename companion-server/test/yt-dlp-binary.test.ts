import { afterAll, describe, expect, test } from "bun:test";
import { mkdtempSync, readFileSync, rmSync, statSync } from "node:fs";
import os from "node:os";
import path from "node:path";
import { deflateRawSync } from "node:zlib";
import {
  assetFor,
  checksumFor,
  compareVersions,
  tagFromLocation,
  unzip,
} from "../plugins/yt-dlp/src/binary";

const root = mkdtempSync(path.join(os.tmpdir(), "companion-yt-dlp-"));
afterAll(() => rmSync(root, { recursive: true, force: true }));

/** A zip with Unix modes; `deflate` stores an entry compressed. */
function zip(
  entries: { name: string; data?: string; mode?: number; deflate?: boolean }[],
) {
  const encoder = new TextEncoder();
  const parts: Uint8Array[] = [];
  const centrals: Uint8Array[] = [];
  let offset = 0;
  for (const entry of entries) {
    const name = encoder.encode(entry.name);
    const raw = encoder.encode(entry.data ?? "");
    const data = entry.deflate ? deflateRawSync(raw) : raw;
    const local = new Uint8Array(30 + name.length + data.length);
    const lv = new DataView(local.buffer);
    lv.setUint32(0, 0x04034b50, true);
    lv.setUint16(8, entry.deflate ? 8 : 0, true);
    lv.setUint32(18, data.length, true);
    lv.setUint32(22, raw.length, true);
    lv.setUint16(26, name.length, true);
    local.set(name, 30);
    local.set(data, 30 + name.length);
    const central = new Uint8Array(46 + name.length);
    const cv = new DataView(central.buffer);
    cv.setUint32(0, 0x02014b50, true);
    cv.setUint16(4, (3 << 8) | 20, true);
    cv.setUint16(10, entry.deflate ? 8 : 0, true);
    cv.setUint32(20, data.length, true);
    cv.setUint32(24, raw.length, true);
    cv.setUint16(28, name.length, true);
    cv.setUint32(38, ((entry.mode ?? 0o100644) << 16) >>> 0, true);
    cv.setUint32(42, offset, true);
    central.set(name, 46);
    parts.push(local);
    centrals.push(central);
    offset += local.length;
  }
  const end = new Uint8Array(22);
  const ev = new DataView(end.buffer);
  ev.setUint32(0, 0x06054b50, true);
  ev.setUint16(8, entries.length, true);
  ev.setUint16(10, entries.length, true);
  ev.setUint32(
    12,
    centrals.reduce((size, central) => size + central.length, 0),
    true,
  );
  ev.setUint32(16, offset, true);
  return new Uint8Array(Bun.concatArrayBuffers([...parts, ...centrals, end]));
}

describe("managed yt-dlp", () => {
  test("each platform gets its one-folder release build", () => {
    expect(assetFor("darwin", "arm64")?.name).toBe("yt-dlp_macos.zip");
    expect(assetFor("darwin", "x64")?.executable).toBe("yt-dlp_macos");
    expect(assetFor("linux", "x64")).toEqual({
      name: "yt-dlp_linux.zip",
      executable: "yt-dlp_linux",
    });
    expect(assetFor("linux", "arm64")?.name).toBe("yt-dlp_linux_aarch64.zip");
    expect(assetFor("linux", "arm")?.name).toBe("yt-dlp_linux_armv7l.zip");
    expect(assetFor("linux", "x64", true)?.name).toBe("yt-dlp_musllinux.zip");
    expect(assetFor("linux", "arm64", true)?.executable).toBe(
      "yt-dlp_musllinux_aarch64",
    );
    expect(assetFor("win32", "x64")).toEqual({
      name: "yt-dlp_win.zip",
      executable: "yt-dlp.exe",
    });
    expect(assetFor("win32", "arm64")?.executable).toBe("yt-dlp_arm64.exe");
    expect(assetFor("win32", "ia32")?.name).toBe("yt-dlp_win_x86.zip");
    expect(assetFor("linux", "riscv64")).toBeNull();
    expect(assetFor("freebsd", "x64")).toBeNull();
  });

  test("versions, release redirects and checksums", () => {
    expect(compareVersions("2026.12.06", "2026.11.23")).toBe(1);
    expect(compareVersions("2026.12.07.232651", "2026.12.07")).toBe(1);
    expect(compareVersions("2026.12.06", "2026.12.06")).toBe(0);
    expect(
      tagFromLocation(
        "https://github.com/yt-dlp/yt-dlp-nightly-builds/releases/tag/2026.12.07.232651",
      ),
    ).toBe("2026.12.07.232651");
    expect(tagFromLocation("https://github.com/yt-dlp/yt-dlp/releases")).toBe(
      null,
    );
    expect(
      tagFromLocation("https://github.com/x/y/releases/tag/..%2F..%2Fetc"),
    ).toBe(null);
    const sums = `${"a".repeat(64)}  yt-dlp_linux\n${"B".repeat(64)}  yt-dlp_linux.zip\n`;
    expect(checksumFor(sums, "yt-dlp_linux.zip")).toBe("b".repeat(64));
    expect(checksumFor(sums, "yt-dlp_macos.zip")).toBe(null);
  });

  test("unpacks files with their modes and lists the top level", async () => {
    const destination = path.join(root, "ok");
    const top = await unzip(
      zip([
        { name: "yt-dlp_linux", data: "#!/bin/sh\n", mode: 0o100755 },
        { name: "_internal/", mode: 0o040755 },
        { name: "_internal/lib.txt", data: "x".repeat(500), deflate: true },
      ]),
      destination,
    );
    expect(top.sort()).toEqual(["_internal", "yt-dlp_linux"]);
    expect(
      statSync(path.join(destination, "yt-dlp_linux")).mode & 0o111,
    ).not.toBe(0);
    expect(
      readFileSync(path.join(destination, "_internal", "lib.txt"), "utf8"),
    ).toBe("x".repeat(500));
  });

  test("refuses names and entries that could escape the folder", async () => {
    for (const entry of [
      { name: "../escape" },
      { name: "/etc/passwd" },
      { name: "a\\..\\b" },
      { name: "C:/x" },
      { name: "link", data: "/etc", mode: 0o120777 },
    ]) {
      await expect(
        unzip(zip([entry]), path.join(root, "bad")),
      ).rejects.toThrow();
    }
    await expect(
      unzip(new Uint8Array(100), path.join(root, "none")),
    ).rejects.toThrow("Not a zip archive");
  });
});
