import { ChevronRight, Plus } from "lucide-react";
import { useState } from "react";
import { useTranslation } from "react-i18next";
import { Link } from "react-router-dom";
import { CompanionListSkeleton } from "@/app/components/companion/list-skeleton";
import { RunStatusBadge } from "@/app/components/companion/run-status";
import { RunTriggerDialog } from "@/app/components/companion/run-trigger-dialog";
import { Button } from "@/app/components/ui/button";
import { Progress } from "@/app/components/ui/progress";
import { CompanionSectionPage } from "@/app/pages/companion/shell";
import { companionErrorMessage } from "@/companion/errors";
import { ACTIVE_RUN_STATUSES, type WorkflowRun } from "@/companion/types";
import { useRuns } from "@/queries/companion";
import { ROUTES } from "@/routes/routesList";
import dateTime from "@/utils/dateTime";

export default function CompanionRunsPage() {
  const { t } = useTranslation();
  const [open, setOpen] = useState(false);
  return (
    <CompanionSectionPage
      section="runs"
      actions={
        <Button size="sm" onClick={() => setOpen(true)}>
          <Plus className="mr-1 size-4" />
          {t("companion.runs.new")}
        </Button>
      }
    >
      {() => (
        <>
          <RunList />
          <RunTriggerDialog open={open} onOpenChange={setOpen} />
        </>
      )}
    </CompanionSectionPage>
  );
}

export function runProgress(run: WorkflowRun): number {
  if (run.steps.length === 0) return 0;
  const done = run.steps.reduce((sum, step) => {
    if (["succeeded", "skipped", "failed", "cancelled"].includes(step.status)) {
      return sum + 1;
    }
    if (step.status === "running") return sum + (step.progress ?? 0) / 100;
    return sum;
  }, 0);
  return Math.round((done / run.steps.length) * 100);
}

function RunList() {
  const { t } = useTranslation();
  const runs = useRuns();

  if (runs.isPending) return <CompanionListSkeleton />;
  if (runs.error) {
    return (
      <p className="py-16 text-center text-sm text-destructive">
        {companionErrorMessage(runs.error, t)}
      </p>
    );
  }
  if (!runs.data || runs.data.runs.length === 0) {
    return (
      <p className="py-16 text-center text-sm text-muted-foreground">
        {t("companion.runs.empty")}
      </p>
    );
  }

  return (
    <ul className="flex flex-col divide-y rounded-lg border">
      {runs.data.runs.map((run) => {
        const active = ACTIVE_RUN_STATUSES.includes(run.status);
        const title =
          run.artifacts[0]?.metadata.title ??
          (typeof run.inputs.url === "string" ? run.inputs.url : null) ??
          run.workflowName;
        return (
          <li key={run.id}>
            <Link
              to={ROUTES.COMPANION.RUN.PAGE(run.id)}
              className="flex items-center gap-3 px-3 py-3 hover-supported:bg-accent/40"
            >
              <div className="min-w-0 flex-1">
                <div className="flex items-center gap-2">
                  <p className="truncate text-sm font-medium" title={title}>
                    {title}
                  </p>
                  <RunStatusBadge status={run.status} />
                </div>
                <p className="mt-0.5 truncate text-xs text-muted-foreground">
                  {run.workflowName} · {dateTime(run.createdAt).fromNow()}
                  {run.artifacts.length > 0 &&
                    ` · ${t("companion.runs.artifacts", { count: run.artifacts.length })}`}
                </p>
                {active && (
                  <Progress value={runProgress(run)} className="mt-2 h-1" />
                )}
                {run.status === "failed" && run.error && (
                  <p
                    className="mt-1 truncate text-xs text-destructive"
                    title={run.error.message}
                  >
                    {run.error.message}
                  </p>
                )}
              </div>
              <ChevronRight className="size-4 shrink-0 text-muted-foreground" />
            </Link>
          </li>
        );
      })}
    </ul>
  );
}
