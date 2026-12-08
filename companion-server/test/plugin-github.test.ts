import { afterAll, describe, expect, test } from "bun:test";
import {
  cpSync,
  existsSync,
  mkdirSync,
  mkdtempSync,
  readFileSync,
  rmSync,
  writeFileSync,
} from "node:fs";
import os from "node:os";
import path from "node:path";
import {
  checksumSource,
  expectedFromFile,
  GitHubClient,
  type GitHubRelease,
  parseChecksums,
  parseRepo,
  selectArchive,
  selectRelease,
} from "../src/admin/github";
import { normalizeSubdir, pluginRoot } from "../src/admin/plugins";
import { createApp } from "../src/app";
import { createContext } from "../src/bootstrap";
import { loadConfig } from "../src/config";
import { incompatibility, parseManifest } from "../src/providers/plugin";
import {
  isValidRange,
  satisfies,
  updateKind,
  versionFromTag,
} from "../src/providers/semver";

// biome-ignore lint/suspicious/noExplicitAny: loosely typed JSON responses in tests
type Json = any;

describe("repository references", () => {
  test("accepts owner/name and GitHub URLs", () => {
    expect(parseRepo("acme/gh-echo")).toEqual({
      owner: "acme",
      name: "gh-echo",
      tag: null,
    });
    for (const input of [
      "https://github.com/acme/gh-echo",
      "https://github.com/acme/gh-echo/",
      "https://github.com/acme/gh-echo.git",
      "github.com/acme/gh-echo",
      "https://www.github.com/acme/gh-echo/releases",
    ]) {
      expect(parseRepo(input)).toMatchObject({
        owner: "acme",
        name: "gh-echo",
      });
    }
    expect(
      parseRepo("https://github.com/acme/gh-echo/releases/tag/v1.2.0"),
    ).toEqual({ owner: "acme", name: "gh-echo", tag: "v1.2.0" });
  });

  test("refuses other hosts and malformed names", () => {
    for (const input of [
      "",
      "acme",
      "https://gitlab.com/acme/gh-echo",
      "https://github.com/acme",
      "https://github.com/acme/gh-echo/tree/main",
      "acme/../etc",
      "ftp://github.com/acme/gh-echo",
    ]) {
      expect(parseRepo(input)).toBeNull();
    }
  });
});

const release = (
  tag: string,
  extra: Partial<GitHubRelease> = {},
): GitHubRelease => ({
  id: Math.floor(Math.random() * 1e9),
  tag_name: tag,
  name: tag,
  draft: false,
  prerelease: false,
  published_at: "2026-01-01T00:00:00Z",
  body: `Notes for ${tag}`,
  html_url: `https://github.com/acme/x/releases/tag/${tag}`,
  tarball_url: `https://api.github.com/repos/acme/x/tarball/${tag}`,
  assets: [],
  ...extra,
});

