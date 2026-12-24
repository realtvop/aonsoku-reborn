import { mkdir, readdir } from "node:fs/promises";
import path from "node:path";
import type { ItemStore } from "../catalog/items";
import { normalizeIsrc } from "../catalog/matching";
import type { Config } from "../config";
import { ApiError, conflict, errorMessage, notFound } from "../http/errors";
import { logger } from "../log";
import type { TagService } from "../media/tags";
import type { ProviderRegistry } from "../providers/registry";
import type { DownloadedFile, SearchItem } from "../providers/types";
import type { ServicePool } from "../services/pool";
import { exists } from "../util/fs";
import { nowIso, sortableId } from "../util/ids";
import { baseChildEnv, runProcess } from "../util/process";
import type {
  ArtifactManager,
  CommitResult,
  DuplicatePolicy,
} from "./artifacts";
import { artifactsDir, runDir } from "./artifacts";
import { recordNamingTemplate, runBuiltin } from "./builtins";
import { evaluateCondition, interpolateDeep } from "./expr";
import type { BuiltinAction, WorkflowFile } from "./schema";
import { loadWorkflows, resolveInputs } from "./schema";
import type { ArtifactRow, RunStore } from "./store";
import type {
  RunStatus,
  StepSpec,
  WorkflowDefinition,
  WorkflowRun,
  WorkflowSummary,
} from "./types";
import { ACTIVE_RUN_STATUSES, SELECTED_PROVIDER } from "./types";

const log = logger("runs");
const workflowLog = logger("workflows");

interface ActiveRun {
  id: string;
  workflow: WorkflowDefinition;
  controller: AbortController;
  /** The plugin whose download the run is waiting on, if any. */
  provider: string | null;
  /** Settles when the run has finished, including its final status. */
  done: Promise<void>;
}

const isSelectedProvider = (step: StepSpec) => step.uses === SELECTED_PROVIDER;

/** Schedules and executes workflow runs. */
export class RunManager {
  #workflows = new Map<string, WorkflowDefinition>();
  workflowErrors: { file: string; error: string }[] = [];
  #files: WorkflowFile[] = [];
  /** Serializes reading and changing the workflow files. */
  #workflowLock: Promise<unknown> = Promise.resolve();
  /**
   * The definition each queued run was created with, so a workflow edited
   * or removed meanwhile does not change what the run will do.
   */
  readonly #queued = new Map<string, WorkflowDefinition>();
  readonly #active = new Map<string, ActiveRun>();
  #sweeper: ReturnType<typeof setInterval> | null = null;
  #scheduling = false;
  #closing = false;

  constructor(
    private readonly config: Config,
    private readonly store: RunStore,
    private readonly artifacts: ArtifactManager,
    private readonly providers: ProviderRegistry,
    private readonly services: ServicePool,
    private readonly tags: TagService,
    private readonly items: ItemStore,
  ) {}

  /** Reads the workflow files again; new runs use what it finds. */
  load(): Promise<WorkflowFile[]> {
    return this.exclusiveWorkflows(() => this.loadNow());
  }

  /**
   * Runs `task` while no other workflow file change or reload does. Inside
   * it, reload with `loadNow`, not `load`.
   */
  exclusiveWorkflows<T>(task: () => Promise<T>): Promise<T> {
    const next = this.#workflowLock.then(task);
    this.#workflowLock = next.catch(() => {});
    return next;
  }

  async loadNow(): Promise<WorkflowFile[]> {
    const { workflows, errors, files } = await loadWorkflows(
      this.config.presetsDir,
      this.config.workflowsDir,
    );
    // Loads repeat (every change, every admin list): report each new error once.
    const known = new Set(this.workflowErrors.map((entry) => entry.error));
    for (const entry of errors) {
      if (!known.has(entry.error)) {
        workflowLog.warn(`skipping workflow ${entry.error}`);
      }
    }
    this.#workflows = workflows;
    this.workflowErrors = errors;
    this.#files = files;
    return files;
  }

  /** The files of the last load, presets first. */
  get workflowFiles(): readonly WorkflowFile[] {
    return this.#files;
  }

