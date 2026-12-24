import { afterAll, beforeAll, describe, expect, test } from "bun:test";
import { cpSync, mkdirSync, mkdtempSync, readdirSync, rmSync } from "node:fs";
import os from "node:os";
import path from "node:path";
import { createApp } from "../src/app";
import { type Context, createContext } from "../src/bootstrap";
import { loadConfig } from "../src/config";

/** Add to library, from a request to the library song, with a fake Navidrome. */

// biome-ignore lint/suspicious/noExplicitAny: loosely typed JSON in tests
type Json = any;

const root = mkdtempSync(path.join(os.tmpdir(), "companion-acquire-"));
const dataDir = path.join(root, "data");
const musicDir = path.join(root, "music");
mkdirSync(path.join(dataDir, "plugins"), { recursive: true });
mkdirSync(path.join(dataDir, "workflows"), { recursive: true });
mkdirSync(musicDir, { recursive: true });
const fixtures = path.join(import.meta.dir, "fixtures");
cpSync(
  path.join(fixtures, "plugins", "fake"),
  path.join(dataDir, "plugins", "fake"),
  { recursive: true },
);
cpSync(
  path.join(fixtures, "fake-download.yml"),
  path.join(dataDir, "workflows", "fake.yml"),
);

const navidrome = { songs: [] as Json[], down: false, scans: 0 };
const server = Bun.serve({
  port: 0,
  hostname: "127.0.0.1",
  fetch(request) {
    const url = new URL(request.url);
    if (navidrome.down) return new Response("down", { status: 502 });
    const ok = (body: Json) =>
      Response.json({ "subsonic-response": { status: "ok", ...body } });
    switch (url.pathname) {
      case "/rest/startScan":
        navidrome.scans++;
        return ok({});
      case "/rest/getScanStatus":
        return ok({ scanStatus: { scanning: false, lastScan: "one" } });
      case "/rest/search3": {
        const query = url.searchParams.get("query") ?? "";
        const offset = Number(url.searchParams.get("songOffset"));
        const count = Number(url.searchParams.get("songCount"));
        const found = navidrome.songs.filter(
          (song) => query === '""' || song.title === query,
        );
        return ok({
          searchResult3: { song: found.slice(offset, offset + count) },
        });
      }
    }
    return new Response("not found", { status: 404 });
  },
});

const auth = { Authorization: "Bearer test-token" };
let ctx: Context;
let app: ReturnType<typeof createApp>;

async function open() {
  const config = loadConfig({
    DATA_DIR: dataDir,
    MUSIC_DIR: musicDir,
    COMPANION_TOKEN: "test-token",
    PYTHON_BIN: path.join(root, "no-python"),
    YTDLP_BIN: path.join(root, "no-yt-dlp"),
    PATH: process.env.PATH,
    HOME: process.env.HOME,
  });
  config.navidrome = {
    url: `http://127.0.0.1:${server.port}`,
    username: "admin",
    password: "secret",
    scanDebounceMs: 1,
  };
  ctx = await createContext(config, {
    background: false,
    acquisitions: { tickMs: 10, lookupMs: 10, indexTimeoutMs: 300 },
  });
  app = createApp(ctx);
}

beforeAll(open);
afterAll(async () => {
  await ctx.shutdown();
  server.stop(true);
  rmSync(root, { recursive: true, force: true });
});

const send = async (method: string, url: string, body?: Json) => {
  const response = await app.fetch(
    new Request(`http://companion/v1${url}`, {
      method,
      headers: { ...auth, "Content-Type": "application/json" },
      body: body === undefined ? undefined : JSON.stringify(body),
    }),
  );
  return { status: response.status, body: (await response.json()) as Json };
};
/** Searches, so the server knows the item; the title is "Result for <q>". */
const find = async (q: string) =>
  (await send("GET", `/discovery/search?q=${q}&providers=fake`)).body
    .results[0];
const add = (extra: Json = {}) =>
  send("POST", "/acquisitions", {
    provider: "fake",
    externalId: "one",
    type: "track",
    ...extra,
  });

async function until(id: string, states: string[]) {
  let last: Json;
  for (let i = 0; i < 300; i++) {
    last = (await send("GET", `/acquisitions/${id}`)).body;
    if (states.includes(last.state)) return last;
    await Bun.sleep(10);
  }
  throw new Error(`${id} is ${last?.state}, not ${states.join("/")}`);
}

