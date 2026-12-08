// biome-ignore-all lint/suspicious/noTemplateCurlyInString: workflow expressions use ${{ }}
import { describe, expect, test } from "bun:test";
import {
  evaluate,
  evaluateCondition,
  interpolate,
  interpolateDeep,
  validateTemplates,
} from "../src/workflow/expr";

const context = {
  inputs: {
    url: "https://x.test/a",
    auto_import: false,
    quality: "alac",
    n: 2,
  },
  steps: { fetch: { outputs: { audio_path: "/runs/r/a.m4a" } } },
  services: { "apple-music-wrapper": { url: "http://wrapper:8080" } },
};

describe("workflow expressions", () => {
  test("reads paths, including dashed service ids", () => {
    expect(evaluate("inputs.url", context)).toBe("https://x.test/a");
    expect(evaluate("steps.fetch.outputs.audio_path", context)).toBe(
      "/runs/r/a.m4a",
    );
    expect(evaluate("services.apple-music-wrapper.url", context)).toBe(
      "http://wrapper:8080",
    );
    expect(evaluate("inputs['quality']", context)).toBe("alac");
    expect(evaluate("inputs.missing", context)).toBeUndefined();
  });

  test("never reaches prototypes", () => {
    expect(evaluate("inputs.constructor", context)).toBeUndefined();
    expect(evaluate("inputs.__proto__", context)).toBeUndefined();
    expect(evaluate("inputs.url.length", context)).toBeUndefined();
  });

  test("compares and combines", () => {
    expect(evaluate("inputs.auto_import == true", context)).toBe(false);
    expect(evaluate("inputs.auto_import == 'false'", context)).toBe(true);
    expect(evaluate("inputs.n == 2 && inputs.quality != 'aac'", context)).toBe(
      true,
    );
    expect(evaluate("!inputs.auto_import || false", context)).toBe(true);
    expect(evaluate("(inputs.missing || 'fallback')", context)).toBe(
      "fallback",
    );
  });

  test("interpolates strings and keeps whole-expression types", () => {
    expect(interpolate("${{ inputs.auto_import }}", context)).toBe(false);
    expect(
      interpolate("q=${{ inputs.quality }}/${{ inputs.n }}", context),
    ).toBe("q=alac/2");
    expect(interpolate("${{ inputs.missing }}x", context)).toBe("x");
    expect(interpolateDeep({ a: ["${{ inputs.n }}"], b: 1 }, context)).toEqual({
      a: [2],
      b: 1,
    });
  });

  test("evaluates conditions with or without the wrapper", () => {
    expect(
      evaluateCondition("${{ inputs.auto_import == true }}", context),
    ).toBe(false);
    expect(evaluateCondition("inputs.quality == 'alac'", context)).toBe(true);
  });

  test("rejects anything that is not an expression", () => {
    expect(() => evaluate("inputs.url; rm -rf /", context)).toThrow();
    expect(() => evaluate("process.exit()", context)).toThrow();
    expect(() => evaluate("'unterminated", context)).toThrow();
    expect(() => validateTemplates("${{ inputs.( }}")).toThrow();
    expect(() => validateTemplates("plain ${{ inputs.url }}")).not.toThrow();
  });
});
