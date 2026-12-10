import { readdir, readFile } from "node:fs/promises";
import path from "node:path";
import { errorMessage, invalidInput } from "../http/errors";
import type { SearchType } from "../providers/types";
import { hasExpression, validateTemplates } from "./expr";
import {
  type InputSpec,
  SELECTED_PROVIDER,
  type StepSpec,
  type WorkflowDefinition,
} from "./types";

const ID = /^[a-z0-9][a-z0-9_-]{0,63}$/;

export const BUILTIN_ACTIONS = [
  "ffmpeg-transcode",
  "metadata-normalize",
  "lyrics-fetch",
  "replaygain",
  "navidrome-import",
] as const;

export type BuiltinAction = (typeof BUILTIN_ACTIONS)[number];

/** Where a validation error is, so editors can point at the line. */
interface WorkflowLocation {
  /** A top-level key. */
  key?: string;
  step?: string;
  input?: string;
}

/** A definition that does not validate. `reason` leaves out the file. */
export class WorkflowError extends Error {
  constructor(
    source: string,
    readonly reason: string,
    readonly at: WorkflowLocation = {},
  ) {
    super(`${source}: ${reason}`);
  }
}

function fail(source: string, message: string, at?: WorkflowLocation): never {
  throw new WorkflowError(source, message, at);
}

function record(value: unknown): Record<string, unknown> {
  return value && typeof value === "object" && !Array.isArray(value)
    ? (value as Record<string, unknown>)
    : {};
}

function parseInput(source: string, name: string, raw: unknown): InputSpec {
  const at = { input: name };
  if (!/^[A-Za-z_][A-Za-z0-9_]{0,63}$/.test(name)) {
    fail(source, `invalid input name ${name}`, at);
  }
  const value = record(raw);
  const type = value.type ?? "string";
  if (
    type !== "string" &&
    type !== "select" &&
    type !== "boolean" &&
    type !== "number"
  ) {
    fail(source, `input ${name} has unknown type ${String(type)}`, at);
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
      fail(source, `input ${name} has an invalid pattern`, at);
    }
    spec.pattern = value.pattern;
  }
  if (value.options_from !== undefined) {
    if (
      name !== "provider" ||
      type !== "select" ||
      !spec.required ||
      value.options_from !== "download_providers" ||
      value.options !== undefined
    ) {
      fail(
        source,
        "options_from requires a required provider select without static options",
        at,
      );
    }
    spec.optionsFrom = "download_providers";
  } else if (type === "select") {
    if (!Array.isArray(value.options) || value.options.length === 0) {
      fail(source, `select input ${name} needs options`, at);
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
      fail(source, `input ${name} has an invalid default`, at);
    }
    spec.default = def;
  }
  return spec;
}

