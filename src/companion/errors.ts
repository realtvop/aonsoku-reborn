import { CompanionError } from "@/companion/client";

type Translate = (key: string, options?: Record<string, unknown>) => string;

/** Server and client error codes with a message a person can act on. */
const MESSAGES: Record<string, string> = {
  NETWORK: "companion.unreachable",
  UNAUTHORIZED: "companion.unauthorized",
  MODULE_DISABLED: "companion.moduleDisabled",
  TIMEOUT: "companion.error.timeout",
  INVALID_RESPONSE: "companion.error.invalidResponse",
  SHUTTING_DOWN: "companion.error.restarting",
  READ_ONLY: "companion.error.readOnly",
  LIBRARY_READ_ONLY: "companion.error.readOnly",
  PAYLOAD_TOO_LARGE: "companion.error.tooLarge",
  INSTALL_DISABLED: "companion.plugins.installOff",
  INTEGRITY_MISMATCH: "companion.error.integrity",
  SHELL_STEPS_DISABLED: "companion.error.shellSteps",
  TAGS_UNAVAILABLE: "companion.error.tagsUnavailable",
};

function formatTime(iso: unknown) {
  if (typeof iso !== "string") return null;
  const date = new Date(iso);
  return Number.isNaN(date.getTime())
    ? null
    : date.toLocaleTimeString([], { hour: "2-digit", minute: "2-digit" });
}

/**
 * The message to show for a failed Companion request: a translated one for
 * the codes a person can do something about, otherwise the server's own
 * (English) message.
 */
export function companionErrorMessage(error: unknown, t: Translate): string {
  if (!(error instanceof CompanionError)) {
    return error instanceof Error ? error.message : String(error);
  }
  if (error.status === 401) return t("companion.unauthorized");
  const key = MESSAGES[error.code];
  if (key) return t(key);
  switch (error.code) {
    case "RATE_LIMITED": {
      const time = formatTime(error.details.resetAt);
      return time
        ? t("companion.error.rateLimitedUntil", { time })
        : t("companion.error.rateLimited");
    }
    case "PLUGIN_BUSY": {
      const runs = Array.isArray(error.details.runs) ? error.details.runs : [];
      return runs.length > 0
        ? t("companion.error.pluginBusyRuns", { count: runs.length })
        : t("companion.error.pluginBusy");
    }
    case "INCOMPATIBLE_PLUGIN":
      return t("companion.error.incompatible", { reason: error.message });
    case "CONFLICT":
      if (error.details.reason === "RUNS_ACTIVE") {
        return t("companion.error.runsActive", {
          count: Number(error.details.activeRuns) || 1,
        });
      }
      return error.message;
    default:
      return error.message;
  }
}

/** The runs a plugin update would stop, from a `PLUGIN_BUSY` error. */
export function busyRuns(
  error: unknown,
): { id: string; workflowName: string }[] | null {
  if (!(error instanceof CompanionError) || error.code !== "PLUGIN_BUSY") {
    return null;
  }
  const runs = error.details.runs;
  return Array.isArray(runs)
    ? runs.filter(
        (run): run is { id: string; workflowName: string } =>
          typeof run?.id === "string" && typeof run?.workflowName === "string",
      )
    : [];
}