describe("release and archive selection", () => {
  const releases = [
    release("v2.0.0-beta.1", { prerelease: true }),
    release("v3.0.0", { draft: true }),
    release("v1.10.0", { published_at: "2026-01-02T00:00:00Z" }),
    release("v1.9.0", { published_at: "2026-03-01T00:00:00Z" }),
  ];

  test("latest is the highest version, skipping drafts and prereleases", () => {
    expect(selectRelease(releases, {}, "acme/x").tag_name).toBe("v1.10.0");
    expect(
      selectRelease(releases, { prerelease: true }, "acme/x").tag_name,
    ).toBe("v2.0.0-beta.1");
  });

  test("a chosen version matches with or without the leading v", () => {
    expect(
      selectRelease(releases, { version: "1.9.0" }, "acme/x").tag_name,
    ).toBe("v1.9.0");
    expect(
      selectRelease(releases, { version: "v1.9.0" }, "acme/x").tag_name,
    ).toBe("v1.9.0");
    expect(() =>
      selectRelease(releases, { version: "3.0.0" }, "acme/x"),
    ).toThrow(/not found/);
    expect(() =>
      selectRelease([release("v1.0.0-rc.1", { prerelease: true })], {}, "a/b"),
    ).toThrow(/only prereleases/);
  });

  test("prefers an asset named after the plugin, else the source tarball", () => {
    const asset = (name: string) => ({
      id: 1,
      name,
      size: 1,
      url: `https://api.github.com/assets/${name}`,
      browser_download_url: `https://github.com/acme/x/releases/download/v1/${name}`,
    });
    const picked = selectArchive(
      release("v1", {
        assets: [
          asset("other-1.0.0.tar.gz"),
          asset("gh-echo-1.0.0.tgz"),
          asset("notes.txt"),
        ],
      }),
      "gh-echo",
    );
    expect(picked).toMatchObject({
      kind: "asset",
      asset: { name: "gh-echo-1.0.0.tgz" },
    });
    expect(selectArchive(release("v1"), "gh-echo")).toEqual({
      kind: "source",
      url: "https://api.github.com/repos/acme/x/tarball/v1",
    });
  });

  test("subdir finds plugin.json inside a source tarball", () => {
    const names = [
      "acme-x-1a2b/README.md",
      "acme-x-1a2b/plugins/thing/plugin.json",
    ];
    expect(pluginRoot(names, "plugins/thing")).toBe(
      "acme-x-1a2b/plugins/thing/",
    );
    expect(() => pluginRoot(names)).toThrow();
    expect(normalizeSubdir("/plugins/thing/")).toBe("plugins/thing");
    expect(() => normalizeSubdir("../x")).toThrow();
  });
});

describe("checksums", () => {
  const hash = "a".repeat(64);
  const asset = {
    id: 1,
    name: "p-1.0.0.tar.gz",
    size: 1,
    url: "",
    browser_download_url: "https://github.com/x",
  };

  test("reads sha256sum output", () => {
    const sums = parseChecksums(
      `${hash}  p-1.0.0.tar.gz\n${"b".repeat(64)} *./other.tgz\n`,
    );
    expect(sums.get("p-1.0.0.tar.gz")).toBe(hash);
    expect(sums.get("other.tgz")).toBe("b".repeat(64));
    expect(expectedFromFile(`${hash}\n`, "p-1.0.0.tar.gz", true)).toBe(hash);
    expect(expectedFromFile("nothing", "p-1.0.0.tar.gz", false)).toBeNull();
  });

  test("prefers GitHub's digest, then .sha256, then SHA256SUMS", () => {
    expect(
      checksumSource(release("v1"), { ...asset, digest: `sha256:${hash}` }),
    ).toEqual({ kind: "digest", sha256: hash });
    const sums = { ...asset, id: 2, name: "SHA256SUMS" };
    const single = { ...asset, id: 3, name: "p-1.0.0.tar.gz.sha256" };
    expect(
      checksumSource(release("v1", { assets: [asset, sums, single] }), asset),
    ).toMatchObject({
      kind: "file",
      single: true,
      asset: { name: single.name },
    });
    expect(
      checksumSource(release("v1", { assets: [asset, sums] }), asset),
    ).toMatchObject({ kind: "file", single: false });
    expect(
      checksumSource(release("v1", { assets: [asset] }), asset),
    ).toBeNull();
  });
});