function parseStep(source: string, raw: unknown, index: number): StepSpec {
  const value = record(raw);
  const id = typeof value.id === "string" ? value.id : `step-${index + 1}`;
  const at = { step: id };
  if (!ID.test(id)) fail(source, `invalid step id ${id}`, at);
  const uses = typeof value.uses === "string" ? value.uses.trim() : undefined;
  const run = typeof value.run === "string" ? value.run : undefined;
  if ((uses === undefined) === (run === undefined)) {
    fail(source, `step ${id} needs exactly one of uses or run`, at);
  }
  if (uses !== undefined && uses !== SELECTED_PROVIDER) {
    const [kind, name] = uses.split("/", 2);
    if (kind === "builtin") {
      if (!BUILTIN_ACTIONS.includes(name as BuiltinAction)) {
        fail(source, `step ${id} uses unknown builtin ${name}`, at);
      }
    } else if (
      kind !== "provider" ||
      !name ||
      !/^[a-z0-9][a-z0-9-]*$/.test(name)
    ) {
      fail(source, `step ${id} has an invalid uses: ${uses}`, at);
    }
  }
  if (run !== undefined && hasExpression(run)) {
    // Inputs reach shell steps only through INPUT_* environment variables.
    fail(
      source,
      `step ${id}: run commands must not contain \${{ }} expressions`,
      at,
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
    fail(source, `step ${id}: ${errorMessage(error)}`, at);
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
    fail(source, "invalid or missing id", { key: "id" });
  if (!Array.isArray(value.steps) || value.steps.length === 0) {
    fail(source, "steps must be a non-empty list", { key: "steps" });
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
    if (stepIds.has(step.id)) {
      fail(source, `duplicate step id ${step.id}`, { step: step.id });
    }
    stepIds.add(step.id);
    if (step.uses === SELECTED_PROVIDER && !inputs.provider?.optionsFrom) {
      fail(
        source,
        `step ${step.id} needs a provider input with options_from: download_providers`,
        {
          step: step.id,
        },
      );
    }
  }
  const discoveryTypes = value.discovery_types;
  if (
    discoveryTypes !== undefined &&
    (!Array.isArray(discoveryTypes) ||
      discoveryTypes.some(
        (type) => type !== "track" && type !== "album" && type !== "playlist",
      ))
  ) {
    fail(source, "discovery_types must be a list of track, album or playlist", {
      key: "discovery_types",
    });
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
    discoveryTypes: discoveryTypes as SearchType[] | undefined,
    source: origin,
  };
}

// --- Workflow files -------------------------------------------------------

/** Why a workflow file is not used; `line` is 1-based, null when unknown. */
export interface WorkflowProblem {
  message: string;
  line: number | null;
  column: number | null;
}

/** One workflow file as read from disk. */
export interface WorkflowFile {
  file: string;
  source: "preset" | "custom";
  text: string;
  /** The YAML as plain JSON; null when it does not parse. */
  document: unknown;
  /** Null when the file is broken (see `problem`). */
  definition: WorkflowDefinition | null;
  problem: WorkflowProblem | null;
}

/** Workflow files are YAML; anything else in the folders is ignored. */
export const WORKFLOW_FILE = /\.ya?ml$/i;

/** Aliases can repeat a node many times; a document stays this small. */
const MAX_DOCUMENT_NODES = 20_000;
const MAX_DOCUMENT_DEPTH = 64;

/**
 * Copies a parsed YAML value into plain JSON: aliases expanded within a
 * budget, non-finite numbers as null, `__proto__` kept as an ordinary key.
 */
export function plainDocument(value: unknown): unknown {
  let budget = MAX_DOCUMENT_NODES;
  const visit = (item: unknown, depth: number): unknown => {
    budget -= 1;
    if (budget < 0 || depth > MAX_DOCUMENT_DEPTH) {
      throw new Error("The workflow is too large or too deeply nested");
    }
    if (item === null || item === undefined) return null;
    if (typeof item === "number") return Number.isFinite(item) ? item : null;
    if (typeof item === "string" || typeof item === "boolean") return item;
    if (typeof item === "bigint") return Number(item);
    if (Array.isArray(item))
      return item.map((entry) => visit(entry, depth + 1));
    if (item instanceof Date) return item.toISOString();
    if (typeof item === "object") {
      const out: Record<string, unknown> = {};
      for (const [key, entry] of Object.entries(item)) {
        Object.defineProperty(out, key, {
          value: visit(entry, depth + 1),
          enumerable: true,
          writable: true,
          configurable: true,
        });
      }
      return out;
    }
    return String(item);
  };
  return visit(value, 0);
}

/**
 * A document as YAML: block style, two spaces, no trailing blanks, empty
 * maps and lists on their key's line. Scalars never span lines (strings
 * with line breaks are quoted), so the clean-up cannot reach into one.
 */
export function workflowYaml(document: unknown): string {
  const text = Bun.YAML.stringify(document, null, 2)
    .replace(/[ \t]+$/gm, "")
    .replace(/:\n[ \t]+(\{\}|\[\])$/gm, ": $1");
  return text.endsWith("\n") ? text : `${text}\n`;
}

/** A failure that is not only a document ending too early. */
const syntaxError = (error: unknown) => !/EOF/i.test(errorMessage(error));

/**
 * The line of a YAML syntax error. Bun's parser does not report one, so
 * this finds the shortest run of leading lines that already fails (a
 * prefix that only ends too early, "Unexpected EOF", does not count).
 */
function yamlErrorLine(text: string): number | null {
  const lines = text.split("\n");
  const fails = (count: number) => {
    try {
      Bun.YAML.parse(lines.slice(0, count).join("\n"));
      return false;
    } catch (error) {
      return syntaxError(error);
    }
  };
  if (!fails(lines.length)) return null;
  let low = 1;
  let high = lines.length;
  while (low < high) {
    const middle = Math.floor((low + high) / 2);
    if (fails(middle)) high = middle;
    else low = middle + 1;
  }
  return low;
}

const escapeRegExp = (value: string) =>
  value.replace(/[.*+?^${}()|[\]\\]/g, "\\$&");

/** The line a validation error points at, found by its key in the text. */
function locate(text: string, at: WorkflowLocation): number | null {
  const lines = text.split("\n");
  let pattern: RegExp | null = null;
  let from = 0;
  if (at.step !== undefined) {
    // `- id: fetch` or an indented `id: fetch`, never the top-level id.
    pattern = new RegExp(
      `^(?:\\s+(?:-\\s+)?|-\\s+)id\\s*:\\s*(["']?)${escapeRegExp(at.step)}\\1\\s*(?:#.*)?$`,
    );
  } else if (at.input !== undefined) {
    from = Math.max(
      0,
      lines.findIndex((line) => /^inputs\s*:/.test(line)),
    );
    pattern = new RegExp(`^\\s+(["']?)${escapeRegExp(at.input)}\\1\\s*:`);
  } else if (at.key !== undefined) {
    pattern = new RegExp(`^${escapeRegExp(at.key)}\\s*:`);
  }
  if (!pattern) return null;
  for (let index = from; index < lines.length; index++) {
    if (pattern.test(lines[index].replace(/\r$/, ""))) return index + 1;
  }
  return null;
}

/** Validates a parsed document with the same rules the engine uses. */
export function checkWorkflow(
  document: unknown,
  source: string,
  origin: "preset" | "custom",
  text: string | null,
): { definition: WorkflowDefinition | null; problem: WorkflowProblem | null } {
  try {
    return {
      definition: parseWorkflow(document, source, origin),
      problem: null,
    };
  } catch (error) {
    if (error instanceof WorkflowError) {
      return {
        definition: null,
        problem: {
          message: error.reason,
          line: text === null ? null : locate(text, error.at),
          column: null,
        },
      };
    }
    return {
      definition: null,
      problem: { message: errorMessage(error), line: null, column: null },
    };
  }
}

/** Parses and validates a workflow's YAML text. */
export function readWorkflowText(
  text: string,
  source: string,
  origin: "preset" | "custom",
): Omit<WorkflowFile, "file" | "source" | "text"> {
  let document: unknown;
  try {
    document = plainDocument(Bun.YAML.parse(text));
  } catch (error) {
    return {
      document: null,
      definition: null,
      problem: {
        message: errorMessage(error),
        line: yamlErrorLine(text),
        column: null,
      },
    };
  }
  return { document, ...checkWorkflow(document, source, origin, text) };
}

/** `file: message (line n)`, as `GET /v1/workflows` lists broken files. */
export function describeProblem(file: string, problem: WorkflowProblem) {
  const line = problem.line === null ? "" : ` (line ${problem.line})`;
  return `${file}: ${problem.message}${line}`;
}

async function readWorkflowDir(
  dir: string,
  origin: "preset" | "custom",
): Promise<WorkflowFile[]> {
  let names: string[];
  try {
    names = (await readdir(dir)).filter((f) => WORKFLOW_FILE.test(f)).sort();
  } catch {
    return [];
  }
  const files: WorkflowFile[] = [];
  for (const file of names) {
    let text: string;
    try {
      text = await readFile(path.join(dir, file), "utf8");
    } catch (error) {
      files.push({
        file,
        source: origin,
        text: "",
        document: null,
        definition: null,
        problem: { message: errorMessage(error), line: null, column: null },
      });
      continue;
    }
    files.push({
      file,
      source: origin,
      text,
      ...readWorkflowText(text, file, origin),
    });
  }
  return files;
}

/**
 * Reads built-in presets, then `${DATA_DIR}/workflows/*.yml`. A custom
 * workflow with a preset's id replaces it; of two custom files with one
 * id the later one (by name) is used and the other reported. Broken files
 * are skipped and listed in `errors`.
 */
export async function loadWorkflows(
  presetsDir: string,
  customDir: string,
): Promise<{
  workflows: Map<string, WorkflowDefinition>;
  errors: { file: string; error: string }[];
  files: WorkflowFile[];
}> {
  const files = [
    ...(await readWorkflowDir(presetsDir, "preset")),
    ...(await readWorkflowDir(customDir, "custom")),
  ];
  const lastCustom = new Map<string, string>();
  for (const entry of files) {
    if (entry.source === "custom" && entry.definition) {
      lastCustom.set(entry.definition.id, entry.file);
    }
  }
  const workflows = new Map<string, WorkflowDefinition>();
  const errors: { file: string; error: string }[] = [];
  for (const entry of files) {
    const id = entry.definition?.id;
    const winner = id === undefined ? undefined : lastCustom.get(id);
    if (
      entry.source === "custom" &&
      id !== undefined &&
      winner !== entry.file
    ) {
      entry.definition = null;
      entry.problem = {
        message: `duplicate id ${id}: ${winner} defines it too and is used`,
        line: locate(entry.text, { key: "id" }),
        column: null,
      };
    }
    if (entry.definition) {
      workflows.set(entry.definition.id, entry.definition);
    } else if (entry.problem) {
      errors.push({
        file: entry.file,
        error: describeProblem(entry.file, entry.problem),
      });
    }
  }
  return { workflows, errors, files };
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
