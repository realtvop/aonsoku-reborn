import { afterAll, describe, expect, test } from "bun:test";
import {
  cpSync,
  existsSync,
  mkdirSync,
  mkdtempSync,
  rmSync,
  writeFileSync,
} from "node:fs";
import os from "node:os";
import path from "node:path";
import { createApp } from "../src/app";
import { createContext } from "../src/bootstrap";
import { loadConfig } from "../src/config";

const root = mkdtempSync(path.join(os.tmpdir(), "companion-api-"));
const dataDir = path.join(root, "data");
const musicDir = path.join(root, "music");
mkdirSync(path.join(dataDir, "plugins"), { recursive: true });
mkdirSync(path.join(dataDir, "workflows"), { recursive: true });
mkdirSync(path.join(musicDir, "Existing"), { recursive: true });
writeFileSync(path.join(musicDir, "Existing", "song.mp3"), "x");
cpSync(
  path.join(import.meta.dir, "fixtures", "plugins", "fake"),
  path.join(dataDir, "plugins", "fake"),
  {
    recursive: true,
  },
);
cpSync(
  path.join(import.meta.dir, "fixtures", "fake-download.yml"),
  path.join(dataDir, "workflows", "fake.yml"),
);

const config = loadConfig({
  DATA_DIR: dataDir,
  MUSIC_DIR: musicDir,
  COMPANION_TOKEN: "test-token",
  PYTHON_BIN: path.join(root, "no-python"),
  YTDLP_BIN: path.join(root, "no-yt-dlp"),
  PATH: process.env.PATH,
  HOME: process.env.HOME,
});
const ctx = await createContext(config, { background: false });
const app = createApp(ctx);

afterAll(() => {
  ctx.dispose();
  rmSync(root, { recursive: true, force: true });
});

// biome-ignore lint/suspicious/noExplicitAny: loosely typed JSON responses in tests
type Json = any;

const auth = { Authorization: "Bearer test-token" };
const call = (url: string, init: RequestInit = {}) =>
  app.fetch(new Request(`http://companion${url}`, init));
const json = (body: unknown) => ({
  method: "POST",
  headers: { ...auth, "Content-Type": "application/json" },
  body: JSON.stringify(body),
});

async function waitFor(runId: string, statuses: string[]) {
  for (let i = 0; i < 100; i++) {
    const run = (await (
      await call(`/v1/runs/${runId}`, { headers: auth })
    ).json()) as Json;
    if (statuses.includes(run.status)) return run;
    await Bun.sleep(50);
  }
  throw new Error(`run ${runId} did not reach ${statuses.join("/")}`);
}

describe("capabilities and auth", () => {
  test("capabilities are public but hide providers without a token", async () => {
    const open = (await (await call("/v1/capabilities")).json()) as Json;
    expect(open.auth).toMatchObject({ required: true, authenticated: false });
    expect(open.modules.coordination.enabled).toBe(false);
    expect(open.providers).toEqual([]);
    const authed = (await (
      await call("/v1/capabilities", { headers: auth })
    ).json()) as Json;
    expect(authed.auth.authenticated).toBe(true);
    expect(authed.providers.map((p: { id: string }) => p.id).sort()).toEqual([
      "fake",
      "yt-dlp",
    ]);
  });

  test("protected routes need a bearer header or ?token=", async () => {
    expect((await call("/v1/workflows")).status).toBe(401);
    expect((await call("/v1/workflows?token=wrong")).status).toBe(401);
    expect((await call("/v1/workflows?token=test-token")).status).toBe(200);
    const error = (await (await call("/v1/runs")).json()) as Json;
    expect(error.error.code).toBe("UNAUTHORIZED");
  });
});

