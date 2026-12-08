import { Option, Schema } from "effect";
import {
  CompanionLogLine,
  type CompanionPlugin,
  type CompanionRun,
  type CompanionRunEvent,
  type CompanionRunStatus,
  type CompanionRunStep,
} from "./models.ts";

// --- Runs -----------------------------------------------------------------

export const ACTIVE_RUN_STATUSES: readonly CompanionRunStatus[] = [
  "queued",
  "waiting_service",
  "running",
  "importing",
];

/** The run is still working; it will change without anyone acting. */
export function isActiveRun(status: CompanionRunStatus): boolean {
  return ACTIVE_RUN_STATUSES.includes(status);
}

/** The run is finished for good: nothing more can happen to it. */
export function isFinishedRun(status: CompanionRunStatus): boolean {
  return (
    status === "completed" ||
    status === "failed" ||
    status === "cancelled" ||
    status === "expired"
  );
}

export function canCancelRun(status: CompanionRunStatus): boolean {
  return isActiveRun(status) && status !== "importing";
}

export function canRetryRun(status: CompanionRunStatus): boolean {
  return status === "failed" || status === "cancelled";
}

/** Staged tracks wait for the user to import them. */
export function canCommitRun(run: CompanionRun): boolean {
  return (
    run.status === "awaiting_review" &&
    run.artifacts.some((artifact) => artifact.committedPath === null)
  );
}

/**
 * Overall progress from 0 to 1, or null before any step started. Skipped
 * steps do not count; a running step counts its own progress.
 */
export function runProgress(run: CompanionRun): number | null {
  if (run.status === "completed" || run.status === "awaiting_review") return 1;
  const steps = run.steps.filter((step) => step.status !== "skipped");
  if (steps.length === 0 || steps.every((step) => step.status === "pending")) {
    return null;
  }
  const done = steps.reduce((sum, step) => {
    if (step.status === "succeeded") return sum + 1;
    if (step.status === "running") {
      return sum + Math.min(Math.max(step.progress ?? 0, 0), 100) / 100;
    }
    return sum;
  }, 0);
  return done / steps.length;
}

/** The step to show as "now": the running one, else the last one that ran. */
export function currentStep(run: CompanionRun): CompanionRunStep | null {
  const running = run.steps.find((step) => step.status === "running");
  if (running) return running;
  for (let index = run.steps.length - 1; index >= 0; index--) {
    const step = run.steps[index];
    if (step.status !== "pending" && step.status !== "skipped") return step;
  }
  return null;
}

const decodeLogLine = Schema.decodeUnknownOption(
  Schema.fromJsonString(CompanionLogLine),
);

/** The data of an SSE `step.log` event; null when it does not decode. */
export function parseLogLine(text: string): CompanionLogLine | null {
  return Option.getOrNull(decodeLogLine(text));
}

/**
 * Applies a run event to a run, so a client can keep one run current from
 * the event stream. Log lines do not change the run.
 */
export function applyRunEvent(
  run: CompanionRun,
  event: CompanionRunEvent,
): CompanionRun {
  if (event.data.runId !== run.id) return run;
  switch (event.type) {
    case "run.updated":
      return {
        ...run,
        status: event.data.status,
        updatedAt: event.data.updatedAt,
      };
    case "step.updated":
      return {
        ...run,
        steps: run.steps.map((step) =>
          step.id === event.data.stepId
            ? {
                ...step,
                status: event.data.status,
                progress: event.data.progress,
              }
            : step,
        ),
      };
    case "artifact.ready": {
      const { artifact } = event.data;
      const known = run.artifacts.some((item) => item.id === artifact.id);
      return {
        ...run,
        artifacts: known
          ? run.artifacts.map((item) =>
              item.id === artifact.id ? artifact : item,
            )
          : [...run.artifacts, artifact],
      };
    }
    case "step.log":
      return run;
  }
}

// --- Plugins and versions -------------------------------------------------

const SEMVER =
  /^v?(\d+)\.(\d+)\.(\d+)(?:-([0-9A-Za-z.-]+))?(?:\+[0-9A-Za-z.-]+)?$/;

/**
 * Compares two versions (a leading `v` is ignored): semver order when both
 * are semver, else plain text order. Negative when `a` is older.
 */
export function compareVersions(a: string, b: string): number {
  const left = SEMVER.exec(a.trim());
  const right = SEMVER.exec(b.trim());
  if (!left || !right) return a.localeCompare(b, "en", { numeric: true });
  for (let index = 1; index <= 3; index++) {
    const diff = Number(left[index]) - Number(right[index]);
    if (diff !== 0) return Math.sign(diff);
  }
  const [preA, preB] = [left[4], right[4]];
  if (preA === preB) return 0;
  if (preA === undefined) return 1;
  if (preB === undefined) return -1;
  const partsA = preA.split(".");
  const partsB = preB.split(".");
  for (let index = 0; index < Math.max(partsA.length, partsB.length); index++) {
    const x = partsA[index];
    const y = partsB[index];
    if (x === undefined) return -1;
    if (y === undefined) return 1;
    const numeric = /^\d+$/.test(x) && /^\d+$/.test(y);
    const diff = numeric ? Number(x) - Number(y) : x.localeCompare(y, "en");
    if (diff !== 0) return Math.sign(diff);
  }
  return 0;
}

/** Newest first. */
export function sortVersionsDescending<T>(
  items: readonly T[],
  version: (item: T) => string,
): T[] {
  return [...items].sort((a, b) => compareVersions(version(b), version(a)));
}

/** Plugins with an update, the number a settings badge shows. */
export function pluginUpdateCount(plugins: readonly CompanionPlugin[]): number {
  return plugins.filter((plugin) => plugin.update !== null).length;
}

/**
 * An update exists. A pinned plugin can still be updated by hand (it stays
 * pinned); only "update all" and auto-update skip it.
 */
export function canUpdatePlugin(plugin: CompanionPlugin): boolean {
  return plugin.update !== null && plugin.repository !== null;
}

/** What "update all" would update. */
export function pluginsToUpdateAll(
  plugins: readonly CompanionPlugin[],
): CompanionPlugin[] {
  return plugins.filter((plugin) => canUpdatePlugin(plugin) && !plugin.pinned);
}

export function canRollbackPlugin(plugin: CompanionPlugin): boolean {
  return plugin.location === "installed" && plugin.previousVersions.length > 0;
}

/** Pinning only means something for a plugin linked to a repository. */
export function canPinPlugin(plugin: CompanionPlugin): boolean {
  return plugin.repository !== null;
}

/** Runs use the plugin, so changing it would interrupt them. */
export function isPluginBusy(plugin: CompanionPlugin): boolean {
  return plugin.busy.calls > 0 || plugin.busy.runs.length > 0;
}
