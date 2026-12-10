import { mkdir, rename, rm, unlink, writeFile } from "node:fs/promises";
import path from "node:path";
import type { AppContext } from "../app";
import {
  ApiError,
  conflict,
  errorMessage,
  invalidInput,
  notFound,
} from "../http/errors";
import { logger } from "../log";
import { randomToken } from "../util/ids";
import { BUILTIN_WITH_KEYS } from "../workflow/builtins";
import {
  BUILTIN_ACTIONS,
  type BuiltinAction,
  checkWorkflow,
  plainDocument,
  readWorkflowText,
  WORKFLOW_FILE,
  type WorkflowFile,
  type WorkflowProblem,
  workflowYaml,
} from "../workflow/schema";
import {
  type RunStatus,
  SELECTED_PROVIDER,
  type WorkflowDefinition,
} from "../workflow/types";

const log = logger("admin");

type Source = "preset" | "custom";

/** A workflow file as the admin API lists it. */
export interface WorkflowFileView {
  file: string;
  source: Source;
  id: string | null;
  name: string | null;
  description: string | null;
  /** The definition in effect for its id. */
  active: boolean;
  replacesPreset: boolean;
  error: WorkflowProblem | null;
  warnings: string[];
}

/** A value `uses:` accepts, for editors. */
export interface StepType {
  uses: string;
  kind: "builtin" | "provider";
  name: string;
  /** The `with:` keys it reads; empty when the provider does not say. */
  withKeys: string[];
}

interface BusyRun {
  id: string;
  workflowId: string;
  workflowName: string;
  status: RunStatus;
}

/** Names the API creates: letters, digits, `.`, `_` and `-`. */
const NEW_FILE = /^[A-Za-z0-9][A-Za-z0-9._-]{0,99}\.ya?ml$/;

const WORKFLOW_KEYS = new Set([
  "id",
  "name",
  "description",
  "version",
  "inputs",
  "requires",
  "concurrency",
  "steps",
  "discovery_types",
]);
const STEP_KEYS = new Set([
  "id",
  "name",
  "uses",
  "run",
  "with",
  "if",
  "continue_on_error",
  "timeout_minutes",
]);
const INPUT_KEYS = new Set([
  "type",
  "label",
  "description",
  "required",
  "pattern",
  "options",
  "options_from",
  "default",
]);

function record(value: unknown): Record<string, unknown> {
  return value && typeof value === "object" && !Array.isArray(value)
    ? (value as Record<string, unknown>)
    : {};
}

const text = (value: unknown) => (typeof value === "string" ? value : null);

/** Rejects names that could leave the folder or that the loader skips. */
function checkName(file: string) {
  if (
    !file ||
    file.length > 255 ||
    /[/\\\0]/.test(file) ||
    file.startsWith(".") ||
    !WORKFLOW_FILE.test(file)
  ) {
    throw invalidInput("Workflow files are .yml or .yaml names in one folder", {
      file,
    });
  }
}

function busyError(runs: BusyRun[]) {
  const count = runs.length;
  return new ApiError(
    409,
    "WORKFLOW_BUSY",
    `${count} run${count === 1 ? " uses" : "s use"} this workflow; ${
      count === 1 ? "it keeps" : "they keep"
    } the version ${count === 1 ? "it" : "they"} started with`,
    { runs },
  );
}

async function writeAtomic(dir: string, file: string, content: string) {
  await mkdir(dir, { recursive: true });
  const temporary = path.join(dir, `.${file}.${randomToken(6)}.tmp`);
  try {
    await writeFile(temporary, content);
    await rename(temporary, path.join(dir, file));
  } catch (error) {
    await rm(temporary, { force: true });
    throw error;
  }
}

/**
 * Workflow files for the apps' editors (`/v1/admin/workflows`). Presets are
 * read-only; custom files live in `${DATA_DIR}/workflows`. Every change
 * reloads the engine's workflow list; runs already queued or running keep
 * the definition they were created with.
 */
export class WorkflowEditor {
  constructor(
    private readonly ctx: Pick<
      AppContext,
      "config" | "runs" | "providers" | "services"
    >,
  ) {}

  stepTypes(): StepType[] {
    const builtins: StepType[] = BUILTIN_ACTIONS.map((name) => ({
      uses: `builtin/${name}`,
      kind: "builtin",
      name,
      withKeys: BUILTIN_WITH_KEYS[name],
    }));
    const providers: StepType[] = this.ctx.providers
      .list()
      .filter((provider) => provider.supportsDownload)
      .sort((a, b) => a.id.localeCompare(b.id))
      .map((provider) => ({
        uses: `provider/${provider.id}`,
        kind: "provider",
        name: provider.name,
        withKeys: [],
      }));
    return [...builtins, ...providers];
  }