describe("discovery", () => {
  test("fans out search and isolates provider errors", async () => {
    const body = (await (
      await call("/v1/discovery/search?q=hello&providers=fake,yt-dlp,nope", {
        headers: auth,
      })
    ).json()) as Json;
    expect(body.results).toHaveLength(1);
    expect(body.results[0]).toMatchObject({
      provider: "fake",
      externalId: "one",
      recommendedWorkflowId: "fake-download",
      downloadWorkflowIds: ["fake-download", "provider-download"],
    });
    const failing = body.providerErrors
      .map((e: { provider: string }) => e.provider)
      .sort();
    expect(failing).toEqual(["nope", "yt-dlp"]);
  });

  test("explore lists feeds in order, cached, with See all pages", async () => {
    const get = async (url: string) =>
      (await (await call(url, { headers: auth })).json()) as Json;
    const caps = await get("/v1/capabilities");
    const fake = caps.providers.find((p: Json) => p.id === "fake");
    // An invalid feed id in the manifest is dropped.
    expect(fake).toMatchObject({
      lookup: ["album", "artist"],
      feeds: ["charts", "x-picks"],
    });

    const explore = await get("/v1/discovery/explore");
    // Standard feeds first; empty sections are left out.
    expect(
      explore.sections.map((s: Json) => [s.feed, s.id, s.items.length]),
    ).toEqual([
      ["charts", "songs", 12],
      ["x-picks", "picks", 1],
    ]);
    const chart = explore.sections[0];
    expect(chart).toMatchObject({
      provider: "fake",
      layout: "chart",
      more: { provider: "fake", feed: "charts", cursor: "12" },
    });
    expect(chart.items[0]).toMatchObject({
      externalId: "chart-0",
      trackNumber: 1,
      artistId: null,
      downloadWorkflowIds: ["fake-download", "provider-download"],
    });
    // An album links its artist, and is not something to preview.
    expect(explore.sections[1].items[0]).toMatchObject({
      type: "album",
      artistId: "ar-1",
    });
    const again = await get("/v1/discovery/explore");
    expect(again.sections[0].title).toBe(chart.title);
    const fresh = await get("/v1/discovery/explore?refresh=1");
    expect(fresh.sections[0].title).not.toBe(chart.title);

    const page = await get("/v1/discovery/feeds/fake/charts?cursor=12&limit=5");
    expect(page).toMatchObject({
      provider: "fake",
      feed: "charts",
      nextCursor: "17",
    });
    expect(page.sections[0].items[0].externalId).toBe("chart-12");
    expect(page.sections[0].items).toHaveLength(5);

    const failed = await call("/v1/discovery/feeds/fake/x-picks?cursor=fail", {
      headers: auth,
    });
    expect(failed.status).toBeGreaterThanOrEqual(400);
    const unknown = await call("/v1/discovery/feeds/fake/new-releases", {
      headers: auth,
    });
    expect(unknown.status).toBe(404);
  });

  test("stations play page after page, never repeating a track", async () => {
    const list = (await (
      await call("/v1/discovery/stations", { headers: auth })
    ).json()) as Json;
    expect(list.stations).toHaveLength(1);
    expect(list.stations[0]).toMatchObject({
      provider: "fake",
      externalId: "st-1",
      type: "station",
      supportsInstantPreview: false,
      downloadWorkflowIds: [],
    });

    const next = async (body: Json) => {
      const response = await call("/v1/discovery/stations/next", json(body));
      return { status: response.status, body: (await response.json()) as Json };
    };
    const station = { provider: "fake", externalId: "st-1" };
    const first = await next({ station, limit: 3 });
    expect(first.status).toBe(200);
    expect(first.body.tracks.map((t: Json) => t.externalId)).toEqual([
      "s1-1",
      "s1-2",
      "s1-3",
    ]);
    // The plugin repeats a played track; the server drops it.
    const second = await next({
      station,
      sessionId: first.body.sessionId,
      history: [{ provider: "fake", externalId: "s1-1" }],
      limit: 3,
    });
    expect(second.body.sessionId).toBe(first.body.sessionId);
    expect(second.body.tracks.map((t: Json) => t.externalId)).toEqual([
      "s2-1",
      "s2-2",
      "s2-3",
    ]);
    // Another station starts its own session.
    const other = await next({
      station: { provider: "fake", externalId: "st-2" },
      sessionId: first.body.sessionId,
      limit: 1,
    });
    expect(other.body.sessionId).not.toBe(first.body.sessionId);

    expect((await next({})).status).toBe(400);
    expect(
      (await next({ discovery: { seeds: { artists: [], tracks: [] } } }))
        .status,
    ).toBe(400);
  });

  test("Discovery Station mixes seeds and follows feedback", async () => {
    const next = async (body: Json) =>
      (await (
        await call("/v1/discovery/stations/next", json(body))
      ).json()) as Json;
    const discovery = {
      seeds: { artists: [{ name: "Ann" }, { name: "Bob" }], tracks: [] },
    };
    const first = await next({
      discovery,
      // In the listener's library already.
      exclude: [{ title: "Ann song 2", artist: "Ann" }],
      limit: 4,
    });
    // Ann's song 2 is owned and her remaster is the same song as song 1.
    expect(first.tracks.map((t: Json) => t.externalId)).toEqual([
      "rec-Ann-1",
      "rec-Ann-3",
      "rec-Bob-1",
      "rec-Bob-2",
    ]);
    const second = await next({
      discovery,
      sessionId: first.sessionId,
      feedback: [{ provider: "fake", externalId: "rec-Bob-1", signal: "less" }],
      limit: 4,
    });
    // Less of Bob: his seed is gone, and Ann's tracks are all played.
    expect(second.tracks).toEqual([]);
  });

  test("item pages come from lookup", async () => {
    const response = await call("/v1/discovery/items/fake/album/al-1", {
      headers: auth,
    });
    const page = (await response.json()) as Json;
    expect(page.item).toMatchObject({
      provider: "fake",
      type: "album",
      title: "An Album",
      artistId: "ar-1",
      releaseDate: "2024-05-01",
      trackCount: 2,
      description: "Notes",
    });
    expect(page.sections[0]).toMatchObject({
      id: "tracks",
      feed: null,
      more: null,
    });
    expect(page.sections[0].items.map((t: Json) => t.trackNumber)).toEqual([
      1, 2,
    ]);
    const playlist = await call("/v1/discovery/items/fake/playlist/p-1", {
      headers: auth,
    });
    expect(playlist.status).toBe(404);
    const bad = await call("/v1/discovery/items/fake/song/x", {
      headers: auth,
    });
    expect(bad.status).toBe(400);
  });

  test("preview streams with Range support", async () => {
    const response = await call(
      "/v1/discovery/preview?provider=fake&externalId=x&token=test-token",
      {
        headers: { Range: "bytes=0-9" },
      },
    );
    expect(response.status).toBe(206);
    expect(response.headers.get("content-range")).toBe("bytes 0-9/2048");
  });
});

