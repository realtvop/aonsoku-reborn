import { afterAll, describe, expect, test } from "bun:test";
import {
  cpSync,
  existsSync,
  mkdirSync,
  mkdtempSync,
  readFileSync,
  realpathSync,
  rmSync,
  writeFileSync,
} from "node:fs";
import os from "node:os";
import path from "node:path";
import { createApp } from "../src/app";
import { createContext } from "../src/bootstrap";
import { loadConfig } from "../src/config";

/**
 * The API contract the clients decode. These responses are the fixtures of
 * `@aonsoku/core/companion-shared` (packages/core/src/companion/fixtures),
 * whose tests decode them with the shared schemas. Here each live response
 * must keep the fixture's shape, so a server change that breaks the clients
 * fails this test. After a deliberate API change, rewrite the fixtures with
 * `UPDATE_CONTRACT_FIXTURES=1 bun test test/contract.test.ts`, format them
 * with `npx biome check --write packages/core/src/companion/fixtures` and
 * update the schemas in the core.
 */

// biome-ignore lint/suspicious/noExplicitAny: loosely typed JSON in tests
type Json = any;

const fixturesDir = path.join(
  import.meta.dir,
  "..",
  "..",
  "packages",
  "core",
  "src",
  "companion",
  "fixtures",
);
const update = process.env.UPDATE_CONTRACT_FIXTURES === "1";

const root = mkdtempSync(path.join(os.tmpdir(), "companion-contract-"));
const dataDir = path.join(root, "data");
const musicDir = path.join(root, "music");
mkdirSync(path.join(dataDir, "plugins"), { recursive: true });
mkdirSync(path.join(dataDir, "workflows"), { recursive: true });
// The plugin that asks a real service stays off: tests use no network.
writeFileSync(
  path.join(dataDir, "plugin-state.json"),
  JSON.stringify({ disabled: ["ytmusic"] }),
);
mkdirSync(path.join(musicDir, "Tester", "Album"), { recursive: true });
writeFileSync(path.join(musicDir, "Tester", "Album", "Song.mp3"), "x");
cpSync(
  path.join(import.meta.dir, "fixtures", "plugins", "fake"),
  path.join(dataDir, "plugins", "fake"),
  { recursive: true },
);
cpSync(
  path.join(import.meta.dir, "fixtures", "fake-download.yml"),
  path.join(dataDir, "workflows", "fake.yml"),
);

// --- A fake GitHub with three releases of one plugin ----------------------

const protocolSource = path.join(
  import.meta.dir,
  "..",
  "plugins",
  "yt-dlp",
  "src",
  "protocol.ts",
);

function packEcho(version: string): Uint8Array {
  const dir = path.join(root, "build", version);
  mkdirSync(dir, { recursive: true });
  writeFileSync(
    path.join(dir, "plugin.json"),
    JSON.stringify({
      id: "gh-echo",
      name: "GitHub Echo",
      version,
      description: "Says hello",
      command: ["bun", "main.ts"],
      capabilities: { search: true },
      repository: "acme/gh-echo",
      engines: { companion: ">=0.2.0" },
      settings: [
        { key: "greeting", type: "string", label: "Greeting", default: "hi" },
        { key: "api_key", type: "secret", label: "API key" },
        { key: "loud", type: "boolean", label: "Loud", default: false },
        {
          key: "mode",
          type: "select",
          label: "Mode",
          options: ["a", "b"],
          default: "a",
        },
      ],
      actions: [
        { id: "hello", label: "Hello", description: "Greets" },
        {
          id: "sign_in",
          label: "Sign in",
          description: "Signs in",
          inputs: [
            { key: "user", type: "string", label: "User", required: true },
            { key: "password", type: "secret", label: "Password" },
            {
              key: "region",
              type: "select",
              label: "Region",
              options: ["us", "jp"],
              default: "us",
              placeholder: "us",
              description: "Where",
            },
          ],
        },
      ],
    }),
  );
  cpSync(protocolSource, path.join(dir, "protocol.ts"));
  writeFileSync(
    path.join(dir, "main.ts"),
    `import { runPlugin } from "./protocol";
await runPlugin({
  health: () => ({ status: "healthy", message: "ok" }),
  search: () => ({ items: [] }),
  action: (params) =>
    params.action === "sign_in"
      ? {
          ok: false,
          message: "Enter the code",
          next: {
            message: "Sent to your phone",
            inputs: [{ key: "code", type: "string", label: "Code", required: true }],
            context: { id: 1 },
          },
        }
      : { ok: true, message: "hello" },
});
`,
  );
  const out = path.join(root, "build", `${version}.tar.gz`);
  const result = Bun.spawnSync(["tar", "-czf", out, "-C", dir, "."]);
  if (result.exitCode !== 0) throw new Error(result.stderr.toString());
  return new Uint8Array(readFileSync(out));
}

