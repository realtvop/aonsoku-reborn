import { companionApi, isActiveRun } from "@aonsoku/core/companion-shared";
import { useQueries } from "@tanstack/react-query";
import { useEffect } from "react";
import { useTranslation } from "react-i18next";
import { toast } from "react-toastify";
import { companionFetch } from "@/companion/client";
import type { WorkflowRun } from "@/companion/types";
import { useWatchedRuns } from "@/companion/watched-runs";
import { router } from "@/routes/router";
import { ROUTES } from "@/routes/routesList";
import { useCompanionConnection } from "@/store/companion.store";

function RunToast({
  message,
  action,
  runId,
}: {
  message: string;
  action: string;
  runId: string;
}) {
  return (
    <div className="flex items-center gap-3">
      <span className="min-w-0 flex-1 break-words">{message}</span>
      <button
        type="button"
        className="shrink-0 text-sm font-semibold text-primary"
        onClick={() => router.navigate(ROUTES.COMPANION.RUN.PAGE(runId))}
      >
        {action}
      </button>
    </div>
  );
}

/**
 * Says when a run started on this device needs review, finished or failed,
 * wherever the user is in the app (unless they are on that run's page).
 * It reads the same queries as the run page, polling while runs work.
 */
export function CompanionRunObserver() {
  const { t } = useTranslation();
  const { url, token } = useCompanionConnection();
  const watched = useWatchedRuns((state) => state.runs);
  const forget = useWatchedRuns((state) => state.forget);
  const ids = Object.keys(watched).filter((runId) => watched[runId] === url);

  const results = useQueries({
    queries: ids.map((runId) => ({
      queryKey: ["companion", url, token, "run", runId],
      queryFn: ({ signal }: { signal: AbortSignal }) =>
        companionFetch(companionApi.run(runId), { signal }),
      refetchInterval: 4000,
      refetchIntervalInBackground: true,
    })),
  });

  const runs = results
    .map((result) => result.data)
    .filter((run): run is WorkflowRun => run !== undefined);
  const signature = runs.map((run) => `${run.id}:${run.status}`).join(",");

  // biome-ignore lint/correctness/useExhaustiveDependencies: the signature stands for the runs' statuses.
  useEffect(() => {
    for (const run of runs) {
      if (isActiveRun(run.status)) continue;
      forget(run.id);
      const here =
        router.state.location.pathname === ROUTES.COMPANION.RUN.PAGE(run.id);
      if (here) continue;
      const name = run.workflowName;
      switch (run.status) {
        case "awaiting_review":
          toast.info(
            <RunToast
              runId={run.id}
              message={t("companion.notify.review", { name })}
              action={t("companion.notify.reviewAction")}
            />,
          );
          break;
        case "completed":
          toast.success(
            <RunToast
              runId={run.id}
              message={t("companion.notify.completed", { name })}
              action={t("companion.notify.open")}
            />,
          );
          break;
        case "failed":
          toast.error(
            <RunToast
              runId={run.id}
              message={t("companion.notify.failed", {
                name,
                message: run.error?.message ?? "",
              })}
              action={t("companion.notify.open")}
            />,
          );
          break;
        default:
          // Cancelled or expired: the user did it or already moved on.
          break;
      }
    }
  }, [signature, forget, t]);

  // Runs whose server is no longer the configured one are dropped.
  useEffect(() => {
    for (const [runId, server] of Object.entries(watched)) {
      if (server !== url) forget(runId);
    }
  }, [watched, url, forget]);

  return null;
}
