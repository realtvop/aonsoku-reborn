import { afterAll, describe, expect, test } from "bun:test";
import {
  mkdirSync,
  mkdtempSync,
  rmSync,
  symlinkSync,
  writeFileSync,
} from "node:fs";
import os from "node:os";
import path from "node:path";
import { moveFileAtomic, uniquePath } from "../src/util/fs";
import { resolveWithin, sanitizeSegment } from "../src/util/paths";

const root = mkdtempSync(path.join(os.tmpdir(), "companion-paths-"));
const music = path.join(root, "music");
mkdirSync(path.join(music, "Artist"), { recursive: true });
writeFileSync(path.join(music, "Artist", "a.mp3"), "x");
mkdirSync(path.join(root, "outside"));
symlinkSync(path.join(root, "outside"), path.join(music, "link"));

afterAll(() => rmSync(root, { recursive: true, force: true }));

describe("resolveWithin", () => {
  test("accepts paths inside the root, existing or not", async () => {
    expect(await resolveWithin(music, "Artist/a.mp3")).toEndWith(
      "Artist/a.mp3",
    );
    expect(await resolveWithin(music, "Artist/New/b.mp3")).toEndWith(
      "Artist/New/b.mp3",
    );
    expect(await resolveWithin(music, "")).toEndWith("music");
  });

  test("rejects traversal, absolute paths, NUL and symlink escapes", async () => {
    await expect(resolveWithin(music, "../outside")).rejects.toThrow();
    await expect(
      resolveWithin(music, "Artist/../../outside"),
    ).rejects.toThrow();
    await expect(resolveWithin(music, "/etc/passwd")).rejects.toThrow();
    await expect(resolveWithin(music, "a\0b")).rejects.toThrow();
    await expect(resolveWithin(music, "link/file.mp3")).rejects.toThrow();
  });
});

describe("file names", () => {
  test("sanitizes unsafe characters", () => {
    expect(sanitizeSegment('AC/DC: "Back" <in> Black?')).toBe(
      "AC_DC_ _Back_ _in_ Black_",
    );
    expect(sanitizeSegment("..hidden")).toBe("_hidden");
    expect(sanitizeSegment("   ")).toBe("Unknown");
    expect(sanitizeSegment("trailing. ")).toBe("trailing");
  });

  test("finds a free name and moves atomically", async () => {
    const source = path.join(root, "src.bin");
    writeFileSync(source, "data");
    const target = path.join(music, "Artist", "a.mp3");
    const free = await uniquePath(target);
    expect(path.basename(free)).toBe("a (2).mp3");
    await moveFileAtomic(source, free);
    expect(await Bun.file(free).text()).toBe("data");
    expect(await Bun.file(source).exists()).toBe(false);
  });
});
