import { afterAll, beforeAll, expect, test } from "bun:test";
import { cpSync, mkdirSync, mkdtempSync, rmSync, writeFileSync } from "node:fs";
import os from "node:os";
import path from "node:path";
import { createApp } from "../src/app";
import { type Context, createContext } from "../src/bootstrap";
import { loadConfig } from "../src/config";

/** The library's own artist and album on a source, with a fake Navidrome. */

// biome-ignore lint/suspicious/noExplicitAny: loosely typed JSON in tests
type Json = any;

const root = mkdtempSync(path.join(os.tmpdir(), "companion-sources-"));
const dataDir = path.join(root, "data");
mkdirSync(path.join(dataDir, "plugins"), { recursive: true });
writeFileSync(
  path.join(dataDir, "plugin-state.json"),
  JSON.stringify({ disabled: ["ytmusic", "yt-dlp"] }),
);
cpSync(
  path.join(import.meta.dir, "fixtures", "plugins", "fake"),
  path.join(dataDir, "plugins", "fake"),
  { recursive: true },
);

const song = (id: string, extra: Json) => ({
  id,
  title: `曲${id}`,
  artist: "歌手",
  artists: [{ id: "nd-ar", name: "歌手" }],
  album: "专辑",
  albumId: "nd-al",
  duration: 180,
  ...extra,
});
const songs = [
  song("1", { track: 1, isrc: ["FAKE00000001"] }),
  song("9", { albumId: "nd-else", artists: [{ id: "nd-b", name: "B" }] }),
];
const server = Bun.serve({
  port: 0,
  hostname: "127.0.0.1",
  fetch(request) {
    const url = new URL(request.url);
    const offset = Number(url.searchParams.get("songOffset"));
    return Response.json({
      "subsonic-response": {
        status: "ok",
        searchResult3: { song: songs.slice(offset) },
      },
    });
  },
});

let ctx: Context;
let app: ReturnType<typeof createApp>;
beforeAll(async () => {
  const config = loadConfig({
    DATA_DIR: dataDir,
    COMPANION_TOKEN: "test-token",
    PATH: process.env.PATH,
    HOME: process.env.HOME,
  });
  config.navidrome = {
    url: `http://127.0.0.1:${server.port}`,
    username: "admin",
    password: "secret",
    scanDebounceMs: 1,
  };
  ctx = await createContext(config, { background: false });
  app = createApp(ctx);
  await ctx.library.refresh();
});
afterAll(async () => {
  await ctx.shutdown();
  server.stop(true);
  rmSync(root, { recursive: true, force: true });
});

const get = async (url: string) => {
  const response = await app.fetch(
    new Request(`http://companion/v1/discovery${url}`, {
      headers: { Authorization: "Bearer test-token" },
    }),
  );
  return (await response.json()) as Json;
};

test("a library artist opens the source's page of them", async () => {
  // Nothing is known before a page or the background asks.
  expect((await get("/items/fake/artist/ar-1")).item.libraryId).toBeNull();
  const { page } = await get("/library/artist/nd-ar");
  expect(page).toMatchObject({
    provider: "fake",
    item: { externalId: "ar-1", libraryId: "nd-ar" },
  });
  expect((await get("/items/fake/artist/ar-1")).item.libraryId).toBe("nd-ar");
});

test("an album tells its own songs from the missing ones", async () => {
  // One song under another name is not enough to know an album by.
  expect(await get("/library/album/nd-al")).toEqual({ page: null });
  songs.splice(
    0,
    1,
    song("1", { album: "An Album", track: 1, isrc: ["FAKE00000001"] }),
  );
  await ctx.library.refresh();
  const { page } = await get("/library/album/nd-al");
  expect(page.item).toMatchObject({
    externalId: "al-1",
    libraryId: "nd-al",
    librarySongCount: 1,
    trackCount: 2,
    inLibrary: false,
  });
  expect(
    page.sections[0].items.map((item: Json) => item.librarySongId),
  ).toEqual(["1", null]);
});

test("what no source knows has no page", async () => {
  expect(await get("/library/artist/nd-b")).toEqual({ page: null });
  expect(await get("/library/album/unknown")).toEqual({ page: null });
});