describe("versions and compatibility", () => {
  test("ranges are checked before Bun matches them", () => {
    expect(isValidRange(">=0.2.0")).toBe(true);
    expect(isValidRange("^0.2.0 || >=1.0.0 <2.0.0")).toBe(true);
    expect(isValidRange("not a range")).toBe(false);
    expect(satisfies("0.2.0", "not a range")).toBe(false);
    expect(satisfies("0.2.0", ">=0.2.0")).toBe(true);
    expect(versionFromTag("v1.2.3")).toBe("1.2.3");
    expect(updateKind("1.0.0", "1.0.1")).toBe("patch");
    expect(updateKind("1.0.0", "1.1.0")).toBe("minor");
    expect(updateKind("1.9.0", "2.0.0")).toBe("major");
    expect(updateKind("1.1.0", "1.0.0")).toBeNull();
  });

  test("engines and protocolVersion decide whether a plugin loads", () => {
    const base = { id: "x", command: ["bun", "main.ts"] };
    expect(incompatibility(parseManifest(base))).toBeNull();
    expect(
      incompatibility(
        parseManifest({ ...base, engines: { companion: ">=0.2.0" } }),
      ),
    ).toBeNull();
    expect(
      incompatibility(
        parseManifest({ ...base, engines: { companion: ">=9.0.0" } }),
      ),
    ).toMatch(/needs Companion Server >=9\.0\.0/);
    expect(
      incompatibility(parseManifest({ ...base, protocolVersion: 2 })),
    ).toMatch(/protocol 2/);
    expect(() =>
      parseManifest({ ...base, engines: { companion: "soon" } }),
    ).toThrow(/version range/);
    expect(() => parseManifest({ ...base, repository: "nope" })).toThrow(
      /owner\/name/,
    );
    expect(
      parseManifest({ ...base, repository: "https://github.com/acme/x" })
        .repository,
    ).toBe("acme/x");
  });
});

// --- A fake GitHub serving fixture releases -----------------------------

const root = mkdtempSync(path.join(os.tmpdir(), "companion-github-"));
const dataDir = path.join(root, "data");
const protocolSource = path.join(
  import.meta.dir,
  "..",
  "plugins",
  "yt-dlp",
  "src",
  "protocol.ts",
);

/** Writes a plugin folder and returns it packed as `.tar.gz` bytes. */
function packPlugin(
  name: string,
  manifest: Record<string, unknown>,
  options: { prefix?: string; main?: string } = {},
): Uint8Array {
  const base = path.join(root, "build", `${name}-${Math.random()}`);
  const dir = path.join(base, options.prefix ?? "", "");
  mkdirSync(dir, { recursive: true });
  writeFileSync(path.join(dir, "plugin.json"), JSON.stringify(manifest));
  cpSync(protocolSource, path.join(dir, "protocol.ts"));
  writeFileSync(
    path.join(dir, "main.ts"),
    options.main ??
      `import { runPlugin } from "./protocol";
let settings: Record<string, unknown> = {};
await runPlugin({
  initialize: (params) => { settings = params.settings; },
  health: () => ({ status: "healthy", message: ${JSON.stringify(String(manifest.version))} }),
  search: async (params) => {
    if (params.query === "slow") await Bun.sleep(1500);
    return { items: [] };
  },
  action: () => ({ ok: true, message: \`\${settings.greeting ?? ""}@${String(manifest.version)}\` }),
});
`,
  );
  const out = path.join(root, "build", `${name}-${Math.random()}.tar.gz`);
  const top = (options.prefix ?? "").split("/")[0];
  const result = Bun.spawnSync(
    top
      ? ["tar", "-czf", out, "-C", base, top]
      : ["tar", "-czf", out, "-C", base, "."],
  );
  if (result.exitCode !== 0) throw new Error(result.stderr.toString());
  return new Uint8Array(readFileSync(out));
}

const sha = (bytes: Uint8Array) =>
  new Bun.CryptoHasher("sha256").update(bytes).digest("hex");

const echo = (version: string, extra: Record<string, unknown> = {}) => ({
  id: "gh-echo",
  name: "GitHub Echo",
  version,
  command: ["bun", "main.ts"],
  capabilities: { search: true },
  repository: "acme/gh-echo",
  engines: { companion: ">=0.2.0" },
  settings: [{ key: "greeting", type: "string", label: "Greeting" }],
  actions: [{ id: "hello", label: "Hello" }],
  ...extra,
});