describe("workflow runs", () => {
  test("lists workflows with availability", async () => {
    const body = (await (
      await call("/v1/workflows", { headers: auth })
    ).json()) as Json;
    const fake = body.workflows.find(
      (w: { id: string }) => w.id === "fake-download",
    );
    expect(fake.available).toBe(true);
    expect(fake.inputs.title.required).toBe(true);
  });

  test("rejects invalid inputs", async () => {
    const response = await call(
      "/v1/workflows/fake-download/runs",
      json({ inputs: {} }),
    );
    expect(response.status).toBe(400);
    expect(((await response.json()) as Json).error.details.inputs.title).toBe(
      "required",
    );
  });

  test("runs the generic download with a registered provider and a source ID", async () => {
    const list = (await (
      await call("/v1/workflows", { headers: auth })
    ).json()) as Json;
    const generic = list.workflows.find(
      (workflow: { id: string }) => workflow.id === "provider-download",
    );
    expect(generic.inputs.provider.options).toEqual(["fake", "yt-dlp"]);

    const rejected = await call(
      "/v1/workflows/provider-download/runs",
      json({ inputs: { provider: "missing", external_id: "source-id" } }),
    );
    expect(rejected.status).toBe(400);

    const created = await call(
      "/v1/workflows/provider-download/runs",
      json({ inputs: { provider: "fake", external_id: "source-id" } }),
    );
    expect(created.status).toBe(202);
    const run = await waitFor(((await created.json()) as Json).id, [
      "awaiting_review",
      "failed",
    ]);
    expect(run.status).toBe("awaiting_review");
    expect(run.artifacts[0].source).toMatchObject({
      provider: "fake",
      externalId: "source-id",
    });
  });

  test("stages, previews, edits and commits an artifact", async () => {
    const created = await call(
      "/v1/workflows/fake-download/runs",
      json({ inputs: { title: "Hello" } }),
    );
    expect(created.status).toBe(202);
    const run = await waitFor(((await created.json()) as Json).id, [
      "awaiting_review",
      "failed",
    ]);
    expect(run.status).toBe("awaiting_review");
    expect(run.steps.map((s: { status: string }) => s.status)).toEqual([
      "succeeded",
      "skipped",
    ]);
    expect(run.expiresAt).not.toBeNull();
    const artifact = run.artifacts[0];
    expect(artifact.metadata).toMatchObject({
      title: "Hello",
      album: "Fixtures",
      trackNumber: 3,
    });

    const stream = await call(`${artifact.streamUrl}?token=test-token`, {
      headers: { Range: "bytes=4000-" },
    });
    expect(stream.status).toBe(206);
    expect(stream.headers.get("content-range")).toBe("bytes 4000-4095/4096");

    // Tag editing needs mutagen, which this environment intentionally lacks.
    const patch = await call(
      `/v1/runs/${run.id}/artifacts/${artifact.id}/metadata`,
      {
        method: "PATCH",
        headers: { ...auth, "Content-Type": "application/json" },
        body: JSON.stringify({ title: "Edited" }),
      },
    );
    expect(patch.status).toBe(503);

    const commit = await call(
      `/v1/runs/${run.id}/commit`,
      json({ artifactIds: [artifact.id], onDuplicate: "skip" }),
    );
    const result = (await commit.json()) as Json;
    expect(result.imported).toEqual([
      {
        artifactId: artifact.id,
        relativePath: "Tester/Fixtures/03 - Hello.mp3",
      },
    ]);
    expect(
      existsSync(path.join(musicDir, "Tester", "Fixtures", "03 - Hello.mp3")),
    ).toBe(true);
    const after = (await (
      await call(`/v1/runs/${run.id}`, { headers: auth })
    ).json()) as Json;
    expect(after.status).toBe("completed");

    const search = (await (
      await call("/v1/discovery/search?q=x&providers=fake", { headers: auth })
    ).json()) as Json;
    expect(search.results[0].inLibrary).toBe(true);
  });

  test("auto_import commits during the run and skips duplicates", async () => {
    const created = await call(
      "/v1/workflows/fake-download/runs",
      json({ inputs: { title: "Hello", auto_import: true } }),
    );
    const run = await waitFor(((await created.json()) as Json).id, [
      "completed",
      "awaiting_review",
      "failed",
    ]);
    // The same path already exists from the previous test, so it stays staged.
    expect(run.status).toBe("awaiting_review");
    expect(run.artifacts[0].inLibraryMatch).toEqual({
      relativePath: "Tester/Fixtures/03 - Hello.mp3",
    });
    const renamed = (await (
      await call(`/v1/runs/${run.id}/commit`, json({ onDuplicate: "rename" }))
    ).json()) as Json;
    expect(renamed.imported[0].relativePath).toBe(
      "Tester/Fixtures/03 - Hello (2).mp3",
    );
  });

  test("plugin files outside the work directory fail the step", async () => {
    const created = await call(
      "/v1/workflows/fake-download/runs",
      json({ inputs: { title: "x", mode: "escape" } }),
    );
    const run = await waitFor(((await created.json()) as Json).id, [
      "failed",
      "awaiting_review",
    ]);
    expect(run.status).toBe("failed");
    expect(run.error.stepId).toBe("fetch");
  });

  test("cancels, retries and deletes runs", async () => {
    const created = await call(
      "/v1/workflows/fake-download/runs",
      json({ inputs: { title: "x", mode: "slow" } }),
    );
    const { id } = (await created.json()) as Json;
    await waitFor(id, ["running"]);
    const cancelled = await call(`/v1/runs/${id}/cancel`, {
      method: "POST",
      headers: auth,
    });
    expect(cancelled.status).toBe(200);
    const run = await waitFor(id, ["cancelled"]);
    expect(run.steps[0].status).toBe("cancelled");
    expect(
      (await call(`/v1/runs/${id}/cancel`, { method: "POST", headers: auth }))
        .status,
    ).toBe(409);
    expect(
      (await call(`/v1/runs/${id}/retry`, { method: "POST", headers: auth }))
        .status,
    ).toBe(202);
    await call(`/v1/runs/${id}/cancel`, { method: "POST", headers: auth });
    const removed = await call(`/v1/runs/${id}`, {
      method: "DELETE",
      headers: auth,
    });
    expect(removed.status).toBe(204);
    expect((await call(`/v1/runs/${id}`, { headers: auth })).status).toBe(404);
    expect(existsSync(path.join(dataDir, "runs", id))).toBe(false);
  });

  test("lists runs newest first with a cursor", async () => {
    const page = (await (
      await call("/v1/runs?limit=2", { headers: auth })
    ).json()) as Json;
    expect(page.runs).toHaveLength(2);
    expect(page.runs[0].id > page.runs[1].id).toBe(true);
    const next = (await (
      await call(`/v1/runs?limit=2&cursor=${page.nextCursor}`, {
        headers: auth,
      })
    ).json()) as Json;
    expect(next.runs[0].id < page.runs[1].id).toBe(true);
  });

  test("expired runs lose their workspace", async () => {
    const created = await call(
      "/v1/workflows/fake-download/runs",
      json({ inputs: { title: "Expire" } }),
    );
    const run = await waitFor(((await created.json()) as Json).id, [
      "awaiting_review",
    ]);
    const removed = await ctx.runs.sweepExpired(
      new Date(Date.now() + 365 * 86400_000),
    );
    expect(removed).toBeGreaterThan(0);
    const after = (await (
      await call(`/v1/runs/${run.id}`, { headers: auth })
    ).json()) as Json;
    expect(after.status).toBe("expired");
    expect(existsSync(path.join(dataDir, "runs", run.id))).toBe(false);
  });
});

