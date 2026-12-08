import { readdir, readFile } from "node:fs/promises";
import path from "node:path";
import { errorMessage, invalidInput } from "../http/errors";
import { logger } from "../log";
import { hasExpression, validateTemplates } from "./expr";
import type { InputSpec, StepSpec, WorkflowDefinition } from "./types";

const log = logger("workflows");
const ID = /^[a-z0-9][a-z0-9_-]{0,63}$/;

export const BUILTIN_ACTIONS = [
  "ffmpeg-transcode",
  "metadata-normalize",
  "lyrics-fetch",
  "replaygain",
  "navidrome-import",
] as const;

export type BuiltinAction = (typeof BUILTIN_ACTIONS)[number];

function fail(source: string, message: string): never {
  throw new Error(`${source}: ${message}`);
}

function record(value: unknown): Record<string, unknown> {
  return value && typeof value === "object" && !Array.isArray(value)
    ? (value as Record<string, unknown>)
    : {};
}

function parseInput(source: string, name: string, raw: unknown): InputSpec {
  if (!/^[A-Za-z_][A-Za-z0-9_]{0,63}$/.test(name)) {
    fail(source, `invalid input name ${name}`);
  }
  const value = record(raw);
  const type = value.type ?? "string";
  if (
    type !== "string" &&
    type !== "select" &&
    type !== "boolean" &&
    type !== "number"
  ) {
    fail(source, `input ${name} has unknown type ${String(type)}`);
  }
  const spec: InputSpec = {
    type,
    label: typeof value.label === "string" ? value.label : name,
    required: value.required === true,
  };
  if (typeof value.description === "string")
    spec.description = value.description;
  if (typeof value.pattern === "string") {
    try {
      new RegExp(value.pattern);
    } catch {
      fail(source, `input ${name} has an invalid pattern`);
    }
    spec.pattern = value.pattern;
  }
  if (type === "select") {
    if (!Array.isArray(value.options) || value.options.length === 0) {
      fail(source, `select input ${name} needs options`);
    }
    spec.options = value.options.map(String);
  }
  if (value.default !== undefined) {
    const def = value.default;
    if (
      typeof def !== "string" &&
      typeof def !== "number" &&
      typeof def !== "boolean"
    ) {
      fail(source, `input ${name} has an invalid default`);
    }
    spec.default = def;
  }
  return spec;
}

function parseStep(source: string, raw: unknown, index: number): StepSpec {
  const value = record(raw);
  const id = typeof value.id === "string" ? value.id : `step-${index + 1}`;
  if (!ID.test(id)) fail(source, `invalid step id ${id}`);
  const uses = typeof value.uses === "string" ? value.uses.trim() : undefined;
  const run = typeof value.run === "string" ? value.run : undefined;
  if ((uses === undefined) === (run === undefined)) {
    fail(source, `step ${id} needs exactly one of uses or run`);
  }
  if (uses !== undefined) {
    const [kind, name] = uses.split("/", 2);
    if (kind === "builtin") {
      if (!BUILTIN_ACTIONS.includes(name as BuiltinAction)) {
        fail(source, `step ${id} uses unknown builtin ${name}`);
      }
    } else if (
      kind !== "provider" ||
      !name ||
      !/^[a-z0-9][a-z0-9-]*$/.test(name)
    ) {
      fail(source, `step ${id} has an invalid uses: ${uses}`);
    }
  }
  if (run !== undefined && hasExpression(run)) {
    // Inputs reach shell steps only through INPUT_* environment variables.
    fail(
      source,
      `step ${id}: run commands must not contain \${{ }} expressions`,
    );
  }
  const withValue = record(value.with);
  const check = (item: unknown) => {
    if (typeof item === "string") validateTemplates(item);
    else if (item && typeof item === "object")
      Object.values(item).forEach(check);
  };
  try {
    check(withValue);
    if (typeof value.if === "string") {
      const inner = /^\s*\$\{\{([\s\S]*)\}\}\s*$/.exec(value.if);
      validateTemplates(inner ? value.if : `\${{ ${value.if} }}`);
    }
  } catch (error) {
    fail(source, `step ${id}: ${errorMessage(error)}`);
  }
  const timeout = Number(value.timeout_minutes);
  return {
    id,
    name: typeof value.name === "string" ? value.name : id,
    uses,
    run,
    with: withValue,
    if: typeof value.if === "string" ? value.if : undefined,
    continueOnError: value.continue_on_error === true,
    timeoutMinutes: Number.isFinite(timeout) && timeout > 0 ? timeout : null,
  };
}

