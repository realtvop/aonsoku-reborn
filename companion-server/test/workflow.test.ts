// biome-ignore-all lint/suspicious/noTemplateCurlyInString: workflow expressions use ${{ }}
import { describe, expect, test } from "bun:test";
import path from "node:path";
import { renderNamingTemplate } from "../src/workflow/naming";
import {
  loadWorkflows,
  parseWorkflow,
  resolveInputs,
} from "../src/workflow/schema";

const base = {
  id: "demo",
  name: "Demo",
  inputs: {
    url: { type: "string", label: "URL", required: true, pattern: "^https://" },
    quality: { type: "select", options: ["alac", "aac"], default: "alac" },
    auto_import: { type: "boolean", default: false },
    count: { type: "number" },
  },
  steps: [
    {
      id: "fetch",
      uses: "provider/apple-music",
      with: { url: "${{ inputs.url }}" },
    },
    {
      id: "import",
      uses: "builtin/navidrome-import",
      if: "${{ inputs.auto_import == true }}",
    },
  ],
};

describe("workflow definitions", () => {
  test("parses inputs, steps and concurrency", () => {
    const workflow = parseWorkflow(
      {
        ...base,
        concurrency: { group: "am", max_parallel: 2 },
        requires: { services: ["w"] },
      },
      "demo.yml",
      "custom",
    );
    expect(workflow.steps.map((s) => s.id)).toEqual(["fetch", "import"]);
    expect(workflow.concurrency).toEqual({ group: "am", maxParallel: 2 });
    expect(workflow.requires.services).toEqual(["w"]);
    expect(workflow.inputs.quality.options).toEqual(["alac", "aac"]);
  });

  test("rejects unsafe or invalid definitions", () => {
    const bad = (patch: Record<string, unknown>) => () =>
      parseWorkflow({ ...base, ...patch }, "bad.yml", "custom");
    expect(bad({ id: "Bad Id" })).toThrow();
    expect(bad({ steps: [] })).toThrow();
    expect(bad({ steps: [{ id: "x", uses: "builtin/rm-rf" }] })).toThrow();
    expect(
      bad({ steps: [{ id: "x", uses: "provider/a", run: "ls" }] }),
    ).toThrow();
    expect(
      bad({ steps: [{ id: "x", run: "echo ${{ inputs.url }}" }] }),
    ).toThrow(/must not contain/);
    expect(
      bad({
        steps: [
          { id: "x", uses: "provider/a" },
          { id: "x", uses: "provider/b" },
        ],
      }),
    ).toThrow(/duplicate/);
    expect(
      bad({
        steps: [
          { id: "x", uses: "provider/a", with: { u: "${{ inputs.( }}" } },
        ],
      }),
    ).toThrow();
  });

  test("validates and coerces trigger inputs", () => {
    const workflow = parseWorkflow(base, "demo.yml", "custom");
    expect(
      resolveInputs(workflow, {
        url: "https://a",
        auto_import: "true",
        count: "3",
      }),
    ).toEqual({
      url: "https://a",
      quality: "alac",
      auto_import: true,
      count: 3,
    });
    expect(() => resolveInputs(workflow, {})).toThrow();
    expect(() => resolveInputs(workflow, { url: "http://a" })).toThrow();
    expect(() =>
      resolveInputs(workflow, { url: "https://a", quality: "mp3" }),
    ).toThrow();
    expect(() =>
      resolveInputs(workflow, { url: "https://a", extra: 1 }),
    ).toThrow();
  });

  test("built-in presets load cleanly", async () => {
    const { workflows, errors } = await loadWorkflows(
      path.join(import.meta.dir, "..", "presets"),
      path.join(import.meta.dir, "missing"),
    );
    expect(errors).toEqual([]);
    expect(workflows.has("yt-dlp-standard")).toBe(true);
  });
});

describe("naming template", () => {
  const template = "{albumArtist}/{album}/{disc}{track} - {title}";
  test("renders the default layout", () => {
    expect(
      renderNamingTemplate(
        template,
        {
          title: "Instant Crush",
          artist: "Daft Punk",
          album: "Random Access Memories",
          trackNumber: 5,
          discNumber: 1,
        },
        ".M4A",
        "fallback",
      ),
    ).toBe("Daft Punk/Random Access Memories/05 - Instant Crush.m4a");
  });

  test("handles discs, missing tracks and hostile values", () => {
    expect(
      renderNamingTemplate(
        template,
        { title: "T", artist: "A", album: "B", trackNumber: 2, discNumber: 2 },
        "flac",
        "f",
      ),
    ).toBe("A/B/2-02 - T.flac");
    expect(renderNamingTemplate(template, { title: "Only" }, ".mp3", "f")).toBe(
      "Unknown Artist/Unknown Album/Only.mp3",
    );
    const evil = renderNamingTemplate(
      template,
      { title: "../../etc", artist: "a/b", album: ".." },
      ".mp3",
      "f",
    );
    expect(evil).toBe("a_b/Unknown/_.._etc.mp3");
    expect(evil.split("/").some((part) => part === ".." || part === ".")).toBe(
      false,
    );
  });
});
