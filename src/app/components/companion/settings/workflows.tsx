import { ChevronRight, FilePlus2 } from "lucide-react";
import { type ReactNode, useState } from "react";
import { useTranslation } from "react-i18next";
import { SectionHeader } from "@/app/components/companion/settings/section-header";
import { NewWorkflowDialog } from "@/app/components/companion/settings/workflow-dialogs";
import {
  WorkflowFileBadges,
  WorkflowSourceIcon,
  workflowFileLabel,
} from "@/app/components/companion/settings/workflow-status";
import { Button } from "@/app/components/ui/button";
import { Skeleton } from "@/app/components/ui/skeleton";
import { companionErrorMessage } from "@/companion/errors";
import type { CompanionWorkflowFile } from "@/companion/types";
import { useCompanionWorkflowFiles } from "@/queries/companion";
import { useCompanionSettingsStore } from "@/store/companion-settings.store";

/**
 * The server's workflow files: built-in presets (read-only) and custom
 * files. Each opens its editor; New starts a custom file.
 */
export function CompanionWorkflows({ title }: { title: string }) {
  const { t } = useTranslation();
  const list = useCompanionWorkflowFiles();
  const [creating, setCreating] = useState(false);
  const files = list.data?.files ?? [];

  let body: ReactNode;
  if (list.isPending) {
    body = (
      <div className="flex flex-col gap-2">
        {[0, 1].map((index) => (
          <Skeleton key={index} className="h-14 w-full rounded-lg" />
        ))}
      </div>
    );
  } else if (!list.data) {
    body = (
      <p className="text-sm text-destructive">
        {companionErrorMessage(list.error, t)}
      </p>
    );
  } else if (files.length === 0) {
    body = (
      <p className="rounded-lg border p-4 text-center text-sm text-muted-foreground">
        {t("companion.workflows.empty")}
      </p>
    );
  } else {
    body = (
      <ul className="divide-y rounded-lg border">
        {files.map((file) => (
          <WorkflowRow key={`${file.source}/${file.file}`} file={file} />
        ))}
      </ul>
    );
  }

  return (
    <div className="w-full">
      <SectionHeader title={title}>
        <Button
          size="sm"
          variant="outline"
          disabled={!list.data}
          onClick={() => setCreating(true)}
        >
          <FilePlus2 className="mr-2 size-4" />
          {t("companion.workflows.new")}
        </Button>
      </SectionHeader>
      {body}
      <NewWorkflowDialog
        open={creating}
        onOpenChange={setCreating}
        files={files}
      />
    </div>
  );
}

/** A workflow file in the list; it opens the file's editor. */
function WorkflowRow({ file }: { file: CompanionWorkflowFile }) {
  const openWorkflow = useCompanionSettingsStore((state) => state.openWorkflow);
  return (
    <li>
      <button
        type="button"
        className="flex w-full items-center gap-3 px-3 py-2.5 text-left transition-colors hover-supported:bg-accent/50 focus-visible:outline-none focus-visible:ring-2 focus-visible:ring-inset focus-visible:ring-ring"
        onClick={() => {
          openWorkflow({ source: file.source, file: file.file });
          window.scrollTo(0, 0);
        }}
      >
        <WorkflowSourceIcon source={file.source} className="[&>svg]:size-5" />
        <div className="min-w-0 flex-1">
          <div className="flex flex-wrap items-center gap-1.5">
            <span className="truncate text-sm font-medium">
              {workflowFileLabel(file)}
            </span>
            {file.name && (
              <span className="break-all font-mono text-xs text-muted-foreground">
                {file.file}
              </span>
            )}
            <WorkflowFileBadges file={file} />
          </div>
          {file.error ? (
            <p className="truncate text-xs text-destructive">
              {file.error.message}
            </p>
          ) : (
            file.description && (
              <p className="truncate text-xs text-muted-foreground">
                {file.description}
              </p>
            )
          )}
        </div>
        <ChevronRight className="size-4 shrink-0 text-muted-foreground" />
      </button>
    </li>
  );
}