  /** Whether this file's definition is the one in effect for its id. */
  isInEffect(file: WorkflowFile): boolean {
    return (
      file.definition !== null &&
      this.#workflows.get(file.definition.id) === file.definition
    );
  }

  /** Queued or active runs of these workflows. */
  runsOf(workflowIds: Iterable<string>) {
    const ids = new Set(workflowIds);
    if (ids.size === 0) return [];
    return this.store
      .listRuns({ status: ACTIVE_RUN_STATUSES.join(","), limit: 10_000 })
      .filter((row) => ids.has(row.workflow_id))
      .map((row) => ({
        id: row.id,
        workflowId: row.workflow_id,
        workflowName: row.workflow_name,
        status: row.status,
      }));
  }

  /** Runs interrupted by a restart cannot resume their processes. */
  recoverInterrupted() {
    const rows = this.store.listRuns({
      status: ACTIVE_RUN_STATUSES.join(","),
      limit: 10_000,
    });
    for (const row of rows) {
      for (const step of this.store.steps(row.id)) {
        if (step.status === "running") {
          this.store.setStep(row.id, step.id, {
            status: "failed",
            finishedAt: nowIso(),
            error: "Interrupted",
          });
        }
      }
      this.store.setRunStatus(row.id, "failed", {
        finishedAt: nowIso(),
        expiresAt: this.#expiry(),
        error: {
          code: "INTERRUPTED",
          message: "The server restarted while the run was active",
        },
      });
    }
  }

  startSweeper(intervalMs = 10 * 60_000) {
    this.#sweeper = setInterval(() => this.sweepExpired(), intervalMs);
  }

  /** Deletes the workspaces of runs whose retention has passed. */
  async sweepExpired(now = new Date()) {
    const rows = this.store.db
      .query(
        `SELECT id FROM runs WHERE expires_at IS NOT NULL AND expires_at < ?
         AND status IN ('awaiting_review', 'completed', 'failed', 'cancelled')`,
      )
      .all(now.toISOString()) as { id: string }[];
    for (const { id } of rows) {
      await this.artifacts.removeRunFiles(id);
      this.store.setRunStatus(id, "expired");
    }
    return rows.length;
  }

  workflow(id: string): WorkflowDefinition {
    const workflow = this.#workflows.get(id);
    if (!workflow)
      throw new ApiError(404, "NOT_FOUND", `Unknown workflow ${id}`);
    return workflow;
  }