const files = new Map<string, Uint8Array | string>();
const download = (repo: string, tag: string, name: string) =>
  `https://github.com/${repo}/releases/download/${tag}/${name}`;

type AssetSpec = { name: string; bytes: Uint8Array | string; digest?: string };

function ghRelease(
  repo: string,
  tag: string,
  assets: AssetSpec[],
  extra: Partial<GitHubRelease> = {},
): GitHubRelease {
  return {
    id: Math.floor(Math.random() * 1e9),
    tag_name: tag,
    name: `Release ${tag}`,
    draft: false,
    prerelease: false,
    published_at: "2026-11-01T00:00:00Z",
    body: `## ${tag}\n\n- changes`,
    html_url: `https://github.com/${repo}/releases/tag/${tag}`,
    tarball_url: `https://api.github.com/repos/${repo}/tarball/${tag}`,
    assets: assets.map((asset, index) => {
      const url = download(repo, tag, asset.name);
      files.set(url, asset.bytes);
      return {
        id: index + 1,
        name: asset.name,
        size: asset.bytes.length,
        url: `https://api.github.com/repos/${repo}/releases/assets/${index + 1}`,
        browser_download_url: url,
        digest: asset.digest ?? null,
      };
    }),
    ...extra,
  };
}

const v100 = packPlugin("v100", echo("1.0.0"));
const v110 = packPlugin("v110", echo("1.1.0"));
const v120 = packPlugin(
  "v120",
  echo("1.2.0", { command: ["bun", "missing.ts"] }),
);
const v130 = packPlugin("v130", echo("1.3.0"));
const v140 = packPlugin(
  "v140",
  echo("1.4.0", { engines: { companion: ">=9.0.0" } }),
);
const beta = packPlugin("beta", echo("2.0.0-beta.1"));
const mono = packPlugin(
  "mono",
  {
    id: "mono-thing",
    name: "Mono",
    version: "0.3.0",
    command: ["bun", "main.ts"],
  },
  { prefix: "acme-mono-1a2b3c/plugins/thing" },
);

const releases: Record<string, GitHubRelease[]> = {
  "acme/gh-echo": [
    ghRelease(
      "acme/gh-echo",
      "v2.0.0-beta.1",
      [{ name: "gh-echo-2.0.0-beta.1.tar.gz", bytes: beta }],
      {
        prerelease: true,
      },
    ),
    ghRelease("acme/gh-echo", "v1.4.0", [
      { name: "gh-echo-1.4.0.tar.gz", bytes: v140 },
    ]),
    ghRelease("acme/gh-echo", "v1.3.0", [
      { name: "gh-echo-1.3.0.tar.gz", bytes: v130 },
      // Published checksum that does not match the archive.
      {
        name: "SHA256SUMS",
        bytes: `${"0".repeat(64)}  gh-echo-1.3.0.tar.gz\n`,
      },
    ]),
    ghRelease("acme/gh-echo", "v1.2.0", [
      { name: "gh-echo-1.2.0.tar.gz", bytes: v120 },
    ]),
    ghRelease("acme/gh-echo", "v1.1.0", [
      { name: "gh-echo-1.1.0.tar.gz", bytes: v110 },
      { name: "SHA256SUMS", bytes: `${sha(v110)}  gh-echo-1.1.0.tar.gz\n` },
    ]),
    ghRelease("acme/gh-echo", "v1.0.0", [
      {
        name: "gh-echo-1.0.0.tar.gz",
        bytes: v100,
        digest: `sha256:${sha(v100)}`,
      },
    ]),
  ],
  "acme/mono": [ghRelease("acme/mono", "v0.3.0", [])],
};
let latestEcho = "v1.1.0";

