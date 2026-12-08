import type {
  CompanionWorkflowFile,
  CompanionWorkflowStepType,
} from "@aonsoku/core/companion-shared";

/**
 * Workflow documents for the web editors: the parsed YAML as JSON, edited
 * without a YAML library (the server converts both ways). Every edit keeps
 * the keys the editors do not know.
 */

export type WorkflowDocument = Record<string, unknown>;

/** Names the API creates (`PUT /v1/admin/workflows/custom/:file`). */
export const WORKFLOW_FILE_NAME = /^[A-Za-z0-9][A-Za-z0-9._-]{0,99}\.ya?ml$/;
/** Workflow and step ids. */
export const WORKFLOW_ID = /^[a-z0-9][a-z0-9_-]{0,63}$/;

export function isPlainObject(value: unknown): value is WorkflowDocument {
  return (
    typeof value === "object" &&
    value !== null &&
    !Array.isArray(value) &&
    Object.getPrototypeOf(value) === Object.prototype
  );
}

export function asObject(value: unknown): WorkflowDocument {
  return isPlainObject(value) ? value : {};
}

/** The key order the server's canonical YAML and the presets use. */
export const ROOT_KEYS = [
  "id",
  "name",
  "description",
  "version",
  "inputs",
  "requires",
  "concurrency",
  "steps",
];
export const INPUT_KEYS = [
  "type",
  "label",
  "description",
  "required",
  "pattern",
  "options",
  "default",
];
export const STEP_KEYS = [
  "id",
  "name",
  "if",
  "continue_on_error",
  "timeout_minutes",
  "uses",
  "run",
  "with",
];

/**
 * The object with `key` set, or removed for `undefined`. A key it already
 * has keeps its place; a new one goes where `order` puts it among the
 * known keys. `Object.fromEntries` keeps a `__proto__` key an own key.
 */
export function setKey(
  object: WorkflowDocument,
  key: string,
  value: unknown,
  order: readonly string[],
): WorkflowDocument {
  const entries = Object.entries(object);
  if (value === undefined) {
    return Object.fromEntries(entries.filter(([name]) => name !== key));
  }
  const at = entries.findIndex(([name]) => name === key);
  if (at >= 0) {
    entries[at] = [key, value];
    return Object.fromEntries(entries);
  }
  const rank = order.indexOf(key);
  const before =
    rank < 0 ? -1 : entries.findIndex(([name]) => order.indexOf(name) > rank);
  if (before < 0) entries.push([key, value]);
  else entries.splice(before, 0, [key, value]);
  return Object.fromEntries(entries);
}

// --- The form's model -------------------------------------------------------

let nextUid = 1;
const uid = () => nextUid++;

/**
 * A key of a map (an input, a `with:` value) as a row, so it can be
 * renamed while typing without losing its place or its identity.
 */
export interface MapRow {
  uid: number;
  key: string;
  value: unknown;
}

export interface StepModel {
  uid: number;
  /** The step as written; `with` is taken from `rows`. */
  value: unknown;
  rows: MapRow[];
}

/** The form's view of a document; `toDocument` gives it back. */
export interface WorkflowModel {
  root: WorkflowDocument;
  inputs: MapRow[];
  steps: StepModel[];
}

function rowsOf(value: unknown): MapRow[] {
  return Object.entries(asObject(value)).map(([key, entry]) => ({
    uid: uid(),
    key,
    value: entry,
  }));
}

export function newRow(key: string, value: unknown): MapRow {
  return { uid: uid(), key, value };
}

export function newStep(value: WorkflowDocument): StepModel {
  return { uid: uid(), value, rows: rowsOf(value.with) };
}

export function toModel(document: WorkflowDocument): WorkflowModel {
  const steps = Array.isArray(document.steps) ? document.steps : [];
  return {
    root: document,
    inputs: rowsOf(document.inputs),
    steps: steps.map((step) => ({
      uid: uid(),
      value: step,
      rows: rowsOf(asObject(step).with),
    })),
  };
}

/**
 * A map from its rows. One that was not a map stays as written until it
 * gets a row.
 */
function mapValue(rows: readonly MapRow[], original: unknown) {
  if (rows.length === 0 && !isPlainObject(original)) return original;
  return Object.fromEntries(rows.map((row) => [row.key, row.value]));
}

function stepValue(step: StepModel): unknown {
  if (!isPlainObject(step.value)) return step.value;
  return setKey(
    step.value,
    "with",
    mapValue(step.rows, step.value.with),
    STEP_KEYS,
  );
}