describe("add to library", () => {
  test("downloads once, imports and names the library song", async () => {
    const item = await find("hello");
    expect(item).toMatchObject({ inLibrary: false, librarySongId: null });

    const [first, second] = await Promise.all([add(), add()]);
    expect(first.status).toBe(202);
    expect(second.body.id).toBe(first.body.id);
    const { id } = first.body;

    const waiting = await until(id, ["indexing"]);
    expect(waiting.librarySongIds).toEqual([]);
    navidrome.songs.push({
      id: "nd-1",
      title: "Result for hello",
      artist: "Tester",
      album: "Fixtures",
      duration: 3,
    });
    const ready = await until(id, ["ready"]);
    expect(ready).toMatchObject({ librarySongIds: ["nd-1"], error: null });
    expect(navidrome.scans).toBeGreaterThan(0);
    expect((await send("GET", "/runs")).body.runs).toHaveLength(1);
    expect(readdirSync(path.join(musicDir, "Tester", "Fixtures"))).toHaveLength(
      1,
    );

    expect(await find("hello")).toMatchObject({
      inLibrary: true,
      librarySongId: "nd-1",
    });
    // Asking again changes nothing.
    expect((await add()).body).toMatchObject({ id, state: "ready" });
  });

  test("a timeout keeps the file, and a retry only looks again", async () => {
    await find("late");
    navidrome.down = true;
    const { body } = await add({
      externalId: "late",
      fallback: { title: "Late", artist: "Tester" },
    });
    const failed = await until(body.id, ["failed"]);
    expect(failed.error.code).toBe("INDEX_TIMEOUT");
    const runs = (await send("GET", "/runs")).body.runs.length;

    navidrome.down = false;
    navidrome.songs.push({ id: "nd-2", title: "Late", artist: "Tester" });
    await send("POST", `/acquisitions/${body.id}/retry`);
    expect((await until(body.id, ["ready"])).librarySongIds).toEqual(["nd-2"]);
    expect((await send("GET", "/runs")).body.runs).toHaveLength(runs);
  });

  test("a stopped server continues, and a cancel stays cancelled", async () => {
    const { body } = await add({
      externalId: "slow",
      fallback: { title: "so slow", artist: "Tester" },
    });
    await until(body.id, ["downloading"]);
    await ctx.shutdown();
    await open();
    await ctx.acquisitions.resume();
    const resumed = await until(body.id, ["downloading"]);
    expect(resumed.runId).toBe(body.runId);

    const cancelled = await send("DELETE", `/acquisitions/${body.id}`);
    expect(cancelled.body.state).toBe("cancelled");
    await Bun.sleep(50);
    expect((await until(body.id, ["cancelled"])).error).toBeNull();
  });

  test("downloads nothing the library has", async () => {
    navidrome.songs.push({
      id: "nd-3",
      title: "Owned",
      artist: "Tester",
      duration: 100,
    });
    await ctx.library.refresh();
    const { body } = await add({
      externalId: "owned",
      fallback: { title: "Owned", artist: "Tester", durationSec: 101 },
    });
    expect(body).toMatchObject({
      state: "ready",
      runId: null,
      librarySongIds: ["nd-3"],
    });
  });

  test("a deleted song is no longer in the library", async () => {
    // The fixture names every download "one", so two songs are it.
    navidrome.songs = navidrome.songs.filter(({ id }) => id === "nd-3");
    await ctx.library.refresh();
    // The file is still there: Navidrome only does not show it now.
    expect(await find("hello")).toMatchObject({
      inLibrary: true,
      librarySongId: null,
    });
    rmSync(path.join(musicDir, "Tester"), { recursive: true });
    expect(await find("hello")).toMatchObject({ inLibrary: false });
    const { acquisitions } = (await send("GET", "/acquisitions")).body;
    expect(acquisitions.map((item: Json) => item.externalId)).not.toContain(
      "one",
    );
    // And it can be added again.
    const again = await add();
    expect(again.body.state).not.toBe("ready");
    await send("DELETE", `/acquisitions/${again.body.id}`);
  });

  test("an album is in the library while all its songs are", async () => {
    // The fixture's album has "Track 1" and "Track 2".
    const page = async () =>
      (await send("GET", "/discovery/items/fake/album/al-1")).body.item;
    const song = (n: number) => ({
      id: `al-${n}`,
      title: `Track ${n}`,
      artist: "Tester",
      album: "Another name",
      duration: 180,
    });
    navidrome.songs.push(song(1));
    await ctx.library.refresh();
    expect(await page()).toMatchObject({ inLibrary: false });
    navidrome.songs.push(song(2));
    await ctx.library.refresh();
    expect(await page()).toMatchObject({
      inLibrary: true,
      librarySongId: null,
    });
    navidrome.songs.pop();
    await ctx.library.refresh();
    expect(await page()).toMatchObject({ inLibrary: false });
  });

  test("a playlist that got a new song can be added again", async () => {
    const { body } = await add({
      externalId: "mix",
      type: "playlist",
      fallback: { title: "Mix", artist: "Tester" },
    });
    await until(body.id, ["indexing"]);
    navidrome.songs.push({
      id: "nd-4",
      title: "Mix",
      artist: "Tester",
      duration: 3,
    });
    await until(body.id, ["ready"]);
    const holds = () => ctx.acquisitions.holds("fake", "mix", "playlist");
    expect(holds()).toBe(true);

    const old = { ...(await find("mix")), externalId: "one" };
    const list = { ...old, externalId: "mix", type: "playlist" };
    await Bun.sleep(2);
    ctx.items.rememberTracks("fake", list, [old]);
    expect(holds()).toBe(true);
    ctx.items.rememberTracks("fake", list, [
      old,
      { ...old, externalId: "new", title: "New" },
    ]);
    expect(holds()).toBe(false);
  });

  test("without a Navidrome account a client names the songs", async () => {
    const { navidrome: account } = ctx.config;
    ctx.config.navidrome = null;
    try {
      const { body } = await add({
        externalId: "own",
        fallback: { title: "Own", artist: "Tester" },
      });
      const imported = await until(body.id, ["ready", "failed"]);
      expect(imported).toMatchObject({
        state: "ready",
        librarySongIds: [],
        pendingTitles: ["Own"],
      });
      const offer = (songs: Json[]) =>
        send("POST", `/acquisitions/${body.id}/songs`, { songs });
      const own = { id: "nd-5", title: "Own", artist: "Tester" };
      const other = { id: "nd-6", title: "Own", artist: "Someone" };
      expect((await offer([other])).body.pendingTitles).toEqual(["Own"]);
      expect((await offer([other, own])).body).toMatchObject({
        librarySongIds: ["nd-5"],
        pendingTitles: [],
      });
      // The answer serves every device, while the file is there.
      expect((await add({ externalId: "own" })).body.librarySongIds).toEqual([
        "nd-5",
      ]);
      expect((await offer(null as Json)).status).toBe(400);
    } finally {
      ctx.config.navidrome = account;
    }
  });

  test("refuses what it cannot name", async () => {
    expect((await add({ externalId: "unknown" })).status).toBe(404);
    expect((await add({ provider: "nope" })).status).toBe(404);
    expect((await add({ type: "artist" })).status).toBe(400);
  });
});