  #presetIds(): Set<string> {
    const ids = new Set<string>();
    for (const entry of this.ctx.runs.workflowFiles) {
      if (entry.source === "preset" && entry.definition) {
        ids.add(entry.definition.id);
      }
    }
    return ids;
  }

  /** What parses but will not work, or may surprise. */
  warnings(
    definition: WorkflowDefinition,
    document: unknown,
    file: string | null,
  ): string[] {
    const { config, providers, services, runs } = this.ctx;
    const out: string[] = [];
    const raw = record(document);
    for (const key of Object.keys(raw)) {
      if (!WORKFLOW_KEYS.has(key)) out.push(`Unknown key ${key} is ignored`);
    }
    for (const [name, spec] of Object.entries(record(raw.inputs))) {
      for (const key of Object.keys(record(spec))) {
        if (!INPUT_KEYS.has(key)) {
          out.push(`Input ${name}: unknown key ${key} is ignored`);
        }
      }
    }
    const rawSteps = Array.isArray(raw.steps) ? raw.steps : [];
    definition.steps.forEach((step, index) => {
      for (const key of Object.keys(record(rawSteps[index]))) {
        if (!STEP_KEYS.has(key)) {
          out.push(`Step ${step.id}: unknown key ${key} is ignored`);
        }
      }
      if (step.run !== undefined && !config.workflows.allowShellSteps) {
        out.push(
          `Step ${step.id} runs a shell command, but shell steps are off (workflows.allow_shell_steps): the workflow cannot run`,
        );
      }
      const [kind, name] = (step.uses ?? "").split("/", 2);
      if (kind === "provider" && step.uses !== SELECTED_PROVIDER) {
        if (!providers.has(name)) {
          out.push(
            `Step ${step.id} uses provider/${name}, which is not installed or is turned off`,
          );
        } else if (!providers.get(name).info().supportsDownload) {
          out.push(
            `Step ${step.id} uses provider/${name}, which cannot download`,
          );
        }
      } else if (kind === "builtin") {
        const known = BUILTIN_WITH_KEYS[name as BuiltinAction] ?? [];
        for (const key of Object.keys(step.with)) {
          if (!known.includes(key)) {
            out.push(`Step ${step.id}: builtin/${name} does not read ${key}`);
          }
        }
      }
    });
    for (const id of definition.requires.services) {
      if (!services.has(id)) out.push(`Service ${id} is not configured`);
    }
    if (definition.source === "custom") {
      if (this.#presetIds().has(definition.id)) {
        out.push(`Replaces the built-in preset ${definition.id}`);
      }
      const other = runs.workflowFiles.find(
        (entry) =>
          entry.source === "custom" &&
          entry.file !== file &&
          entry.definition?.id === definition.id,
      );
      if (other) {
        out.push(
          `${other.file} already defines ${definition.id}; saving this one is refused`,
        );
      }
    }
    return out;
  }

  view(entry: WorkflowFile): WorkflowFileView {
    const raw = record(entry.document);
    const definition = entry.definition;
    return {
      file: entry.file,
      source: entry.source,
      id: definition?.id ?? text(raw.id),
      name: definition?.name ?? text(raw.name),
      description: definition?.description ?? text(raw.description),
      active: this.ctx.runs.isInEffect(entry),
      replacesPreset:
        entry.source === "custom" &&
        definition !== null &&
        this.#presetIds().has(definition.id),
      error: entry.problem,
      warnings: definition
        ? this.warnings(definition, entry.document, entry.file)
        : [],
    };
  }

  #detail(entry: WorkflowFile) {
    return { ...this.view(entry), yaml: entry.text, document: entry.document };
  }

  /** Reads the folders again, so files edited by hand show as they are. */
  async list() {
    const files = await this.ctx.runs.load();
    return {
      files: files.map((entry) => this.view(entry)),
      allowShellSteps: this.ctx.config.workflows.allowShellSteps,
      stepTypes: this.stepTypes(),
    };
  }

  async detail(source: string, file: string) {
    if (source !== "preset" && source !== "custom") {
      throw notFound(`Unknown workflow source ${source}`);
    }
    checkName(file);
    const files = await this.ctx.runs.load();
    const entry = files.find(
      (item) => item.source === source && item.file === file,
    );
    if (!entry) throw notFound(`No ${source} workflow file ${file}`);
    return this.#detail(entry);
  }

  /** `{ yaml }` is kept as written; `{ document }` becomes canonical YAML. */
  #content(body: Record<string, unknown>, source: string) {
    const hasYaml = body.yaml !== undefined;
    if (hasYaml === (body.document !== undefined)) {
      throw invalidInput("Body needs { yaml } or { document }");
    }
    if (hasYaml) {
      if (typeof body.yaml !== "string")
        throw invalidInput("yaml must be text");
      return {
        text: body.yaml,
        ...readWorkflowText(body.yaml, source, "custom"),
      };
    }
    let document: unknown;
    try {
      document = plainDocument(body.document);
    } catch (error) {
      throw invalidInput(errorMessage(error));
    }
    const yaml = workflowYaml(document);
    return {
      text: yaml,
      document,
      ...checkWorkflow(document, source, "custom", yaml),
    };
  }

  /** Converts between YAML and a document and checks it; never writes. */
  validate(body: Record<string, unknown>) {
    const file = typeof body.file === "string" && body.file ? body.file : null;
    const result = this.#content(body, file ?? "workflow.yml");
    const raw = record(result.document);
    return {
      ok: result.problem === null,
      error: result.problem,
      warnings: result.definition
        ? this.warnings(result.definition, result.document, file)
        : [],
      id: result.definition?.id ?? text(raw.id),
      name: result.definition?.name ?? text(raw.name),
      document: result.document,
      yaml: result.text,
    };
  }

  /** Creates or replaces a custom file; `force` goes ahead of busy runs. */
  save(file: string, body: Record<string, unknown>) {
    checkName(file);
    const force = body.force === true;
    const { runs, config } = this.ctx;
    return runs.exclusiveWorkflows(async () => {
      const custom = (await runs.loadNow()).filter(
        (entry) => entry.source === "custom",
      );
      const existing = custom.find((entry) => entry.file === file) ?? null;
      if (!existing) {
        if (!NEW_FILE.test(file)) {
          throw invalidInput(
            "Name new workflow files with letters, digits, '.', '_' or '-' and .yml or .yaml",
            { file },
          );
        }
        const twin = custom.find(
          (entry) => entry.file.toLowerCase() === file.toLowerCase(),
        );
        if (twin) {
          throw conflict(`${twin.file} already exists`, { file: twin.file });
        }
      }
      const result = this.#content(body, file);
      const definition = result.definition;
      if (!definition) {
        const problem = result.problem ?? {
          message: "Invalid workflow",
          line: null,
          column: null,
        };
        throw new ApiError(422, "INVALID_WORKFLOW", problem.message, {
          file,
          line: problem.line,
          column: problem.column,
        });
      }
      const other = custom.find(
        (entry) =>
          entry.file !== file && entry.definition?.id === definition.id,
      );
      if (other) {
        throw new ApiError(
          409,
          "WORKFLOW_ID_TAKEN",
          `${other.file} already defines the workflow ${definition.id}`,
          { id: definition.id, file: other.file },
        );
      }
      if (!force && existing?.text !== result.text) {
        // The definitions in effect for these ids change.
        const ids = new Set([definition.id]);
        if (existing?.definition && runs.isInEffect(existing)) {
          ids.add(existing.definition.id);
        }
        const busy = runs.runsOf(ids);
        if (busy.length > 0) throw busyError(busy);
      }
      await writeAtomic(config.workflowsDir, file, result.text);
      log.info(`saved workflow ${file} (${definition.id})`);
      const saved = (await runs.loadNow()).find(
        (entry) => entry.source === "custom" && entry.file === file,
      );
      if (!saved) throw new Error(`${file} did not load after saving`);
      return this.#detail(saved);
    });
  }

  /** Removes a custom file; a preset it replaced is used again. */
  remove(file: string, force: boolean) {
    checkName(file);
    const { runs, config } = this.ctx;
    return runs.exclusiveWorkflows(async () => {
      const entry = (await runs.loadNow()).find(
        (item) => item.source === "custom" && item.file === file,
      );
      if (!entry) throw notFound(`No custom workflow file ${file}`);
      const id = entry.definition?.id ?? null;
      const inEffect = runs.isInEffect(entry);
      if (!force && id !== null && inEffect) {
        const busy = runs.runsOf([id]);
        if (busy.length > 0) throw busyError(busy);
      }
      await unlink(path.join(config.workflowsDir, entry.file));
      log.info(`removed workflow ${file}`);
      const files = await runs.loadNow();
      const presetRestored =
        inEffect &&
        files.some(
          (item) =>
            item.source === "preset" &&
            item.definition?.id === id &&
            runs.isInEffect(item),
        );
      return { removed: true, presetRestored };
    });
  }
}
