import { describe, expect, test } from "bun:test";
import { readFileSync } from "node:fs";
import path from "node:path";
import { incompatibility, parseManifest } from "../src/providers/plugin";

const plugins = path.join(import.meta.dir, "..", "plugins");
const read = (file: string) => readFileSync(path.join(plugins, file), "utf8");
const schema = JSON.parse(
  readFileSync(path.join(import.meta.dir, "..", "plugin.schema.json"), "utf8"),
);

describe("plugin template and schema", () => {
  test("the template's protocol runtime is the reference one", () => {
    for (const copy of ["_template", "ytmusic"]) {
      expect(read(`${copy}/src/protocol.ts`)).toBe(
        read("yt-dlp/src/protocol.ts"),
      );
    }
  });

  test("the shipped manifests load and only use schema fields", () => {
    for (const plugin of ["_template", "yt-dlp", "ytmusic"]) {
      const file = `${plugin}/plugin.json`;
      const raw = JSON.parse(read(file));
      const manifest = parseManifest(raw);
      expect(incompatibility(manifest)).toBeNull();
      for (const key of Object.keys(raw)) {
        expect(schema.properties).toHaveProperty(key);
      }
      for (const key of Object.keys(raw.capabilities)) {
        expect(schema.properties.capabilities.properties).toHaveProperty(key);
      }
      for (const setting of raw.settings ?? []) {
        for (const key of Object.keys(setting)) {
          expect(schema.$defs.setting.properties).toHaveProperty(key);
        }
      }
    }
  });

  test("server secrets are never passed to plugins", () => {
    const manifest = parseManifest({
      id: "x",
      command: ["x"],
      env: [
        "YTDLP_BIN",
        "COMPANION_TOKEN",
        "GITHUB_TOKEN",
        "NAVIDROME_PASSWORD",
        "DATA_DIR",
      ],
    });
    expect(manifest.env).toEqual(["YTDLP_BIN"]);
  });
});