const requests: { url: string; headers: Headers }[] = [];
async function fakeFetch(input: string, init: RequestInit = {}) {
  const url = new URL(input);
  requests.push({ url: input, headers: new Headers(init.headers) });
  const list = /^\/repos\/([^/]+\/[^/]+)\/releases$/.exec(url.pathname);
  if (url.hostname === "api.github.com" && list) {
    const repo = list[1];
    if (repo === "acme/limited") {
      return new Response("{}", {
        status: 403,
        headers: {
          "x-ratelimit-remaining": "0",
          "x-ratelimit-reset": "1893456000",
        },
      });
    }
    const all = releases[repo];
    if (!all) return new Response("{}", { status: 404 });
    // Only versions up to `latestEcho` are "published" yet.
    const visible =
      repo === "acme/gh-echo"
        ? all.filter(
            (r) =>
              r.prerelease ||
              Bun.semver.order(
                versionFromTag(r.tag_name),
                versionFromTag(latestEcho),
              ) <= 0,
          )
        : all;
    return Response.json(visible, { headers: { etag: `"${visible.length}"` } });
  }
  if (
    url.hostname === "api.github.com" &&
    url.pathname === "/repos/acme/mono/tarball/v0.3.0"
  ) {
    return new Response(null, {
      status: 302,
      headers: {
        location: "https://codeload.github.com/acme/mono/legacy.tar.gz/v0.3.0",
      },
    });
  }
  if (url.hostname === "codeload.github.com") return new Response(mono);
  if (url.hostname === "github.com" && files.has(input)) {
    // Release downloads redirect to the asset CDN, as on GitHub.
    return new Response(null, {
      status: 302,
      headers: {
        location: `https://release-assets.githubusercontent.com/x?file=${encodeURIComponent(input)}`,
      },
    });
  }
  if (url.hostname === "release-assets.githubusercontent.com") {
    const file = files.get(url.searchParams.get("file") ?? "");
    if (file !== undefined) return new Response(file);
  }
  throw new Error(`unexpected request to ${input}`);
}

mkdirSync(path.join(dataDir, "plugins"), { recursive: true });
const config = loadConfig({
  DATA_DIR: dataDir,
  COMPANION_TOKEN: "test-token",
  PYTHON_BIN: path.join(root, "no-python"),
  YTDLP_BIN: path.join(root, "no-yt-dlp"),
  PATH: process.env.PATH,
  HOME: process.env.HOME,
});
const ctx = await createContext(config, {
  background: false,
  fetch: fakeFetch,
  busyWaitMs: 200,
});
const app = createApp(ctx);

afterAll(() => {
  ctx.dispose();
  rmSync(root, { recursive: true, force: true });
});

const call = (url: string, init: RequestInit = {}) =>
  app.fetch(
    new Request(`http://companion${url}`, {
      ...init,
      headers: { Authorization: "Bearer test-token", ...(init.headers ?? {}) },
    }),
  );
const send = (method: string, body: unknown) => ({
  method,
  headers: { "Content-Type": "application/json" },
  body: JSON.stringify(body),
});
const plugin = async (id: string) =>
  ((await (await call("/v1/admin/plugins")).json()) as Json).plugins.find(
    (p: Json) => p.id === id,
  );
const hello = async () =>
  (
    (await (
      await call("/v1/admin/plugins/gh-echo/actions/hello", { method: "POST" })
    ).json()) as Json
  ).message;

