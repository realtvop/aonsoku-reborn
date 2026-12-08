/**
 * Tools for plugin authors, run from companion-server/:
 *
 *   bun run plugin:new <id> [--dir <folder>]
 *     Copies plugins/_template. Without --dir it goes into the running
 *     server's plugins folder (${DATA_DIR}/plugins/<id>), where it loads
 *     within seconds.
 *   bun run plugin:pack <dir> [--out <folder>]
 *     Packs <id>-<version>.tar.gz with plugin.json at its root and writes
 *     its sha256 to SHA256SUMS beside it.
 *   bun run plugin:run <dir> <method> [params-json] [--settings <json>]
 *     Starts the plugin, sends initialize and one call, prints every line
 *     the plugin sends back, and exits.
 */
import {
  cpSync,
  existsSync,
  mkdirSync,
  mkdtempSync,
  readFileSync,
  writeFileSync,
} from "node:fs";
import os from "node:os";
import path from "node:path";
import { resolveDataDir } from "../src/config";
import {
  incompatibility,
  parseManifest,
  readPluginDir,
} from "../src/providers/plugin";
import { PLUGIN_PROTOCOL_VERSION } from "../src/version";

const TEMPLATE = path.join(import.meta.dir, "..", "plugins", "_template");

function fail(message: string): never {
  console.error(message);
  process.exit(1);
}

function option(args: string[], name: string): string | null {
  const index = args.indexOf(name);
  if (index < 0) return null;
  const value = args[index + 1];
  if (!value) fail(`${name} needs a value`);
  args.splice(index, 2);
  return value;
}

function create(args: string[]) {
  const dirOption = option(args, "--dir");
  const [id] = args;
  if (!id || !/^[a-z0-9][a-z0-9-]{0,63}$/.test(id)) {
    fail("Usage: bun run plugin:new <id> [--dir <folder>] (id: a-z, 0-9, -)");
  }
  const target = dirOption
    ? path.resolve(dirOption)
    : path.join(resolveDataDir(), "plugins", id);
  if (existsSync(target)) fail(`${target} already exists`);
  cpSync(TEMPLATE, target, { recursive: true });
  const manifestFile = path.join(target, "plugin.json");
  const manifest = JSON.parse(readFileSync(manifestFile, "utf8"));
  manifest.id = id;
  manifest.name = id
    .split("-")
    .map((part) => part.charAt(0).toUpperCase() + part.slice(1))
    .join(" ");
  manifest.repository = `your-name/aonsoku-plugin-${id}`;
  writeFileSync(manifestFile, `${JSON.stringify(manifest, null, 2)}\n`);
  console.log(`Created ${target}`);
  console.log(
    dirOption
      ? "Copy or link it into the server's DATA_DIR/plugins folder, or pack it with plugin:pack."
      : "A running server loads it within a few seconds (or rescan in the app).",
  );
}

async function pack(args: string[]) {
  const out = option(args, "--out");
  const [dirArg] = args;
  if (!dirArg) fail("Usage: bun run plugin:pack <dir> [--out <folder>]");
  const dir = path.resolve(dirArg);
  const manifest = await readPluginDir(dir).catch((error) =>
    fail(
      `${dir}/plugin.json: ${error instanceof Error ? error.message : error}`,
    ),
  );
  const reason = incompatibility(manifest);
  if (reason) fail(reason);
  if (!manifest.version) fail("plugin.json needs a version to pack");
  const outDir = path.resolve(out ?? path.join(dir, "dist"));
  mkdirSync(outDir, { recursive: true });
  const name = `${manifest.id}-${manifest.version}.tar.gz`;
  const archive = path.join(outDir, name);
  const result = Bun.spawnSync(
    [
      "tar",
      "--exclude=.git",
      "--exclude=.github",
      "--exclude=./dist",
      "--exclude=*.tar.gz",
      "--exclude=*.tgz",
      "--exclude=SHA256SUMS",
      "--exclude=.DS_Store",
      "-czf",
      archive,
      "-C",
      dir,
      ".",
    ],
    { env: { ...process.env, COPYFILE_DISABLE: "1" } },
  );
  if (result.exitCode !== 0) fail(result.stderr.toString());
  const bytes = readFileSync(archive);
  if (bytes.byteLength > 100 * 1024 * 1024)
    fail(`${name} is larger than the server's 100 MB limit`);
  const sha256 = new Bun.CryptoHasher("sha256").update(bytes).digest("hex");
  const sumsFile = path.join(outDir, "SHA256SUMS");
  const lines = existsSync(sumsFile)
    ? readFileSync(sumsFile, "utf8")
        .split("\n")
        .filter((line) => line.trim() && !line.endsWith(`  ${name}`))
    : [];
  lines.push(`${sha256}  ${name}`);
  writeFileSync(sumsFile, `${lines.join("\n")}\n`);
  console.log(`${archive}\nsha256 ${sha256}`);
}