const archives = new Map<string, Uint8Array>();
const releases = ["1.2.0", "1.1.0", "1.0.0"].map((version, index) => {
  const bytes = packEcho(version);
  const name = `gh-echo-${version}.tar.gz`;
  const url = `https://github.com/acme/gh-echo/releases/download/v${version}/${name}`;
  archives.set(url, bytes);
  return {
    id: index + 1,
    tag_name: `v${version}`,
    name: `Echo ${version}`,
    draft: false,
    prerelease: false,
    published_at: `2026-11-0${3 - index}T00:00:00Z`,
    body: `## ${version}\n\n- changes`,
    html_url: `https://github.com/acme/gh-echo/releases/tag/v${version}`,
    tarball_url: `https://api.github.com/repos/acme/gh-echo/tarball/v${version}`,
    assets: [
      {
        id: index + 1,
        name,
        size: bytes.length,
        url: `https://api.github.com/repos/acme/gh-echo/releases/assets/${index + 1}`,
        browser_download_url: url,
        digest: `sha256:${new Bun.CryptoHasher("sha256").update(bytes).digest("hex")}`,
      },
    ],
  };
});

async function fakeFetch(input: string) {
  const url = new URL(input);
  if (
    url.hostname === "api.github.com" &&
    url.pathname === "/repos/acme/gh-echo/releases"
  ) {
    return Response.json(releases);
  }
  const archive = archives.get(input);
  if (archive) return new Response(archive);
  throw new Error(`unexpected request to ${input}`);
}

// --- The server ----------------------------------------------------------

const ctx = await createContext(
  loadConfig({
    DATA_DIR: dataDir,
    MUSIC_DIR: musicDir,
    COMPANION_TOKEN: "test-token",
    PYTHON_BIN: path.join(root, "no-python"),
    YTDLP_BIN: path.join(root, "no-yt-dlp"),
    PATH: process.env.PATH,
    HOME: process.env.HOME,
  }),
  { background: false, fetch: fakeFetch },
);
// No Python here: the tag helper answers as `scripts/tags.py read` does.
ctx.tags.read = async () => ({
  info: {
    durationSec: 215.4,
    bitrateKbps: 320,
    sampleRateHz: 44100,
    channels: 2,
    bitsPerSample: null,
    codec: "mp3",
    mimeType: "audio/mp3",
  },
  tags: {
    title: "Song",
    artist: "Tester",
    album: "Album",
    albumArtist: "Tester",
    genre: "Pop",
    year: 2024,
    trackNumber: 1,
    discNumber: 1,
  },
  lyrics: null,
  hasCover: true,
});
ctx.tags.write = async () => {};
const app = createApp(ctx);

afterAll(() => {
  ctx.dispose();
  rmSync(root, { recursive: true, force: true });
});

const call = async (url: string, init: RequestInit = {}): Promise<Json> => {
  const response = await app.fetch(
    new Request(`http://companion${url}`, {
      ...init,
      headers: {
        Authorization: "Bearer test-token",
        ...(init.body ? { "Content-Type": "application/json" } : {}),
        ...(init.headers ?? {}),
      },
    }),
  );
  return response.status === 204 ? null : response.json();
};
const post = (url: string, body: unknown = {}) =>
  call(url, { method: "POST", body: JSON.stringify(body) });