describe("installing from GitHub", () => {
  test("lists a repository's releases before an install", async () => {
    const repo = encodeURIComponent("https://github.com/acme/gh-echo");
    const response = await call(
      `/v1/admin/plugins/github/releases?repo=${repo}`,
    );
    expect(response.status).toBe(200);
    const list = (await response.json()) as Json;
    expect(list).toMatchObject({
      repository: "acme/gh-echo",
      tag: null,
      pluginId: null,
      installAllowed: true,
    });
    expect(
      list.releases.map((r: Json) => [r.tag, r.prerelease, r.installed]),
    ).toEqual([
      ["v2.0.0-beta.1", true, false],
      ["v1.1.0", false, false],
      ["v1.0.0", false, false],
    ]);
    const bad = await call("/v1/admin/plugins/github/releases?repo=nope");
    expect(bad.status).toBe(400);
  });

  test("installs a chosen version and records where it came from", async () => {
    const response = await call(
      "/v1/admin/plugins/github",
      send("POST", {
        repo: "https://github.com/acme/gh-echo",
        version: "1.0.0",
      }),
    );
    expect(response.status).toBe(201);
    const view = (await response.json()) as Json;
    expect(view).toMatchObject({
      id: "gh-echo",
      version: "1.0.0",
      source: "github",
      repository: "acme/gh-echo",
      installedTag: "v1.0.0",
      sha256: sha(v100),
      warnings: [],
    });
    const sources = JSON.parse(
      readFileSync(path.join(dataDir, "plugin-sources.json"), "utf8"),
    );
    expect(sources.plugins["gh-echo"]).toMatchObject({
      source: "github",
      tag: "v1.0.0",
      asset: "gh-echo-1.0.0.tar.gz",
    });
    // No token configured: nothing carries an Authorization header.
    expect(requests.some((r) => r.headers.has("authorization"))).toBe(false);
    expect(
      requests.every((r) =>
        r.headers.get("user-agent")?.startsWith("aonsoku-companion/"),
      ),
    ).toBe(true);
  });

  test("refuses a second install without replace", async () => {
    const response = await call(
      "/v1/admin/plugins/github",
      send("POST", { repo: "acme/gh-echo" }),
    );
    expect(response.status).toBe(409);
  });

  test("lists versions and finds the update", async () => {
    await call(
      "/v1/admin/plugins/gh-echo/settings",
      send("PUT", { values: { greeting: "hi" } }),
    );
    const versions = (await (
      await call("/v1/admin/plugins/gh-echo/versions")
    ).json()) as Json;
    expect(versions.releases.map((r: Json) => r.tag)).toEqual([
      "v2.0.0-beta.1",
      "v1.1.0",
      "v1.0.0",
    ]);
    expect(versions.releases.find((r: Json) => r.installed).tag).toBe("v1.0.0");
    const linked = (await (
      await call("/v1/admin/plugins/github/releases?repo=acme/gh-echo")
    ).json()) as Json;
    expect(linked.pluginId).toBe("gh-echo");
    expect(linked.releases.find((r: Json) => r.installed).tag).toBe("v1.0.0");
    const updates = (await (
      await call("/v1/admin/plugins/updates?refresh=true")
    ).json()) as Json;
    expect(updates.updates).toMatchObject([
      {
        id: "gh-echo",
        current: "1.0.0",
        update: { latest: "1.1.0", kind: "minor" },
      },
    ]);
    expect((await plugin("gh-echo")).update.latest).toBe("1.1.0");
    const capabilities = (await (
      await call("/v1/capabilities")
    ).json()) as Json;
    expect(capabilities.admin.pluginUpdates).toBe(1);
  });

  test("updates, keeping settings and the previous version", async () => {
    const response = await call("/v1/admin/plugins/gh-echo/update", {
      method: "POST",
    });
    expect(response.status).toBe(200);
    const view = (await response.json()) as Json;
    expect(view).toMatchObject({ version: "1.1.0", update: null });
    expect(view.previousVersions.map((v: Json) => v.version)).toEqual([
      "1.0.0",
    ]);
    expect(await hello()).toBe("hi@1.1.0");
  });

  test("rolls back and pins, keeping settings", async () => {
    const response = await call(
      "/v1/admin/plugins/gh-echo/rollback",
      send("POST", { version: "1.0.0" }),
    );
    expect(response.status).toBe(200);
    const view = (await response.json()) as Json;
    expect(view).toMatchObject({
      version: "1.0.0",
      pinned: true,
      installedTag: "v1.0.0",
    });
    expect(view.previousVersions.map((v: Json) => v.version)).toEqual([
      "1.1.0",
    ]);
    expect(await hello()).toBe("hi@1.0.0");
    // A pinned plugin is skipped by "update all".
    await call("/v1/admin/plugins/updates?refresh=true");
    const all = (await (
      await call("/v1/admin/plugins/updates", { method: "POST" })
    ).json()) as Json;
    expect(all.results).toEqual([]);
    await call("/v1/admin/plugins/gh-echo", send("PATCH", { pinned: false }));
    expect((await plugin("gh-echo")).pinned).toBe(false);
  });

  test("a checksum mismatch, a crash or a newer engine keep the old version", async () => {
    latestEcho = "v1.4.0";
    const mismatch = await call(
      "/v1/admin/plugins/gh-echo/update",
      send("POST", { version: "1.3.0" }),
    );
    expect(mismatch.status).toBe(422);
    expect(((await mismatch.json()) as Json).error.code).toBe(
      "INTEGRITY_MISMATCH",
    );

    const crash = await call(
      "/v1/admin/plugins/gh-echo/update",
      send("POST", { version: "1.2.0" }),
    );
    expect(crash.status).toBe(502);
    expect(((await crash.json()) as Json).error.details.reason).toBe(
      "START_FAILED",
    );

    const engine = await call(
      "/v1/admin/plugins/gh-echo/update",
      send("POST", { version: "v1.4.0" }),
    );
    expect(engine.status).toBe(422);
    expect(((await engine.json()) as Json).error.code).toBe(
      "INCOMPATIBLE_PLUGIN",
    );

    expect((await plugin("gh-echo")).version).toBe("1.0.0");
    expect(await hello()).toBe("hi@1.0.0");
  });

  test("an update waits for a busy plugin unless forced", async () => {
    const slow = app.fetch(
      new Request(
        "http://companion/v1/discovery/search?q=slow&providers=gh-echo",
        {
          headers: { Authorization: "Bearer test-token" },
        },
      ),
    );
    await Bun.sleep(100);
    const busy = await call(
      "/v1/admin/plugins/gh-echo/update",
      send("POST", { version: "1.1.0" }),
    );
    expect(busy.status).toBe(409);
    expect(((await busy.json()) as Json).error.code).toBe("PLUGIN_BUSY");
    const forced = await call(
      "/v1/admin/plugins/gh-echo/update",
      send("POST", { version: "1.1.0", force: true }),
    );
    expect(forced.status).toBe(200);
    await slow;
    // Only the last two replaced versions are kept.
    expect(
      (await plugin("gh-echo")).previousVersions.length,
    ).toBeLessThanOrEqual(2);
  });

  test("installs from a monorepo's source tarball with subdir", async () => {
    const response = await call(
      "/v1/admin/plugins/github",
      send("POST", { repo: "acme/mono", subdir: "plugins/thing" }),
    );
    expect(response.status).toBe(201);
    expect((await response.json()) as Json).toMatchObject({
      id: "mono-thing",
      version: "0.3.0",
      source: "github",
      repository: "acme/mono",
    });
  });

  test("GitHub errors read well", async () => {
    const missing = await call(
      "/v1/admin/plugins/github",
      send("POST", { repo: "acme/nothing" }),
    );
    expect(missing.status).toBe(404);
    expect(((await missing.json()) as Json).error.message).toContain(
      "GITHUB_TOKEN",
    );
    const limited = await call(
      "/v1/admin/plugins/github",
      send("POST", { repo: "acme/limited" }),
    );
    expect(limited.status).toBe(429);
    expect(((await limited.json()) as Json).error).toMatchObject({
      code: "RATE_LIMITED",
      details: { resetAt: "2030-01-01T00:00:00.000Z" },
    });
    const bad = await call(
      "/v1/admin/plugins/github",
      send("POST", { repo: "nope" }),
    );
    expect(bad.status).toBe(400);
  });
});

