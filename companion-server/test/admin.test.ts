import { afterAll, describe, expect, test } from "bun:test";
import {
  cpSync,
  existsSync,
  mkdirSync,
  mkdtempSync,
  readFileSync,
  rmSync,
  statSync,
  symlinkSync,
  unlinkSync,
  writeFileSync,
} from "node:fs";
import os from "node:os";
import path from "node:path";
import { pluginRoot, safeEntryName } from "../src/admin/plugins";
import { createApp } from "../src/app";
import { createContext } from "../src/bootstrap";
import { loadConfig } from "../src/config";

const root = mkdtempSync(path.join(os.tmpdir(), "companion-admin-"));
const dataDir = path.join(root, "data");
const musicDir = path.join(root, "music");
mkdirSync(musicDir, { recursive: true });

// A plugin that echoes its settings back through an action.
const source = path.join(root, "src", "echo-plugin");
mkdirSync(source, { recursive: true });
cpSync(
  path.join(import.meta.dir, "..", "plugins", "yt-dlp", "src", "protocol.ts"),
  path.join(source, "protocol.ts"),
);
writeFileSync(
  path.join(source, "plugin.json"),
  JSON.stringify({
    id: "echo",
    name: "Echo",
    version: "1.0.0",
    command: ["bun", "main.ts"],
    capabilities: { search: false },
    env: ["ECHO_VISIBLE", "COMPANION_TOKEN"],
    settings: [
      { key: "greeting", type: "string", label: "Greeting" },
      { key: "token", type: "secret", label: "Token" },
      { key: "cookies", type: "file", label: "Cookies" },
    ],
    actions: [
      { id: "hello", label: "Say hello" },
      {
        id: "sign_in",
        label: "Sign in",
        inputs: [
          { key: "user", type: "string", label: "User", required: true },
          { key: "password", type: "secret", label: "Password", default: "x" },
          {
            key: "region",
            type: "select",
            label: "Region",
            options: ["us", "jp"],
            default: "us",
          },
        ],
      },
    ],
  }),
);
writeFileSync(
  path.join(source, "main.ts"),
  `import { existsSync } from "node:fs";
import { runPlugin } from "./protocol";
let settings: Record<string, unknown> = {};
await runPlugin({
  initialize: (params) => { settings = params.settings; },
  health: () => ({ status: "healthy", message: null }),
  action: (params) => params.action === "sign_in"
    ? params.context
      ? { ok: params.inputs.code === "123456", message: "signed in " + params.context.user }
      : {
          ok: false,
          message: params.inputs.user + "@" + params.inputs.region + ":" + (params.inputs.password ?? "none"),
          next: {
            message: "Enter the code",
            inputs: [{ key: "code", type: "string", label: "Code", required: true }],
            context: { user: params.inputs.user },
          },
        }
    : ({
    ok: true,
    message: [
      settings.greeting,
      typeof settings.cookies === "string" && existsSync(settings.cookies),
      process.env.ECHO_VISIBLE ?? "",
      process.env.COMPANION_TOKEN ?? "hidden",
    ].join(":"),
  }),
});
`,
);

function archive(dir: string) {
  const out = path.join(root, `${path.basename(dir)}-${Date.now()}.tar.gz`);
  const result = Bun.spawnSync([
    "tar",
    "-czf",
    out,
    "-C",
    path.dirname(dir),
    path.basename(dir),
  ]);
  if (result.exitCode !== 0) throw new Error(result.stderr.toString());
  return readFileSync(out);
}