describe("library index", () => {
  test("reads every song and drops the ones that are gone", async () => {
    navidrome.songs = Array.from({ length: 501 }, (_, i) => ({
      id: `s${i}`,
      title: `Song ${i}`,
      artist: "Someone",
      album: i % 2 ? "Odd" : "Even",
      duration: 200,
      isrc: i === 7 ? ["USABC1234567"] : [],
    }));
    await ctx.library.refresh();
    const song = { title: "song 500", artist: "SOMEONE", durationSec: 201 };
    expect(ctx.library.match(song)).toBe("s500");
    expect(ctx.library.match({ ...song, durationSec: 210 })).toBeNull();
    expect(ctx.library.match({ ...song, durationSec: null })).toBeNull();
    expect(
      ctx.library.match({
        title: "Another name",
        artist: null,
        durationSec: null,
        isrc: "US-ABC-12-34567",
      }),
    ).toBe("s7");
    expect(ctx.library.has("nd-1")).toBe(false);
    const album = { title: "ODD", artist: "Someone", trackCount: 250 };
    expect(ctx.library.hasAlbum(album)).toBe(true);
    expect(ctx.library.hasAlbum({ ...album, trackCount: 251 })).toBe(false);
    expect(ctx.library.hasAlbum({ ...album, trackCount: null })).toBe(false);
    expect(ctx.library.hasAlbum({ ...album, artist: "Other" })).toBe(false);
  });
});