export function toDocument(model: WorkflowModel): WorkflowDocument {
  let document = model.root;
  document = setKey(
    document,
    "inputs",
    mapValue(model.inputs, document.inputs),
    ROOT_KEYS,
  );
  const steps =
    model.steps.length === 0 && !Array.isArray(document.steps)
      ? document.steps
      : model.steps.map(stepValue);
  return setKey(document, "steps", steps, ROOT_KEYS);
}

/** What is wrong with a row's key: empty, or already used before it. */
export function rowProblem(
  rows: readonly MapRow[],
  index: number,
): "empty" | "taken" | null {
  const key = rows[index]?.key ?? "";
  if (key.trim() === "") return "empty";
  return rows.findIndex((row) => row.key === key) < index ? "taken" : null;
}

/** Keys the form cannot turn into a document without losing a value. */
export function modelHasProblems(model: WorkflowModel) {
  const bad = (rows: readonly MapRow[]) =>
    rows.some((_row, index) => rowProblem(rows, index) !== null);
  return bad(model.inputs) || model.steps.some((step) => bad(step.rows));
}

/** The first `prefix`, `prefix_2`, … that `taken` does not have. */
export function freeName(
  prefix: string,
  taken: (name: string) => boolean,
  separator = "_",
) {
  if (!taken(prefix)) return prefix;
  for (let index = 2; ; index++) {
    const name = `${prefix}${separator}${index}`;
    if (!taken(name)) return name;
  }
}

// --- Files and ids ----------------------------------------------------------

export const fileStem = (file: string) => file.replace(/\.ya?ml$/i, "");

/** A workflow id made from a file name or another id. */
export function idFrom(text: string) {
  return text
    .toLowerCase()
    .replace(/[^a-z0-9_-]+/g, "-")
    .replace(/^[^a-z0-9]+/, "")
    .slice(0, 64);
}

/** Whether a new custom file would clash with one (names differ in case). */
export function customFileTaken(
  files: readonly CompanionWorkflowFile[],
  name: string,
) {
  const lower = name.toLowerCase();
  return files.some(
    (file) => file.source === "custom" && file.file.toLowerCase() === lower,
  );
}

export function customIdTaken(
  files: readonly CompanionWorkflowFile[],
  id: string,
) {
  return files.some((file) => file.source === "custom" && file.id === id);
}

/** A free custom file name: `<stem>.yml`, else `<stem>-2.yml`, … */
export function freeFileName(
  files: readonly CompanionWorkflowFile[],
  stem: string,
) {
  return `${freeName(stem, (name) => customFileTaken(files, `${name}.yml`), "-")}.yml`;
}

// --- YAML text --------------------------------------------------------------

const PLAIN = /^[A-Za-z][A-Za-z0-9_./-]*$/;
const RESERVED = /^(?:true|false|null|yes|no|on|off|y|n)$/i;

/** A string as a YAML scalar: plain when that is safe, else quoted. */
export function yamlString(value: string) {
  return PLAIN.test(value) && !RESERVED.test(value)
    ? value
    : JSON.stringify(value);
}

/** The YAML with its top-level `id:` set, comments and layout kept. */
export function yamlWithId(yaml: string, id: string) {
  const line = `id: ${yamlString(id)}`;
  const existing = /^(["']?)id\1[ \t]*:.*$/m;
  return existing.test(yaml)
    ? yaml.replace(existing, line)
    : `${line}\n${yaml}`;
}

/**
 * A new workflow: one text input `url` and one download step with the
 * first provider that can download, if there is one. The YAML and the
 * document say the same.
 */
export function workflowTemplate(
  id: string,
  name: string,
  stepTypes: readonly CompanionWorkflowStepType[],
): { yaml: string; document: WorkflowDocument } {
  const uses = stepTypes.find((type) => type.kind === "provider")?.uses ?? "";
  // A workflow expression, written so it is not read as a template.
  const url = `$\{{ inputs.url }}`;
  const document: WorkflowDocument = {
    id,
    name,
    inputs: { url: { type: "string", label: "URL", required: true } },
    steps: [{ id: "fetch", uses, with: { url } }],
  };
  const yaml = [
    `id: ${yamlString(id)}`,
    `name: ${yamlString(name)}`,
    "inputs:",
    "  url:",
    "    type: string",
    "    label: URL",
    "    required: true",
    "steps:",
    "  - id: fetch",
    `    uses: ${yamlString(uses)}`,
    "    with:",
    `      url: ${JSON.stringify(url)}`,
    "",
  ].join("\n");
  return { yaml, document };
}