async function settledRun(runId: string): Promise<Json> {
  for (let i = 0; i < 100; i++) {
    const run = await call(`/v1/runs/${runId}`);
    if (!["queued", "waiting_service", "running"].includes(run.status)) {
      return run;
    }
    await Bun.sleep(50);
  }
  throw new Error("run did not settle");
}

/** Reads the SSE snapshot of a settled run as `{ type, data }` events. */
async function snapshotEvents(runId: string) {
  const response = await app.fetch(
    new Request(`http://companion/v1/runs/${runId}/events`, {
      headers: { Authorization: "Bearer test-token" },
    }),
  );
  const reader = response.body?.getReader();
  if (!reader) throw new Error("no body");
  const decoder = new TextDecoder();
  const events: Json[] = [];
  let buffer = "";
  while (!events.some((event) => event.type === "artifact.ready")) {
    const { value, done } = await reader.read();
    if (done) break;
    buffer += decoder.decode(value, { stream: true });
    for (;;) {
      const split = buffer.indexOf("\n\n");
      if (split < 0) break;
      const block = buffer.slice(0, split);
      buffer = buffer.slice(split + 2);
      const type = /^event: (.+)$/m.exec(block)?.[1];
      const data = /^data: (.+)$/m.exec(block)?.[1];
      if (type && data) events.push({ type, data: JSON.parse(data) });
    }
  }
  await reader.cancel();
  return events;
}

// --- Fixture comparison -------------------------------------------------

/**
 * Same keys at every object, same JSON types where both are set, and the
 * same shape for the elements both arrays have. Null matches anything, as
 * nullable fields are null in one run and set in another.
 */
function shapeErrors(fixture: Json, live: Json, at = "$"): string[] {
  if (fixture === null || live === null) return [];
  const kind = (value: Json) => (Array.isArray(value) ? "array" : typeof value);
  if (kind(fixture) !== kind(live)) {
    return [`${at}: ${kind(fixture)} became ${kind(live)}`];
  }
  if (Array.isArray(fixture)) {
    const errors: string[] = [];
    for (let i = 0; i < Math.min(fixture.length, live.length); i++) {
      errors.push(...shapeErrors(fixture[i], live[i], `${at}[${i}]`));
    }
    return errors;
  }
  if (kind(fixture) !== "object") return [];
  const errors: string[] = [];
  for (const key of new Set([...Object.keys(fixture), ...Object.keys(live)])) {
    if (!(key in live)) errors.push(`${at}.${key}: removed`);
    else if (!(key in fixture)) errors.push(`${at}.${key}: added`);
    else errors.push(...shapeErrors(fixture[key], live[key], `${at}.${key}`));
  }
  return errors;
}

const realRoot = realpathSync(root);
const scrub = (value: Json): Json =>
  JSON.parse(
    JSON.stringify(value)
      .replaceAll(realRoot, "/srv/companion")
      .replaceAll(root, "/srv/companion"),
  );

function check(name: string, live: Json) {
  if (name !== "error") expect(live?.error?.code).toBeUndefined();
  const file = path.join(fixturesDir, `${name}.json`);
  const value = scrub(live);
  if (update) {
    mkdirSync(fixturesDir, { recursive: true });
    writeFileSync(file, `${JSON.stringify(value, null, 2)}\n`);
    return;
  }
  expect(existsSync(file)).toBe(true);
  const fixture = JSON.parse(readFileSync(file, "utf8"));
  expect(shapeErrors(fixture, value)).toEqual([]);
}

// --- The contract -------------------------------------------------------

