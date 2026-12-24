import { afterAll, describe, expect, test } from "bun:test";
import {
  cpSync,
  existsSync,
  mkdirSync,
  mkdtempSync,
  readdirSync,
  readFileSync,
  rmSync,
  writeFileSync,
} from "node:fs";
import os from "node:os";
import path from "node:path";
import { createApp } from "../src/app";
import { type Context, createContext } from "../src/bootstrap";
import { loadConfig } from "../src/config";

// biome-ignore lint/suspicious/noExplicitAny: loosely typed JSON responses in tests
type Json = any;

const root = mkdtempSync(path.join(os.tmpdir(), "companion-changes-"));
const dataDir = path.join(root, "data");
const pluginsDir = path.join(dataDir, "plugins");
const protocolSource = path.join(
  import.meta.dir,
  "..",
  "plugins",
  "yt-dlp",
  "src",
  "protocol.ts",
);
mkdirSync(pluginsDir, { recursive: true });

const manifest = (id: string, version: string) => ({
  id,
  name: id,
  version,
  command: ["bun", "main.ts"],
  settings: [{ key: "greeting", type: "string", label: "Greeting" }],
  actions: [{ id: "which", label: "Which" }],
});

/**
 * A plugin folder whose `which` action answers `build`, so a test can tell
 * which code runs whatever its manifest says. `crash` exits at once.
 */
function writePlugin(
  dir: string,
  plugin: Record<string, unknown>,
  build: string,
  options: { crash?: boolean } = {},
) {
  mkdirSync(dir, { recursive: true });
  writeFileSync(path.join(dir, "plugin.json"), JSON.stringify(plugin));
  cpSync(protocolSource, path.join(dir, "protocol.ts"));
  writeFileSync(
    path.join(dir, "main.ts"),
    options.crash
      ? "process.exit(3);\n"
      : `import { runPlugin } from "./protocol";
await runPlugin({
  health: () => ({ status: "healthy", message: ${JSON.stringify(build)} }),
  action: () => ({ ok: true, message: ${JSON.stringify(build)} }),
});
`,
  );
}

function pack(plugin: Record<string, unknown>, build: string): Uint8Array {
  const dir = path.join(root, "build", `${build}-${Math.random()}`);
  writePlugin(dir, plugin, build);
  const out = `${dir}.tar.gz`;
  const result = Bun.spawnSync(["tar", "-czf", out, "-C", dir, "."]);
  if (result.exitCode !== 0) throw new Error(result.stderr.toString());
  return new Uint8Array(readFileSync(out));
}

const config = loadConfig({
  DATA_DIR: dataDir,
  COMPANION_TOKEN: "test-token",
  PYTHON_BIN: path.join(root, "no-python"),
  YTDLP_BIN: path.join(root, "no-yt-dlp"),
  PATH: process.env.PATH,
  HOME: process.env.HOME,
});

/** What the next swap does at a step: fail it, or stop there for good. */
let atStep: ((step: string) => void | Promise<void>) | null = null;

async function start() {
  const ctx = await createContext(config, {
    background: false,
    busyWaitMs: 200,
    pluginStep: (step) => atStep?.(step),
  });
  return { ctx, app: createApp(ctx) };
}

let current: { ctx: Context; app: ReturnType<typeof createApp> } =
  await start();
const stopped: Context[] = [];

afterAll(() => {
  current.ctx.dispose();
  for (const ctx of stopped) ctx.dispose();
  rmSync(root, { recursive: true, force: true });
});