describe("library", () => {
  test("browses, moves and soft-deletes inside MUSIC_DIR only", async () => {
    const listing = (await (
      await call("/v1/library/files?path=Existing", { headers: auth })
    ).json()) as Json;
    expect(listing.entries.map((e: { name: string }) => e.name)).toEqual([
      "song.mp3",
    ]);
    expect(
      (await call("/v1/library/files?path=../data", { headers: auth })).status,
    ).toBe(400);

    const moved = await call(
      "/v1/library/files/move",
      json({ from: "Existing/song.mp3", to: "Moved/song.mp3" }),
    );
    expect(moved.status).toBe(200);
    const escaped = await call(
      "/v1/library/files/move",
      json({ from: "Moved/song.mp3", to: "../escaped.mp3" }),
    );
    expect(escaped.status).toBe(400);

    const deleted = await call("/v1/library/files?path=Moved/song.mp3", {
      method: "DELETE",
      headers: auth,
    });
    const body = (await deleted.json()) as Json;
    expect(body.trashedTo).toStartWith(".trash/");
    expect(existsSync(path.join(musicDir, body.trashedTo))).toBe(true);
    const hidden = (await (
      await call("/v1/library/files", { headers: auth })
    ).json()) as Json;
    expect(
      hidden.entries.some((e: { name: string }) => e.name === ".trash"),
    ).toBe(false);
  });
});