describe("downloads", () => {
  test("stay on GitHub hosts and keep the token on api.github.com", async () => {
    const seen: { url: string; auth: string | null }[] = [];
    const client = new GitHubClient("secret-token", async (input, init) => {
      seen.push({
        url: input,
        auth: new Headers(init?.headers).get("authorization"),
      });
      if (input.startsWith("https://api.github.com/")) {
        return new Response(null, {
          status: 302,
          headers: { location: "https://objects.githubusercontent.com/file" },
        });
      }
      if (input.startsWith("https://objects.githubusercontent.com/")) {
        return new Response(null, {
          status: 302,
          headers: { location: "https://evil.example.com/file" },
        });
      }
      throw new Error(`unexpected ${input}`);
    });
    await expect(
      client.download(
        "https://api.github.com/repos/a/b/releases/assets/1",
        path.join(root, "evil.tgz"),
        { maxBytes: 1000, slug: "a/b" },
      ),
    ).rejects.toThrow(/evil\.example\.com/);
    expect(seen).toEqual([
      {
        url: "https://api.github.com/repos/a/b/releases/assets/1",
        auth: "Bearer secret-token",
      },
      { url: "https://objects.githubusercontent.com/file", auth: null },
    ]);
  });

  test("stop past the size limit", async () => {
    const client = new GitHubClient(
      null,
      async () => new Response("x".repeat(2000)),
    );
    await expect(
      client.download(
        "https://github.com/a/b/x.tgz",
        path.join(root, "big.tgz"),
        {
          maxBytes: 1000,
          slug: "a/b",
        },
      ),
    ).rejects.toThrow(/larger than/);
    expect(existsSync(path.join(root, "big.tgz"))).toBe(false);
  });
});