export function parseWorkflow(
  raw: unknown,
  source: string,
  origin: "preset" | "custom",
): WorkflowDefinition {
  const value = record(raw);
  const id = value.id;
  if (typeof id !== "string" || !ID.test(id))
    fail(source, "invalid or missing id");
  if (!Array.isArray(value.steps) || value.steps.length === 0) {
    fail(source, "steps must be a non-empty list");
  }
  const inputs: Record<string, InputSpec> = {};
  for (const [name, spec] of Object.entries(record(value.inputs))) {
    inputs[name] = parseInput(source, name, spec);
  }
  const steps = value.steps.map((step, index) =>
    parseStep(source, step, index),
  );
  const stepIds = new Set<string>();
  for (const step of steps) {
    if (stepIds.has(step.id)) fail(source, `duplicate step id ${step.id}`);
    stepIds.add(step.id);
  }
  const requires = record(value.requires);
  const services = Array.isArray(requires.services)
    ? requires.services.filter((s): s is string => typeof s === "string")
    : [];
  const concurrency = record(value.concurrency);
  return {
    id,
    name: typeof value.name === "string" ? value.name : id,
    description: typeof value.description === "string" ? value.description : "",
    version: typeof value.version === "number" ? value.version : 1,
    inputs,
    requires: { services },
    concurrency:
      typeof concurrency.group === "string"
        ? {
            group: concurrency.group,
            maxParallel: Math.max(1, Number(concurrency.max_parallel) || 1),
          }
        : null,
    steps,
    source: origin,
  };
}

/**
 * Loads built-in presets, then `${DATA_DIR}/workflows/*.yml`. A custom
 * workflow with a preset's id replaces it. Broken files are skipped.
 */
export async function loadWorkflows(
  presetsDir: string,
  customDir: string,
): Promise<{
  workflows: Map<string, WorkflowDefinition>;
  errors: { file: string; error: string }[];
}> {
  const workflows = new Map<string, WorkflowDefinition>();
  const errors: { file: string; error: string }[] = [];
  for (const [dir, origin] of [
    [presetsDir, "preset"],
    [customDir, "custom"],
  ] as const) {
    let files: string[] = [];
    try {
      files = (await readdir(dir)).filter((f) => /\.ya?ml$/i.test(f)).sort();
    } catch {
      continue;
    }
    for (const file of files) {
      try {
        const text = await readFile(path.join(dir, file), "utf8");
        const workflow = parseWorkflow(Bun.YAML.parse(text), file, origin);
        workflows.set(workflow.id, workflow);
      } catch (error) {
        errors.push({ file, error: errorMessage(error) });
        log.warn(`skipping workflow ${file}: ${errorMessage(error)}`);
      }
    }
  }
  return { workflows, errors };
}

/** Validates and coerces trigger inputs against a workflow's schema. */
export function resolveInputs(
  workflow: WorkflowDefinition,
  given: Record<string, unknown>,
): Record<string, string | number | boolean | null> {
  const out: Record<string, string | number | boolean | null> = {};
  const problems: Record<string, string> = {};
  for (const key of Object.keys(given)) {
    if (!Object.hasOwn(workflow.inputs, key)) problems[key] = "unknown input";
  }
  for (const [name, spec] of Object.entries(workflow.inputs)) {
    let value = Object.hasOwn(given, name) ? given[name] : undefined;
    if (value === undefined || value === null || value === "") {
      value = spec.default ?? null;
    }
    if (value === null) {
      if (spec.required) problems[name] = "required";
      out[name] = null;
      continue;
    }
    switch (spec.type) {
      case "boolean":
        if (typeof value === "boolean") out[name] = value;
        else if (value === "true" || value === "false")
          out[name] = value === "true";
        else problems[name] = "must be a boolean";
        break;
      case "number": {
        const parsed = typeof value === "number" ? value : Number(value);
        if (Number.isFinite(parsed)) out[name] = parsed;
        else problems[name] = "must be a number";
        break;
      }
      case "select":
        if (spec.options?.includes(String(value))) out[name] = String(value);
        else problems[name] = `must be one of ${spec.options?.join(", ")}`;
        break;
      default: {
        if (typeof value !== "string" && typeof value !== "number") {
          problems[name] = "must be a string";
          break;
        }
        const text = String(value);
        if (text.length > 4096) problems[name] = "is too long";
        else if (spec.pattern && !new RegExp(spec.pattern).test(text)) {
          problems[name] = "does not match the expected format";
        } else out[name] = text;
      }
    }
  }
  if (Object.keys(problems).length > 0) {
    throw invalidInput("Invalid workflow inputs", { inputs: problems });
  }
  return out;
}
