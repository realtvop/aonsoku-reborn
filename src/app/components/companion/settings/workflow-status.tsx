import { EyeOff, FileCode2, FileLock2, TriangleAlert } from "lucide-react";
import { useTranslation } from "react-i18next";
import { Badge } from "@/app/components/ui/badge";
import type { CompanionWorkflowFile } from "@/companion/types";
import { cn } from "@/lib/utils";

/** What a workflow file is called in lists: its name, else its file. */
export function workflowFileLabel(file: CompanionWorkflowFile) {
  return file.name || file.file;
}

/** A file that parses but is not the one in effect for its id. */
export const isReplaced = (file: CompanionWorkflowFile) =>
  !file.active && !file.error;

/** Built-in (read-only) or custom, as an icon for lists. */
export function WorkflowSourceIcon({
  source,
  className,
}: {
  source: CompanionWorkflowFile["source"];
  className?: string;
}) {
  const { t } = useTranslation();
  const label = t(`companion.workflows.source.${source}`);
  const Icon = source === "preset" ? FileLock2 : FileCode2;
  return (
    <span
      role="img"
      aria-label={label}
      title={label}
      className={cn("flex shrink-0 text-muted-foreground", className)}
    >
      <Icon className="size-4" aria-hidden="true" />
    </span>
  );
}

/** Marks a broken file, or one another file replaces. */
export function WorkflowFileMark({
  file,
  className,
}: {
  file: CompanionWorkflowFile;
  className?: string;
}) {
  const { t } = useTranslation();
  if (!file.error && !isReplaced(file)) return null;
  const label = t(
    file.error ? "companion.workflows.broken" : "companion.workflows.replaced",
  );
  const Icon = file.error ? TriangleAlert : EyeOff;
  return (
    <span
      role="img"
      aria-label={label}
      title={label}
      className={cn(
        "flex shrink-0",
        file.error ? "text-destructive" : "text-muted-foreground",
        className,
      )}
    >
      <Icon className="size-4" aria-hidden="true" />
    </span>
  );
}

const badgeClass = "px-1.5 py-0 text-[10px]";

/** A file's state as badges: source, replacing or replaced, broken. */
export function WorkflowFileBadges({ file }: { file: CompanionWorkflowFile }) {
  const { t } = useTranslation();
  return (
    <>
      <Badge variant="outline" className={badgeClass}>
        {t(`companion.workflows.source.${file.source}`)}
      </Badge>
      {file.replacesPreset && (
        <Badge variant="secondary" className={badgeClass}>
          {t("companion.workflows.replacesPreset")}
        </Badge>
      )}
      {isReplaced(file) && (
        <Badge variant="secondary" className={badgeClass}>
          {t("companion.workflows.replaced")}
        </Badge>
      )}
      {file.error && (
        <Badge variant="destructive" className={badgeClass}>
          {t("companion.workflows.broken")}
        </Badge>
      )}
    </>
  );
}