const call = (url: string, init: RequestInit = {}) =>
  current.app.fetch(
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
const upload = (bytes: Uint8Array, query = "") =>
  call(`/v1/admin/plugins${query}`, {
    method: "POST",
    headers: { "Content-Type": "application/gzip" },
    body: bytes,
  });
const which = async (id: string) =>
  (
    (await (
      await call(`/v1/admin/plugins/${id}/actions/which`, { method: "POST" })
    ).json()) as Json
  ).message;
const plugin = async (id: string) =>
  ((await (await call("/v1/admin/plugins")).json()) as Json).plugins.find(
    (p: Json) => p.id === id,
  );
const rescan = async () =>
  (await (
    await call("/v1/admin/plugins/rescan", { method: "POST" })
  ).json()) as Json;
const sources = () =>
  JSON.parse(readFileSync(path.join(dataDir, "plugin-sources.json"), "utf8"))
    .plugins;
/** What a change could leave behind: journals and hidden scratch folders. */
const leftovers = () => [
  ...readdirSync(pluginsDir).filter((name) => name.startsWith(".")),
  ...(existsSync(path.join(dataDir, "plugin-journal"))
    ? readdirSync(path.join(dataDir, "plugin-journal"))
    : []),
];

describe("reloading a folder replaced by hand", () => {
  const dir = path.join(pluginsDir, "same");
  const same = manifest("same", "1.0.0");

  test("a new build with the same plugin.json takes over", async () => {
    writePlugin(dir, same, "one");
    expect((await rescan()).changed).toContain("same");
    expect(await which("same")).toBe("one");
    rmSync(dir, { recursive: true });
    writePlugin(dir, same, "two");
    expect((await rescan()).changed).toContain("same");
    expect(await which("same")).toBe("two");
  });

  test("a build that does not start leaves the running one", async () => {
    rmSync(dir, { recursive: true });
    writePlugin(dir, same, "three", { crash: true });
    const response = await rescan();
    expect(response.changed).not.toContain("same");
    expect(response.errors).toContainEqual({
      dir: "same",
      error: expect.stringMatching(/^Reload failed: .*same 1\.0\.0 is still/),
    });
    expect(await which("same")).toBe("two");
    // A fixed build replaces it.
    rmSync(dir, { recursive: true });
    writePlugin(dir, same, "four");
    const fixed = await rescan();
    expect(fixed.changed).toContain("same");
    expect(fixed.errors).toEqual([]);
    expect(await which("same")).toBe("four");
  });

  test("a reload waits while runs download through the plugin", async () => {
    current.ctx.providers.downloadsFor = (id) =>
      id === "same" ? [{ id: "run_1", workflowName: "Fetch" }] : [];
    try {
      rmSync(dir, { recursive: true });
      writePlugin(dir, same, "five");
      expect(await current.ctx.providers.rescan()).not.toContain("same");
      expect(await which("same")).toBe("four");
    } finally {
      current.ctx.providers.downloadsFor = () => [];
    }
    expect(await current.ctx.providers.rescan()).toContain("same");
    expect(await which("same")).toBe("five");
    rmSync(dir, { recursive: true });
    await rescan();
  });
});

describe("changes that would stop a download", () => {
  test("wait for runs unless forced", async () => {
    expect(
      (await upload(pack(manifest("guarded", "1.0.0"), "g1"))).status,
    ).toBe(201);
    current.ctx.providers.downloadsFor = (id) =>
      id === "guarded" ? [{ id: "run_1", workflowName: "Fetch" }] : [];
    try {
      const attempts = [
        await call(
          "/v1/admin/plugins/guarded",
          send("PATCH", { enabled: false }),
        ),
        await call(
          "/v1/admin/plugins/guarded/settings",
          send("PUT", { values: { greeting: "hi" } }),
        ),
        await call("/v1/admin/plugins/guarded/restart", { method: "POST" }),
        await call("/v1/admin/plugins/guarded", { method: "DELETE" }),
      ];
      for (const response of attempts) {
        expect(response.status).toBe(409);
        expect(((await response.json()) as Json).error).toMatchObject({
          code: "PLUGIN_BUSY",
          details: { runs: [{ id: "run_1", workflowName: "Fetch" }] },
        });
      }
      expect(await plugin("guarded")).toMatchObject({
        enabled: true,
        values: { greeting: null },
      });

      const settings = await call(
        "/v1/admin/plugins/guarded/settings",
        send("PUT", { values: { greeting: "hi" }, force: true }),
      );
      expect(((await settings.json()) as Json).values.greeting).toBe("hi");
      const off = await call(
        "/v1/admin/plugins/guarded",
        send("PATCH", { enabled: false, force: true }),
      );
      expect(((await off.json()) as Json).enabled).toBe(false);
      const removed = await call("/v1/admin/plugins/guarded?force=true", {
        method: "DELETE",
      });
      expect(removed.status).toBe(200);
      expect(await plugin("guarded")).toBeUndefined();
    } finally {
      current.ctx.providers.downloadsFor = () => [];
    }
  });
});

describe("updates that do not finish", () => {
  test("a failed write puts back the folder, kept versions and source", async () => {
    expect((await upload(pack(manifest("steady", "1.0.0"), "s1"))).status).toBe(
      201,
    );
    const before = sources().steady;
    for (const step of ["saved", "moved", "recorded", "started"]) {
      atStep = (at) => {
        if (at === step) throw new Error(`disk full at ${step}`);
      };
      const response = await upload(
        pack(manifest("steady", "2.0.0"), "s2"),
        "?replace=true",
      );
      atStep = null;
      expect(response.status).toBe(500);
      expect(await plugin("steady")).toMatchObject({
        version: "1.0.0",
        previousVersions: [],
      });
      expect(sources().steady).toMatchObject(before);
      expect(leftovers()).toEqual([]);
      expect(await which("steady")).toBe("s1");
    }
  });

  test("a change the server did not finish is undone at the next start", async () => {
    const before = sources().steady;
    let reached: () => void = () => {};
    const stoppedThere = new Promise<void>((resolve) => {
      reached = resolve;
    });
    atStep = (at) => {
      if (at !== "recorded") return;
      reached();
      return new Promise<void>(() => {});
    };
    // Never answers: the swap stays stopped at that step.
    Promise.resolve(
      upload(pack(manifest("steady", "3.0.0"), "s3"), "?replace=true"),
    ).catch(() => {});
    await stoppedThere;
    atStep = null;
    expect(
      existsSync(path.join(dataDir, "plugin-journal", "steady.json")),
    ).toBe(true);
    // The process stops half-way: nothing of the old context runs on.
    current.ctx.dispose();
    stopped.push(current.ctx);
    current = await start();
    expect(await plugin("steady")).toMatchObject({
      version: "1.0.0",
      previousVersions: [],
    });
    expect(sources().steady).toMatchObject(before);
    expect(leftovers()).toEqual([]);
    expect(await which("steady")).toBe("s1");
  });

  test("a rollback that fails keeps the version it would bring back", async () => {
    const updated = await upload(
      pack(manifest("steady", "2.0.0"), "s2"),
      "?replace=true",
    );
    expect(updated.status).toBe(201);
    atStep = (at) => {
      if (at === "moved") throw new Error("disk full");
    };
    const response = await call(
      "/v1/admin/plugins/steady/rollback",
      send("POST", { version: "1.0.0" }),
    );
    atStep = null;
    expect(response.status).toBe(500);
    expect(await plugin("steady")).toMatchObject({
      version: "2.0.0",
      pinned: false,
      previousVersions: [{ version: "1.0.0" }],
    });
    expect(leftovers()).toEqual([]);
    const rolled = await call(
      "/v1/admin/plugins/steady/rollback",
      send("POST", { version: "1.0.0" }),
    );
    expect(rolled.status).toBe(200);
    expect(await which("steady")).toBe("s1");
  });
});

describe("shared settings", () => {
  test("reach only the plugins the owner names, until they set their own", async () => {
    const secret = (sharedWith?: string[]) => [
      { key: "cookies", type: "file", label: "Cookies", sharedWith },
    ];
    const add = (id: string, settings: unknown) => {
      const dir = path.join(pluginsDir, id);
      writePlugin(dir, { ...manifest(id, "1.0.0"), settings }, id);
      writeFileSync(
        path.join(dir, "main.ts"),
        `import { runPlugin } from "./protocol";
let cookies: unknown = null;
await runPlugin({
  initialize: ({ settings }) => {
    cookies = settings.cookies;
  },
  health: () => ({ status: "healthy", message: "" }),
  action: async () => ({
    ok: true,
    message: typeof cookies === "string" ? await Bun.file(cookies).text() : "none",
  }),
});
`,
      );
    };
    add("owner", secret(["friend"]));
    add("friend", secret());
    add(
      "stranger",
      secret(["friend"]).map(({ key, type }) => ({ key, type })),
    );
    await rescan();
    const save = async (id: string, content: string | null) =>
      expect(
        (
          await call(
            `/v1/admin/plugins/${id}/settings`,
            send("PUT", { values: { cookies: content && { content } } }),
          )
        ).status,
      ).toBe(200);
    expect(await which("friend")).toBe("none");
    await save("owner", "from the owner");
    expect(await which("friend")).toBe("from the owner");
    expect(await which("stranger")).toBe("none");
    await save("friend", "its own");
    expect(await which("friend")).toBe("its own");
    await save("friend", null);
    await save("owner", null);
    expect(await which("friend")).toBe("none");
  });
});

describe("health", () => {
  test("a problem the plugin reports outlasts its working calls", async () => {
    const dir = path.join(pluginsDir, "limping");
    writePlugin(
      dir,
      { ...manifest("limping", "1.0.0"), capabilities: { search: true } },
      "limping",
    );
    writeFileSync(
      path.join(dir, "main.ts"),
      `import { runPlugin } from "./protocol";
await runPlugin({
  health: () => ({ status: "degraded", message: "Signed out" }),
  search: () => ({ items: [] }),
});
`,
    );
    await rescan();
    const search = await call(
      "/v1/discovery/search?q=anything&providers=limping",
    );
    expect(((await search.json()) as Json).providerErrors).toEqual([]);
    expect(await plugin("limping")).toMatchObject({
      status: "degraded",
      message: "Signed out",
    });
  });
});