  listWorkflows(): WorkflowSummary[] {
    return [...this.#workflows.values()].map((definition) => {
      const workflow = this.#withProviderOptions(definition);
      const reason = this.#unavailableReason(workflow);
      return {
        id: workflow.id,
        name: workflow.name,
        description: workflow.description,
        version: workflow.version,
        source: workflow.source,
        inputs: workflow.inputs,
        requires: workflow.requires,
        steps: workflow.steps.map((step) => ({
          id: step.id,
          name: step.name,
          uses: step.uses ?? null,
          shell: step.run !== undefined,
        })),
        available: reason === null,
        unavailableReason: reason,
      };
    });
  }

  #withProviderOptions(workflow: WorkflowDefinition): WorkflowDefinition {
    const spec = workflow.inputs.provider;
    if (!spec?.optionsFrom) return workflow;
    const options = this.providers
      .list()
      .filter(
        (provider) =>
          provider.supportsDownload &&
          provider.requiresServices.every((id) => this.services.has(id)),
      )
      .map((provider) => provider.id)
      .sort();
    const { optionsFrom: _, ...input } = spec;
    return {
      ...workflow,
      inputs: {
        ...workflow.inputs,
        provider: {
          ...input,
          options,
          default:
            typeof input.default === "string" && options.includes(input.default)
              ? input.default
              : options.length === 1
                ? options[0]
                : undefined,
        },
      },
    };
  }

  /** Match search results before the user chooses a workflow. */
  discoveryWorkflows(
    provider: string,
    recommended: string | null,
  ): (item: SearchItem) => string[] {
    // Another provider may do the downloading, by its own steps only: a
    // form that asks for a source would name this one.
    const mediaFrom = this.providers.has(provider)
      ? (this.providers.get(provider).mediaFrom ?? null)
      : null;
    const source = mediaFrom ?? provider;
    const matches = [...this.#workflows.values()]
      .map((workflow) => this.#withProviderOptions(workflow))
      .filter((workflow) => {
        if (this.#unavailableReason(workflow)) return false;
        const steps = workflow.steps.filter((step) =>
          step.uses?.startsWith("provider/"),
        );
        return (
          (steps.length === 0 && workflow.id === recommended) ||
          steps.some(
            (step) =>
              step.uses === `provider/${source}` ||
              (!mediaFrom &&
                step.uses === SELECTED_PROVIDER &&
                workflow.inputs.provider.options?.includes(provider)),
          )
        );
      })
      .sort(
        (a, b) =>
          Number(b.id === recommended) - Number(a.id === recommended) ||
          Number(a.steps.some((step) => step.uses === SELECTED_PROVIDER)) -
            Number(b.steps.some((step) => step.uses === SELECTED_PROVIDER)),
      );
    return (item) => {
      // An artist is a page and a station a stream, not downloads.
      const type = item.type;
      if (type === "artist" || type === "station") return [];
      return matches
        .filter((workflow) => {
          const url = workflow.inputs.url;
          return (
            (!workflow.discoveryTypes ||
              workflow.discoveryTypes.includes(type)) &&
            (!url?.required || Boolean(item.sourceUrl || url.default)) &&
            (!url?.pattern ||
              !item.sourceUrl ||
              new RegExp(url.pattern).test(item.sourceUrl))
          );
        })
        .map((workflow) => workflow.id);
    };
  }

  /**
   * The workflow that downloads an item without asking anything, with its
   * inputs: the first whose required inputs the item answers. Null when
   * every one needs a person.
   */
  downloadRequest(
    provider: string,
    recommended: string | null,
    item: SearchItem,
  ): { workflowId: string; inputs: Record<string, unknown> } | null {
    const always: Record<string, string | null> = {
      url: item.sourceUrl,
      external_id: item.externalId,
      media_type: item.type,
    };
    // Optional ones change the files (an album name goes on every track).
    const required: Record<string, string | null> = {
      title: item.title,
      artist: item.artist,
      album: item.album,
    };
    for (const id of this.discoveryWorkflows(provider, recommended)(item)) {
      const workflow = this.#withProviderOptions(this.workflow(id));
      const inputs: Record<string, unknown> = {};
      for (const [name, spec] of Object.entries(workflow.inputs)) {
        const value =
          name === "provider" && workflow.steps.some(isSelectedProvider)
            ? provider
            : (always[name] ?? (spec.required ? required[name] : null));
        if (value) inputs[name] = value;
      }
      try {
        resolveInputs(workflow, inputs);
        return { workflowId: id, inputs };
      } catch {
        // It needs an input the item does not have.
      }
    }
    return null;
  }

  #bindProvider(
    workflow: WorkflowDefinition,
    inputs: Record<string, unknown>,
  ): WorkflowDefinition {
    if (!workflow.steps.some((step) => step.uses === SELECTED_PROVIDER))
      return workflow;
    const provider = this.providers.get(String(inputs.provider));
    const services = [
      ...workflow.requires.services,
      ...provider.info().requiresServices,
    ];
    return {
      ...workflow,
      requires: { services },
      steps: workflow.steps.map((step) =>
        step.uses === SELECTED_PROVIDER
          ? { ...step, uses: `provider/${provider.id}` }
          : step,
      ),
    };
  }

  #unavailableReason(workflow: WorkflowDefinition): string | null {
    if (
      !this.config.workflows.allowShellSteps &&
      workflow.steps.some((s) => s.run !== undefined)
    ) {
      return "Shell steps are disabled (workflows.allow_shell_steps)";
    }
    for (const step of workflow.steps) {
      if (step.uses === SELECTED_PROVIDER) {
        if (!workflow.inputs.provider.options?.length)
          return "No download providers are available";
        continue;
      }
      const [kind, name] = (step.uses ?? "").split("/", 2);
      if (kind === "provider" && !this.providers.has(name)) {
        return `Provider ${name} is not installed`;
      }
      if (
        kind === "provider" &&
        !this.providers.get(name).info().supportsDownload
      ) {
        return `Provider ${name} cannot download`;
      }
    }
    const missing = workflow.requires.services.filter(
      (id) => !this.services.has(id),
    );
    if (missing.length > 0) return `Missing services: ${missing.join(", ")}`;
    return null;
  }

  async trigger(
    workflowId: string,
    given: Record<string, unknown>,
  ): Promise<WorkflowRun> {
    if (this.#closing) {
      throw new ApiError(
        503,
        "SHUTTING_DOWN",
        "The server is shutting down; try again in a moment",
      );
    }
    const workflow = this.#withProviderOptions(this.workflow(workflowId));
    const reason = this.#unavailableReason(workflow);
    if (reason) {
      const shell = reason.startsWith("Shell");
      throw new ApiError(
        shell ? 403 : 409,
        shell ? "SHELL_STEPS_DISABLED" : "PROVIDER_UNAVAILABLE",
        reason,
      );
    }
    const inputs = resolveInputs(workflow, given);
    const boundWorkflow = this.#bindProvider(workflow, inputs);
    const id = sortableId("run");
    this.store.createRun({
      id,
      workflowId: workflow.id,
      workflowName: workflow.name,
      inputs,
      steps: workflow.steps.map((step) => ({ id: step.id, name: step.name })),
    });
    this.#queued.set(id, boundWorkflow);
    log.info(`queued ${id} (${workflow.id})`);
    this.#schedule();
    return this.get(id);
  }

  async get(runId: string): Promise<WorkflowRun> {
    const row = this.store.runRow(runId);
    if (!row) throw new ApiError(404, "NOT_FOUND", `Unknown run ${runId}`);
    const artifacts = await Promise.all(
      this.store
        .artifactRows(runId)
        .map((artifact) => this.artifacts.view(artifact)),
    );
    return this.store.toRun(row, artifacts);
  }

  async list(options: { status?: string; limit: number; cursor?: string }) {
    const rows = this.store.listRuns(options);
    const runs = await Promise.all(
      rows.map(async (row) =>
        this.store.toRun(
          row,
          await Promise.all(
            this.store
              .artifactRows(row.id)
              .map((artifact) => this.artifacts.view(artifact)),
          ),
        ),
      ),
    );
    return {
      runs,
      nextCursor:
        rows.length === options.limit ? (rows.at(-1)?.id ?? null) : null,
    };
  }

  /** Imports a reviewed run's staged files (all of them without `ids`). */
  async commit(
    runId: string,
    ids: string[] | null,
    onDuplicate: DuplicatePolicy,
  ): Promise<CommitResult> {
    const status = this.statusOf(runId);
    if (status === null) throw notFound(`Unknown run ${runId}`);
    if (status !== "awaiting_review") {
      throw conflict(
        `Only runs awaiting review can be committed (run is ${status})`,
      );
    }
    this.store.setRunStatus(runId, "importing");
    try {
      const result = await this.artifacts.commit(runId, ids, onDuplicate);
      const staged = this.store
        .artifactRows(runId)
        .some((row) => !row.committed_path);
      this.store.setRunStatus(runId, staged ? "awaiting_review" : "completed");
      return result;
    } catch (error) {
      this.store.setRunStatus(runId, "awaiting_review");
      throw error;
    }
  }

  cancel(runId: string): Promise<WorkflowRun> {
    const row = this.store.runRow(runId);
    if (!row) throw new ApiError(404, "NOT_FOUND", `Unknown run ${runId}`);
    if (!ACTIVE_RUN_STATUSES.includes(row.status)) {
      throw conflict(`Run is ${row.status}, not active`);
    }
    const active = this.#active.get(runId);
    if (active) {
      active.controller.abort();
    } else {
      this.#finishCancelled(runId);
    }
    return this.get(runId);
  }

  #finishCancelled(runId: string) {
    this.#queued.delete(runId);
    for (const step of this.store.steps(runId)) {
      if (step.status === "pending" || step.status === "running") {
        this.store.setStep(runId, step.id, {
          status: "cancelled",
          finishedAt: nowIso(),
        });
      }
    }
    this.store.setRunStatus(runId, "cancelled", {
      finishedAt: nowIso(),
      expiresAt: this.#expiry(),
    });
  }

  async retry(runId: string): Promise<WorkflowRun> {
    const row = this.store.runRow(runId);
    if (!row) throw new ApiError(404, "NOT_FOUND", `Unknown run ${runId}`);
    if (row.status !== "failed" && row.status !== "cancelled") {
      throw conflict(
        `Only failed or cancelled runs can be retried (run is ${row.status})`,
      );
    }
    // A retry runs the workflow as it is now: resumed from the first step
    // that did not succeed while its steps are the same, otherwise anew.
    const definition = this.workflow(row.workflow_id);
    let workflow = definition;
    if (definition.steps.some((step) => step.uses === SELECTED_PROVIDER)) {
      const saved = JSON.parse(row.inputs) as Record<string, unknown>;
      const spec = this.#withProviderOptions(definition).inputs.provider;
      if (
        typeof saved.provider !== "string" ||
        !spec.options?.includes(saved.provider)
      ) {
        throw new ApiError(
          409,
          "PROVIDER_UNAVAILABLE",
          "The run's download provider is unavailable",
        );
      }
      workflow = this.#bindProvider(definition, saved);
    }
    const workspaceKept = await exists(runDir(this.config, runId));
    const steps = this.store.steps(runId);
    const sameSteps =
      steps.length === workflow.steps.length &&
      steps.every((step, index) => step.id === workflow.steps[index].id);
    const firstBad = steps.findIndex(
      (step) => step.status !== "succeeded" && step.status !== "skipped",
    );
    const from = workspaceKept && sameSteps && firstBad >= 0 ? firstBad : 0;
    if (from === 0) {
      await this.artifacts.removeRunFiles(runId);
      this.store.db.query("DELETE FROM artifacts WHERE run_id = ?").run(runId);
    }
    if (!sameSteps) {
      this.store.replaceSteps(
        runId,
        workflow.name,
        workflow.steps.map((step) => ({ id: step.id, name: step.name })),
      );
    }
    steps.forEach((step, index) => {
      if (sameSteps && index >= from) {
        this.store.setStep(runId, step.id, {
          status: "pending",
          startedAt: null,
          finishedAt: null,
          progress: null,
          error: null,
          outputs: {},
        });
      }
    });
    this.store.setRunStatus(runId, "queued", {
      finishedAt: null,
      expiresAt: null,
      error: null,
    });
    this.#queued.set(runId, workflow);
    this.#schedule();
    return this.get(runId);
  }

  async remove(runId: string) {
    const row = this.store.runRow(runId);
    if (!row) throw new ApiError(404, "NOT_FOUND", `Unknown run ${runId}`);
    const active = this.#active.get(runId);
    if (active) {
      active.controller.abort();
      // Give the step a moment to release its files.
      for (let i = 0; i < 50 && this.#active.has(runId); i++)
        await Bun.sleep(100);
    }
    this.#queued.delete(runId);
    await this.artifacts.removeRunFiles(runId);
    this.store.deleteRun(runId);
  }

  #expiry() {
    return new Date(
      Date.now() + this.config.workflows.retentionHours * 3600_000,
    ).toISOString();
  }

  /** Starts queued runs while global and per-group capacity allows. */
  #schedule() {
    if (this.#scheduling || this.#closing) return;
    this.#scheduling = true;
    try {
      const queued = this.store
        .listRuns({ status: "queued", limit: 1000 })
        .reverse();
      for (const row of queued) {
        if (this.#active.size >= this.config.workflows.maxParallelRuns) break;
        if (this.#active.has(row.id)) continue;
        const workflow =
          this.#queued.get(row.id) ?? this.#workflows.get(row.workflow_id);
        if (!workflow) {
          this.store.setRunStatus(row.id, "failed", {
            finishedAt: nowIso(),
            expiresAt: this.#expiry(),
            error: { code: "NOT_FOUND", message: "Workflow no longer exists" },
          });
          continue;
        }
        if (workflow.concurrency) {
          const group = workflow.concurrency.group;
          const running = [...this.#active.values()].filter(
            (run) => run.workflow.concurrency?.group === group,
          ).length;
          if (running >= workflow.concurrency.maxParallel) continue;
        }
        this.#queued.delete(row.id);
        const active: ActiveRun = {
          id: row.id,
          workflow,
          controller: new AbortController(),
          provider: null,
          done: Promise.resolve(),
        };
        this.#active.set(row.id, active);
        active.done = this.#execute(active).finally(() => {
          this.#active.delete(row.id);
          if (!this.#closing) this.#schedule();
        });
      }
    } finally {
      this.#scheduling = false;
    }
  }

  async #execute(active: ActiveRun) {
    const { id: runId, workflow, controller } = active;
    const signal = controller.signal;
    let releaseServices: (() => void) | null = null;
    let currentStep: string | null = null;
    const row = this.store.runRow(runId);
    if (!row) return;
    const inputs = JSON.parse(row.inputs) as Record<string, unknown>;
    try {
      await mkdir(path.join(runDir(this.config, runId), "work"), {
        recursive: true,
      });
      await mkdir(artifactsDir(this.config, runId), { recursive: true });

      if (workflow.requires.services.length > 0) {
        this.store.setRunStatus(runId, "waiting_service");
        releaseServices = await this.services.acquireAll(
          [...new Set(workflow.requires.services)].sort(),
          signal,
        );
      }
      this.store.setRunStatus(runId, "running", {
        startedAt: row.started_at ?? nowIso(),
      });

      for (const step of workflow.steps) {
        if (signal.aborted) throw new Cancelled();
        const state = this.store.steps(runId).find((s) => s.id === step.id);
        if (
          state &&
          (state.status === "succeeded" || state.status === "skipped")
        )
          continue;
        currentStep = step.id;
        const context = {
          inputs,
          steps: this.store.stepOutputs(runId),
          services: this.services.urls(),
          run: { id: runId, workspace: runDir(this.config, runId) },
        };
        if (step.if && !evaluateCondition(step.if, context)) {
          if (step.uses === "builtin/navidrome-import") {
            // Staged tracks are imported by hand later, with this template.
            recordNamingTemplate(
              this.store,
              runId,
              interpolateDeep(step.with, context) as Record<string, unknown>,
            );
          }
          this.store.setStep(runId, step.id, {
            status: "skipped",
            finishedAt: nowIso(),
          });
          continue;
        }
        this.store.setStep(runId, step.id, {
          status: "running",
          startedAt: nowIso(),
          progress: 0,
        });
        try {
          const outputs = await this.#runStep(active, step, context, signal);
          this.store.setStep(runId, step.id, {
            status: "succeeded",
            finishedAt: nowIso(),
            progress: 100,
            outputs,
          });
        } catch (error) {
          if (signal.aborted) throw new Cancelled();
          const message = errorMessage(error);
          this.store.appendLog(runId, step.id, "stderr", message);
          this.store.setStep(runId, step.id, {
            status: "failed",
            finishedAt: nowIso(),
            error: message,
          });
          if (!step.continueOnError) {
            throw new StepFailed(
              step.id,
              error instanceof ApiError ? error.code : "STEP_FAILED",
              message,
            );
          }
        }
      }
      currentStep = null;

      const pending = this.store
        .artifactRows(runId)
        .filter((a) => !a.committed_path);
      this.store.setRunStatus(
        runId,
        pending.length > 0 ? "awaiting_review" : "completed",
        {
          finishedAt: nowIso(),
          expiresAt: this.#expiry(),
          error: null,
        },
      );
      log.info(`${runId} finished (${pending.length} staged)`);
    } catch (error) {
      if (error instanceof Cancelled || signal.aborted) {
        if (currentStep) {
          this.store.setStep(runId, currentStep, {
            status: "cancelled",
            finishedAt: nowIso(),
          });
        }
        this.#finishCancelled(runId);
        log.info(`${runId} cancelled`);
      } else {
        const failed = error instanceof StepFailed ? error : null;
        this.store.setRunStatus(runId, "failed", {
          finishedAt: nowIso(),
          expiresAt: this.#expiry(),
          error: {
            code: failed?.code ?? "RUN_FAILED",
            message: errorMessage(error),
            ...(failed ? { stepId: failed.stepId } : {}),
          },
        });
        log.warn(`${runId} failed: ${errorMessage(error)}`);
      }
    } finally {
      releaseServices?.();
      this.store.trimLogs(runId);
    }
  }

  async #runStep(
    active: ActiveRun,
    step: StepSpec,
    context: Record<string, unknown>,
    runSignal: AbortSignal,
  ): Promise<Record<string, unknown>> {
    const runId = active.id;
    const signal = step.timeoutMinutes
      ? AbortSignal.any([
          runSignal,
          AbortSignal.timeout(step.timeoutMinutes * 60_000),
        ])
      : runSignal;
    const withValues = interpolateDeep(step.with, context) as Record<
      string,
      unknown
    >;
    const logLine = (stream: "stdout" | "stderr", line: string) =>
      this.store.appendLog(runId, step.id, stream, line);
    let lastProgress = -1;
    const progress = (percent: number) => {
      const value = Math.max(0, Math.min(100, Math.round(percent)));
      if (value === lastProgress) return;
      lastProgress = value;
      this.store.setStep(runId, step.id, { progress: value });
    };

    if (step.run !== undefined)
      return this.#runShell(runId, step, context, signal, logLine);

    const [kind, name] = (step.uses ?? "").split("/", 2);
    if (kind === "builtin") {
      return runBuiltin(
        name as BuiltinAction,
        {
          config: this.config,
          store: this.store,
          artifacts: this.artifacts,
          tags: this.tags,
        },
        {
          runId,
          with: withValues,
          signal,
          log: logLine,
          progress,
          setImporting: () => this.store.setRunStatus(runId, "importing"),
        },
      ).finally(() => {
        const row = this.store.runRow(runId);
        if (row?.status === "importing")
          this.store.setRunStatus(runId, "running");
      });
    }

    const provider = this.providers.get(name);
    const workDir = path.join(runDir(this.config, runId), "work", step.id);
    await mkdir(workDir, { recursive: true });
    active.provider = provider.id;
    const files = await provider
      .download({
        params: withValues,
        workDir,
        services: this.services.urls(),
        signal,
        log: logLine,
        progress,
      })
      .finally(() => {
        active.provider = null;
      });
    const rows: ArtifactRow[] = [];
    for (const file of files) {
      rows.push(
        await this.artifacts.register(runId, file.path, {
          metadata: file.metadata,
          artworkUrl: file.artworkUrl,
          source: {
            provider: provider.id,
            externalId: file.externalId,
            sourceUrl: file.sourceUrl,
            isrc: this.#isrc(provider.id, file),
          },
        }),
      );
    }
    const latest = this.store
      .artifactRows(runId)
      .filter((r) => rows.some((x) => x.id === r.id));
    return {
      audio_path: latest[0]?.file_path ?? "",
      audio_paths: latest.map((r) => r.file_path).join("\n"),
      count: latest.length,
    };
  }

  /**
   * A download's recording code: the plugin's own, else the one the song was
   * listed with, by this provider or one that downloads through it.
   */
  #isrc(provider: string, file: DownloadedFile): string | undefined {
    const own = normalizeIsrc(file.isrc);
    if (own || !file.externalId) return own ?? undefined;
    const through = this.providers
      .list()
      .map(({ id }) => id)
      .filter(
        (id) =>
          this.providers.has(id) &&
          this.providers.get(id).mediaFrom === provider,
      );
    return (
      this.items.isrc([provider, ...through], file.externalId) ?? undefined
    );
  }

  /** Admin opt-in shell step: inputs only reach it as INPUT_* variables. */
  async #runShell(
    runId: string,
    step: StepSpec,
    context: Record<string, unknown>,
    signal: AbortSignal,
    logLine: (stream: "stdout" | "stderr", line: string) => void,
  ) {
    if (!this.config.workflows.allowShellSteps) {
      throw new ApiError(
        403,
        "SHELL_STEPS_DISABLED",
        "Shell steps are disabled",
      );
    }
    const env: Record<string, string> = {
      WORKSPACE_DIR: runDir(this.config, runId),
      ARTIFACTS_DIR: artifactsDir(this.config, runId),
      RUN_ID: runId,
    };
    for (const [name, value] of Object.entries(
      context.inputs as Record<string, unknown>,
    )) {
      env[`INPUT_${name.toUpperCase()}`] =
        value === null || value === undefined ? "" : String(value);
    }
    const withValues = interpolateDeep(step.with, context) as Record<
      string,
      unknown
    >;
    for (const [name, value] of Object.entries(withValues)) {
      if (/^[A-Za-z_][A-Za-z0-9_]*$/.test(name)) {
        env[`WITH_${name.toUpperCase()}`] =
          typeof value === "object"
            ? JSON.stringify(value)
            : String(value ?? "");
      }
    }
    const before = new Set(
      this.store.artifactRows(runId).map((row) => row.file_path),
    );
    const result = await runProcess(["/bin/sh", "-c", step.run as string], {
      cwd: runDir(this.config, runId),
      env: baseChildEnv(env),
      signal,
      onStdoutLine: (line) => logLine("stdout", line),
      onStderrLine: (line) => logLine("stderr", line),
    });
    if (result.exitCode !== 0)
      throw new Error(`Command exited with code ${result.exitCode}`);
    // Files the command left in ARTIFACTS_DIR become artifacts.
    const dir = artifactsDir(this.config, runId);
    const created: string[] = [];
    for (const entry of await readdir(dir, { withFileTypes: true })) {
      const file = path.join(dir, entry.name);
      if (entry.isFile() && !entry.name.startsWith(".") && !before.has(file)) {
        await this.artifacts.register(runId, file);
        created.push(file);
      }
    }
    return {
      audio_path: created[0] ?? "",
      audio_paths: created.join("\n"),
      count: created.length,
    };
  }

  get activeCount() {
    return this.#active.size;
  }

  /** Runs whose current step is a download by this plugin. */
  usingProvider(providerId: string): { id: string; workflowName: string }[] {
    return [...this.#active.values()]
      .filter((active) => active.provider === providerId)
      .map((active) => ({ id: active.id, workflowName: active.workflow.name }));
  }

  /**
   * Stops taking runs, cancels the active ones and waits (up to
   * `timeoutMs`) until they have recorded their cancellation, so a
   * shutdown leaves no run marked as running.
   */
  async close(timeoutMs = 5000) {
    this.#closing = true;
    if (this.#sweeper) clearInterval(this.#sweeper);
    const settled = [...this.#active.values()].map((active) => {
      active.controller.abort();
      return active.done;
    });
    if (settled.length === 0) return;
    let timer: ReturnType<typeof setTimeout> | undefined;
    await Promise.race([
      Promise.allSettled(settled),
      new Promise((resolve) => {
        timer = setTimeout(resolve, timeoutMs);
      }),
    ]);
    clearTimeout(timer);
  }

  dispose() {
    this.#closing = true;
    if (this.#sweeper) clearInterval(this.#sweeper);
    for (const active of this.#active.values()) active.controller.abort();
  }

  statusOf(runId: string): RunStatus | null {
    return this.store.runRow(runId)?.status ?? null;
  }
}

class Cancelled extends Error {}

class StepFailed extends Error {
  constructor(
    readonly stepId: string,
    readonly code: string,
    message: string,
  ) {
    super(message);
  }
}