describe("hand-placed plugins", () => {
  const dropIn = (folder: string, manifest: unknown) => {
    const dir = path.join(dataDir, "plugins", folder);
    mkdirSync(dir, { recursive: true });
    writeFileSync(path.join(dir, "plugin.json"), JSON.stringify(manifest));
    cpSync(protocolSource, path.join(dir, "protocol.ts"));
    writeFileSync(
      path.join(dir, "main.ts"),
      `import { runPlugin } from "./protocol";\nawait runPlugin({ health: () => ({ status: "healthy" }) });\n`,
    );
  };

  test("a rescan picks up new folders and explains broken ones", async () => {
    dropIn("by-hand", {
      id: "by-hand",
      name: "By Hand",
      command: ["bun", "main.ts"],
    });
    dropIn("_template", { id: "template-x", command: ["bun", "main.ts"] });
    mkdirSync(path.join(dataDir, "plugins", "broken"), { recursive: true });
    writeFileSync(
      path.join(dataDir, "plugins", "broken", "plugin.json"),
      "{ nope",
    );
    const response = (await (
      await call("/v1/admin/plugins/rescan", { method: "POST" })
    ).json()) as Json;
    expect(response.changed).toContain("by-hand");
    const ids = response.plugins.map((p: Json) => p.id);
    expect(ids).toContain("by-hand");
    expect(ids).not.toContain("template-x");
    expect(
      response.plugins.find((p: Json) => p.id === "by-hand"),
    ).toMatchObject({
      source: "manual",
      removable: true,
    });
    expect(response.errors).toContainEqual({
      dir: "broken",
      error: expect.stringContaining("plugin.json is not valid JSON"),
    });
    // The bundled template is never loaded either.
    expect(ids).not.toContain("example");
  });

  test("the watcher loads a dropped-in folder within seconds", async () => {
    ctx.providers.watch();
    dropIn("watched", { id: "watched", command: ["bun", "main.ts"] });
    const deadline = Date.now() + 8000;
    while (Date.now() < deadline && !ctx.providers.find("watched")) {
      await Bun.sleep(200);
    }
    expect(ctx.providers.find("watched")?.source).toBe("manual");
  }, 10_000);
});