async function run(args: string[]) {
  const settingsJson = option(args, "--settings");
  const [dirArg, method, paramsJson] = args;
  if (!dirArg || !method) {
    fail(
      "Usage: bun run plugin:run <dir> <method> [params-json] [--settings <json>]",
    );
  }
  const dir = path.resolve(dirArg);
  const manifest = parseManifest(
    JSON.parse(readFileSync(path.join(dir, "plugin.json"), "utf8")),
  );
  const parse = (text: string | undefined, what: string) => {
    if (!text) return {};
    try {
      return JSON.parse(text) as Record<string, unknown>;
    } catch {
      fail(`${what} is not valid JSON`);
    }
  };
  const params = parse(paramsJson, "params");
  const settings = parse(settingsJson ?? undefined, "--settings");
  const scratch = mkdtempSync(path.join(os.tmpdir(), `plugin-${manifest.id}-`));
  const dataDir = path.join(scratch, "data");
  mkdirSync(dataDir);
  if (method === "download" && params.workDir === undefined) {
    params.workDir = path.join(scratch, "work");
    mkdirSync(params.workDir as string);
  }
  const env: Record<string, string> = {
    PATH: process.env.PATH ?? "",
    HOME: process.env.HOME ?? "",
    AONSOKU_PLUGIN_ID: manifest.id,
    AONSOKU_PLUGIN_DATA_DIR: dataDir,
  };
  for (const name of manifest.env) {
    const value = process.env[name];
    if (value !== undefined) env[name] = value;
  }
  const child = Bun.spawn(manifest.command, {
    cwd: dir,
    env,
    stdin: "pipe",
    stdout: "pipe",
    stderr: "inherit",
  });
  const write = (message: unknown) => {
    child.stdin.write(`${JSON.stringify(message)}\n`);
    child.stdin.flush();
  };
  write({
    id: 0,
    method: "initialize",
    params: { protocolVersion: PLUGIN_PROTOCOL_VERSION, dataDir, settings },
  });
  write({ id: 1, method, params });
  const timer = setTimeout(() => {
    console.error("No reply after 120 s");
    child.kill();
    process.exit(1);
  }, 120_000);
  let code = 1;
  const decoder = new TextDecoder();
  let buffer = "";
  outer: for await (const chunk of child.stdout) {
    buffer += decoder.decode(chunk, { stream: true });
    let newline = buffer.indexOf("\n");
    while (newline >= 0) {
      const line = buffer.slice(0, newline).trim();
      buffer = buffer.slice(newline + 1);
      newline = buffer.indexOf("\n");
      if (!line) continue;
      let message: Record<string, unknown>;
      try {
        message = JSON.parse(line);
      } catch {
        console.log(`(not JSON, the server would ignore it) ${line}`);
        continue;
      }
      console.log(JSON.stringify(message, null, 2));
      if (message.id === 1) {
        code = message.error ? 1 : 0;
        break outer;
      }
    }
  }
  clearTimeout(timer);
  child.stdin.end();
  child.kill();
  if (method === "download") console.error(`work directory: ${params.workDir}`);
  process.exit(code);
}

const [command, ...rest] = process.argv.slice(2);
switch (command) {
  case "new":
    create(rest);
    break;
  case "pack":
    await pack(rest);
    break;
  case "run":
    await run(rest);
    break;
  default:
    fail("Usage: bun scripts/plugin.ts new|pack|run …");
}