describe("client contract fixtures", () => {
  test("server, discovery and workflows", async () => {
    check("capabilities", await call("/v1/capabilities"));
    check("services", await call("/v1/services"));
    check(
      "search",
      await call("/v1/discovery/search?q=song&providers=fake,nope"),
    );
    check("explore", await call("/v1/discovery/explore"));
    check(
      "feed",
      await call("/v1/discovery/feeds/fake/new-releases?cursor=12&limit=3"),
    );
    check("item", await call("/v1/discovery/items/fake/album/al-1"));
    check("stations", await call("/v1/discovery/stations"));
    check(
      "station-next",
      await post("/v1/discovery/stations/next", {
        station: { provider: "fake", externalId: "st-1" },
        limit: 2,
      }),
    );
    check("workflows", await call("/v1/workflows"));
    check("error", await call("/v1/runs/run_missing"));
  });

  test("runs, review and import", async () => {
    const created = await post("/v1/workflows/fake-download/runs", {
      inputs: { title: "Song", auto_import: false },
    });
    const run = await settledRun(created.id);
    expect(run.status).toBe("awaiting_review");
    check("run", run);
    check("run-events", await snapshotEvents(run.id));
    check("runs", await call("/v1/runs?limit=50"));
    const artifact = run.artifacts[0];
    check(
      "artifact",
      await call(`/v1/runs/${run.id}/artifacts/${artifact.id}/metadata`, {
        method: "PATCH",
        body: JSON.stringify({ title: "Song", artist: "Tester" }),
      }),
    );
    check(
      "commit",
      await post(`/v1/runs/${run.id}/commit`, { onDuplicate: "rename" }),
    );
  });

  test("library", async () => {
    check("library-files", await call("/v1/library/files?path=Tester/Album"));
    check(
      "library-metadata",
      await call("/v1/library/files/metadata?path=Tester/Album/Song.mp3"),
    );
    check(
      "library-update",
      await call("/v1/library/files/metadata", {
        method: "PATCH",
        body: JSON.stringify({
          path: "Tester/Album/Song.mp3",
          tags: { genre: "Pop", year: null },
          lrc: "[00:01.00]Hello",
        }),
      }),
    );
  });

  test("admin settings and plugins", async () => {
    check("admin-settings", await call("/v1/admin/settings"));
    check(
      "plugin-github-releases",
      await call("/v1/admin/plugins/github/releases?repo=acme/gh-echo"),
    );
    check(
      "plugin-install",
      await post("/v1/admin/plugins/github", {
        repo: "acme/gh-echo",
        version: "1.0.0",
      }),
    );
    check(
      "plugin-update",
      await post("/v1/admin/plugins/gh-echo/update", { version: "1.1.0" }),
    );
    check("plugin-updates", await call("/v1/admin/plugins/updates?refresh=1"));
    check("plugins", await call("/v1/admin/plugins"));
    check("plugin-versions", await call("/v1/admin/plugins/gh-echo/versions"));
    check(
      "plugin-action",
      await post("/v1/admin/plugins/gh-echo/actions/hello"),
    );
    check(
      "plugin-action-next",
      await post("/v1/admin/plugins/gh-echo/actions/sign_in", {
        inputs: { user: "a", password: "b" },
      }),
    );
    check("plugin-rescan", await post("/v1/admin/plugins/rescan"));
    check("plugin-update-all", await post("/v1/admin/plugins/updates"));
  });

  test("admin workflows", async () => {
    const steps = [
      { id: "fetch", uses: "provider/fake", with: { title: "x" } },
      { id: "tidy", uses: "builtin/metadata-normalize", with: { albm: "x" } },
    ];
    check(
      "workflow-validate",
      await post("/v1/admin/workflows/validate", {
        document: { id: "yt-dlp-playlist", name: "Mine", steps },
      }),
    );
    check(
      "workflow-invalid",
      await post("/v1/admin/workflows/validate", {
        yaml: "id: mine\nsteps:\n  - id: a\n   uses: builtin/replaygain\n",
      }),
    );
    const yaml = [
      "# Replaces the preset",
      "id: yt-dlp-playlist",
      "name: Mine",
      "steps:",
      "  - id: fetch",
      "    uses: provider/fake",
      "    with:",
      "      title: x",
      "",
    ].join("\n");
    check(
      "workflow-save",
      await call("/v1/admin/workflows/custom/mine.yml", {
        method: "PUT",
        body: JSON.stringify({ yaml }),
      }),
    );
    check("workflow-files", await call("/v1/admin/workflows"));
    check("workflow-file", await call("/v1/admin/workflows/custom/mine.yml"));
    check(
      "workflow-delete",
      await call("/v1/admin/workflows/custom/mine.yml", { method: "DELETE" }),
    );
  });
});