const config = loadConfig({
  DATA_DIR: dataDir,
  MUSIC_DIR: musicDir,
  COMPANION_TOKEN: "test-token",
  PYTHON_BIN: path.join(root, "no-python"),
  YTDLP_BIN: path.join(root, "no-yt-dlp"),
  ECHO_VISIBLE: "visible",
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
  app.fetch(
    new Request(`http://companion${url}`, {
      ...init,
      headers: { ...auth, ...(init.headers ?? {}) },
    }),
  );
const send = (method: string, body: unknown) => ({
  method,
  headers: { "Content-Type": "application/json" },
  body: JSON.stringify(body),
});
const plugins = async () =>
  ((await (await call("/v1/admin/plugins")).json()) as Json).plugins as Json[];

describe("archive paths", () => {
  test("rejects traversal, absolute paths and backslashes", () => {
    expect(safeEntryName("./a/b.ts")).toBe("a/b.ts");
    expect(safeEntryName("a/")).toBeNull();
    for (const bad of ["../x", "a/../../x", "/etc/passwd", "a\\b", "C:/x"]) {
      expect(() => safeEntryName(bad)).toThrow();
    }
  });

  test("finds plugin.json at the root or in one top-level folder", () => {
    expect(pluginRoot(["plugin.json", "main.ts"])).toBe("");
    expect(pluginRoot(["p/plugin.json", "p/main.ts"])).toBe("p/");
    expect(() => pluginRoot(["a/plugin.json", "b/main.ts"])).toThrow();
  });
});

describe("plugin management", () => {
  test("the bundled yt-dlp plugin is listed and cannot be removed", async () => {
    const ytDlp = (await plugins()).find((p) => p.id === "yt-dlp");
    expect(ytDlp).toMatchObject({ source: "bundled", removable: false });
    expect(ytDlp.settings.map((s: Json) => s.key)).toContain("cookies");
    expect(
      (await call("/v1/admin/plugins/yt-dlp", { method: "DELETE" })).status,
    ).toBe(400);
  });

  test("installs, refuses a silent overwrite and replaces on request", async () => {
    const bytes = archive(source);
    const installed = await call("/v1/admin/plugins", {
      method: "POST",
      headers: { "Content-Type": "application/gzip" },
      body: bytes,
    });
    expect(installed.status).toBe(201);
    expect((await installed.json()) as Json).toMatchObject({
      source: "upload",
      location: "installed",
      removable: true,
    });
    expect(
      existsSync(path.join(dataDir, "plugins", "echo", "plugin.json")),
    ).toBe(true);
    const again = await call("/v1/admin/plugins", {
      method: "POST",
      body: bytes,
    });
    expect(again.status).toBe(409);
    const form = new FormData();
    form.set("file", new Blob([bytes]), "echo.tar.gz");
    const replaced = await call("/v1/admin/plugins?replace=true", {
      method: "POST",
      body: form,
    });
    expect(replaced.status).toBe(201);
  });

  test("refuses archives without a manifest and when install is off", async () => {
    const empty = path.join(root, "src", "empty");
    mkdirSync(empty, { recursive: true });
    writeFileSync(path.join(empty, "readme.txt"), "x");
    expect(
      (
        await call("/v1/admin/plugins", {
          method: "POST",
          body: archive(empty),
        })
      ).status,
    ).toBe(400);
    config.providers.allowPluginInstall = false;
    try {
      const response = await call("/v1/admin/plugins", {
        method: "POST",
        body: archive(source),
      });
      expect(response.status).toBe(403);
    } finally {
      config.providers.allowPluginInstall = true;
    }
  });

  test("settings reach the plugin; secrets and files never come back", async () => {
    const saved = await call(
      "/v1/admin/plugins/echo/settings",
      send("PUT", {
        values: {
          greeting: "hi",
          token: "s3cret",
          cookies: { content: "# Netscape HTTP Cookie File\n" },
        },
      }),
    );
    expect(saved.status).toBe(200);
    const text = await saved.text();
    expect(text).not.toContain("s3cret");
    expect(text).not.toContain("Netscape");
    const view = JSON.parse(text) as Json;
    expect(view.values.greeting).toBe("hi");
    expect(view.values.token).toEqual({ isSet: true });
    expect(view.values.cookies.isSet).toBe(true);
    const file = path.join(dataDir, "plugin-settings", "echo.json");
    expect(statSync(file).mode & 0o777).toBe(0o600);

    const action = (await (
      await call("/v1/admin/plugins/echo/actions/hello", { method: "POST" })
    ).json()) as Json;
    // The plugin gets ECHO_VISIBLE but never the server token.
    expect(action).toEqual({
      ok: true,
      message: "hi:true:visible:hidden",
      next: null,
    });
  });

  test("an action takes inputs and can ask for more", async () => {
    const run = async (body: unknown) => {
      const response = await call(
        "/v1/admin/plugins/echo/actions/sign_in",
        send("POST", body),
      );
      return { status: response.status, body: (await response.json()) as Json };
    };
    const view = (await plugins()).find((p) => p.id === "echo");
    const signIn = view.actions.find((a: Json) => a.id === "sign_in");
    // A secret's default never reaches the apps.
    expect(signIn.inputs.map((i: Json) => [i.key, i.default])).toEqual([
      ["user", null],
      ["password", null],
      ["region", "us"],
    ]);

    expect((await run({ inputs: {} })).status).toBe(400);
    expect((await run({ inputs: { user: "a", other: 1 } })).status).toBe(400);
    expect((await run({ inputs: { user: "a", region: "fr" } })).status).toBe(
      400,
    );

    const first = await run({ inputs: { user: "a", password: "pw" } });
    expect(first.status).toBe(200);
    expect(first.body.ok).toBe(false);
    expect(first.body.message).toBe("a@us:pw");
    expect(first.body.next.message).toBe("Enter the code");
    expect(first.body.next.inputs[0].key).toBe("code");
    // The plugin's context stays on the server.
    expect(JSON.stringify(first.body)).not.toContain("context");
    const step = first.body.next.step;

    // Follow-up fields are checked against what the plugin asked for.
    expect((await run({ step, inputs: { user: "b" } })).status).toBe(400);
    const second = await run({ step, inputs: { code: "123456" } });
    expect(second.body).toEqual({
      ok: true,
      message: "signed in a",
      next: null,
    });
    // A step answers once.
    const again = await run({ step, inputs: { code: "123456" } });
    expect(again.status).toBe(409);
    expect(again.body.error.details.reason).toBe("STEP_EXPIRED");
  });

  test("a disabled plugin stops providing", async () => {
    await call("/v1/admin/plugins/echo", send("PATCH", { enabled: false }));
    expect(ctx.providers.has("echo")).toBe(false);
    expect((await plugins()).find((p) => p.id === "echo").enabled).toBe(false);
    await call("/v1/admin/plugins/echo", send("PATCH", { enabled: true }));
    expect(ctx.providers.has("echo")).toBe(true);
  });

  test("removal deletes the plugin with its settings", async () => {
    expect(
      (await call("/v1/admin/plugins/echo", { method: "DELETE" })).status,
    ).toBe(200);
    expect(existsSync(path.join(dataDir, "plugins", "echo"))).toBe(false);
    expect(existsSync(path.join(dataDir, "plugin-settings", "echo.json"))).toBe(
      false,
    );
    expect((await plugins()).some((p) => p.id === "echo")).toBe(false);
  });

  test("a folder linked in loads, and is never moved or deleted", async () => {
    const link = path.join(dataDir, "plugins", "echo");
    symlinkSync(source, link, "dir");
    symlinkSync(
      path.join(root, "missing"),
      path.join(dataDir, "plugins", "gone"),
    );
    try {
      const rescanned = (await (
        await call("/v1/admin/plugins/rescan", { method: "POST" })
      ).json()) as Json;
      expect(rescanned.errors).toContainEqual({
        dir: "gone",
        error: "the link points at nothing",
      });
      const echo = (await plugins()).find((p) => p.id === "echo");
      expect(echo).toMatchObject({
        source: "manual",
        location: "installed",
        removable: false,
      });
      expect(ctx.providers.has("echo")).toBe(true);

      const removed = await call("/v1/admin/plugins/echo", {
        method: "DELETE",
      });
      expect(removed.status).toBe(409);
      const replaced = await call("/v1/admin/plugins?replace=true", {
        method: "POST",
        body: archive(source),
      });
      expect(replaced.status).toBe(409);
      expect(existsSync(path.join(source, "plugin.json"))).toBe(true);
      expect(existsSync(path.join(source, "main.ts"))).toBe(true);
    } finally {
      unlinkSync(link);
      unlinkSync(path.join(dataDir, "plugins", "gone"));
      await call("/v1/admin/plugins/rescan", { method: "POST" });
    }
  });
});

describe("server settings", () => {
  const setting = async (key: string) =>
    ((await (await call("/v1/admin/settings")).json()) as Json).settings.find(
      (s: Json) => s.key === key,
    );

  test("saves to settings.json and hides the password", async () => {
    const response = await call(
      "/v1/admin/settings",
      send("PATCH", {
        values: {
          "workflows.retention_hours": 5,
          "navidrome.password": "pw-123",
        },
      }),
    );
    expect(response.status).toBe(200);
    expect(await response.text()).not.toContain("pw-123");
    expect(await setting("workflows.retention_hours")).toMatchObject({
      value: 5,
      source: "app",
    });
    expect(await setting("navidrome.password")).toMatchObject({
      value: null,
      isSet: true,
    });
    expect(statSync(config.settingsFile).mode & 0o777).toBe(0o600);
    // The saved values are what the next reload reads.
    expect(loadConfig({ ...config.env }).workflows.retentionHours).toBe(5);
  });

  test("rejects unknown, out-of-range and env-locked settings", async () => {
    for (const values of [
      { "auth.tokens": ["x"] },
      { "workflows.retention_hours": 0 },
      { "modules.discovery": "yes" },
    ]) {
      const response = await call(
        "/v1/admin/settings",
        send("PATCH", { values }),
      );
      expect(response.status).toBe(400);
    }
    // MUSIC_DIR is set in the environment, so the app cannot change it.
    expect(await setting("library.music_dir")).toMatchObject({ locked: true });
    const locked = await call(
      "/v1/admin/settings",
      send("PATCH", { values: { "library.music_dir": root } }),
    );
    expect(locked.status).toBe(400);
  });

  test("null clears a saved value", async () => {
    await call(
      "/v1/admin/settings",
      send("PATCH", { values: { "workflows.retention_hours": null } }),
    );
    expect(await setting("workflows.retention_hours")).toMatchObject({
      value: 48,
      source: "default",
    });
  });
});
