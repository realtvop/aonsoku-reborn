import { type FormEvent, type ReactNode, useEffect, useState } from "react";
import { useTranslation } from "react-i18next";
import { Link } from "react-router-dom";
import { toast } from "react-toastify";
import {
  AlertDialog,
  AlertDialogAction,
  AlertDialogCancel,
  AlertDialogContent,
  AlertDialogDescription,
  AlertDialogFooter,
  AlertDialogHeader,
  AlertDialogTitle,
} from "@/app/components/ui/alert-dialog";
import { Button, buttonVariants } from "@/app/components/ui/button";
import {
  Dialog,
  DialogContent,
  DialogFooter,
  DialogHeader,
  DialogTitle,
} from "@/app/components/ui/dialog";
import { Input } from "@/app/components/ui/input";
import { Label } from "@/app/components/ui/label";
import {
  type WorkflowBusyRun,
  workflowBusyRuns,
  workflowErrorMessage,
} from "@/companion/errors";
import type { CompanionWorkflowFile } from "@/companion/types";
import {
  customFileTaken,
  customIdTaken,
  fileStem,
  idFrom,
  WORKFLOW_FILE_NAME,
  WORKFLOW_ID,
} from "@/companion/workflow-document";
import { ROUTES } from "@/routes/routesList";
import { useCompanionSettingsStore } from "@/store/companion-settings.store";

/** A question with only a title, such as "Discard your changes?". */
export function WorkflowConfirmDialog({
  open,
  onOpenChange,
  title,
  children,
  confirmLabel,
  destructive,
  onConfirm,
}: {
  open: boolean;
  onOpenChange: (open: boolean) => void;
  title: string;
  /** Shown under the title (a run count, the runs). */
  children?: ReactNode;
  confirmLabel: string;
  destructive?: boolean;
  onConfirm: () => void;
}) {
  const { t } = useTranslation();
  return (
    <AlertDialog open={open} onOpenChange={onOpenChange}>
      <AlertDialogContent aria-describedby={undefined}>
        <AlertDialogHeader>
          <AlertDialogTitle>{title}</AlertDialogTitle>
        </AlertDialogHeader>
        {children}
        <AlertDialogFooter>
          <AlertDialogCancel>{t("logout.dialog.cancel")}</AlertDialogCancel>
          <AlertDialogAction
            className={
              destructive
                ? buttonVariants({ variant: "destructive" })
                : undefined
            }
            onClick={onConfirm}
          >
            {confirmLabel}
          </AlertDialogAction>
        </AlertDialogFooter>
      </AlertDialogContent>
    </AlertDialog>
  );
}

/** Adds `.yml` to a name typed without an extension. */
const withExtension = (name: string) =>
  /\.ya?ml$/i.test(name) ? name : `${name}.yml`;

/**
 * Asks for a new custom file's name and its workflow id (New, Duplicate,
 * and Customize when the preset's name is taken). Until the id is edited
 * by hand, a new workflow's id follows the file name.
 */
export function WorkflowNameDialog({
  open,
  onOpenChange,
  title,
  confirmLabel,
  files,
  initialFile,
  initialId,
  fixedId = false,
  onSubmit,
}: {
  open: boolean;
  onOpenChange: (open: boolean) => void;
  title: string;
  confirmLabel: string;
  files: readonly CompanionWorkflowFile[];
  initialFile: string;
  /** Empty: follow the file name. */
  initialId: string;
  /** The id is kept (Customize); only the file is asked for. */
  fixedId?: boolean;
  onSubmit: (file: string, id: string) => void;
}) {
  const { t } = useTranslation();
  const [file, setFile] = useState(initialFile);
  const [id, setId] = useState(initialId);
  const [idEdited, setIdEdited] = useState(initialId !== "");
  const [tried, setTried] = useState(false);

  useEffect(() => {
    if (!open) return;
    setFile(initialFile);
    setId(initialId);
    setIdEdited(initialId !== "");
    setTried(false);
  }, [open, initialFile, initialId]);

  const name = withExtension(file.trim());
  const fileError = !WORKFLOW_FILE_NAME.test(name)
    ? t("companion.workflows.fileInvalid")
    : customFileTaken(files, name)
      ? t("companion.workflows.fileExists")
      : null;
  const idError = fixedId
    ? null
    : !WORKFLOW_ID.test(id)
      ? t("companion.workflows.idInvalid")
      : customIdTaken(files, id)
        ? t("companion.error.workflowIdTaken")
        : null;

  function submit(event: FormEvent<HTMLFormElement>) {
    event.preventDefault();
    setTried(true);
    if (fileError || idError) return;
    onOpenChange(false);
    onSubmit(name, id);
  }

  return (
    <Dialog open={open} onOpenChange={onOpenChange}>
      <DialogContent className="max-w-md" aria-describedby={undefined}>
        <DialogHeader>
          <DialogTitle>{title}</DialogTitle>
        </DialogHeader>
        <form className="flex flex-col gap-4" onSubmit={submit}>
          <div className="flex flex-col gap-1.5">
            <Label htmlFor="workflow-file-name">
              {t("companion.workflows.file")}
            </Label>
            <Input
              id="workflow-file-name"
              value={file}
              autoFocus
              spellCheck={false}
              autoCorrect="off"
              autoCapitalize="off"
              className="font-mono"
              onChange={(event) => {
                const value = event.target.value;
                setFile(value);
                if (!idEdited && !fixedId) {
                  setId(idFrom(fileStem(value.trim())));
                }
              }}
            />
            {tried && fileError && (
              <p className="text-xs text-destructive">{fileError}</p>
            )}
          </div>
          {!fixedId && (
            <div className="flex flex-col gap-1.5">
              <Label htmlFor="workflow-file-id">
                {t("companion.workflows.id")}
              </Label>
              <Input
                id="workflow-file-id"
                value={id}
                spellCheck={false}
                autoCorrect="off"
                autoCapitalize="off"
                className="font-mono"
                onChange={(event) => {
                  setId(event.target.value);
                  setIdEdited(true);
                }}
              />
              {tried && idError && (
                <p className="text-xs text-destructive">{idError}</p>
              )}
            </div>
          )}
          <DialogFooter>
            <Button type="submit">{confirmLabel}</Button>
          </DialogFooter>
        </form>
      </DialogContent>
    </Dialog>
  );
}

type BusyKind = "save" | "delete";

/**
 * Saving or deleting a workflow that queued or running runs use answers
 * `WORKFLOW_BUSY`. `guard` tries without force; then it names the runs
 * and offers to go ahead anyway (they keep the version they started
 * with). Other errors become a toast.
 */
export function useWorkflowBusyGuard() {
  const { t } = useTranslation();
  const [pending, setPending] = useState<{
    kind: BusyKind;
    name: string;
    runs: WorkflowBusyRun[];
    retry: () => Promise<void>;
  } | null>(null);

  /** Runs `task`; true when it succeeded. */
  async function guard(
    kind: BusyKind,
    name: string,
    task: (force: boolean) => Promise<void>,
  ): Promise<boolean> {
    try {
      await task(false);
      return true;
    } catch (error) {
      const runs = workflowBusyRuns(error);
      if (runs) {
        setPending({ kind, name, runs, retry: () => task(true) });
      } else {
        toast.error(workflowErrorMessage(error, t));
      }
      return false;
    }
  }

  async function confirm() {
    const current = pending;
    setPending(null);
    if (!current) return;
    try {
      await current.retry();
    } catch (error) {
      toast.error(workflowErrorMessage(error, t));
    }
  }

  const deleting = pending?.kind === "delete";
  const count = pending?.runs.length ?? 0;
  const inUse = t("companion.workflows.inUse", { count });
  const dialog = (
    <AlertDialog
      open={pending !== null}
      onOpenChange={(open) => !open && setPending(null)}
    >
      <AlertDialogContent
        // Saving has its run count as the title and nothing under it.
        {...(deleting ? {} : { "aria-describedby": undefined })}
      >
        <AlertDialogHeader>
          <AlertDialogTitle>
            {deleting
              ? t("companion.workflows.deleteTitle", { name: pending?.name })
              : inUse}
          </AlertDialogTitle>
          {deleting && <AlertDialogDescription>{inUse}</AlertDialogDescription>}
        </AlertDialogHeader>
        <ul className="flex max-h-40 flex-col gap-1 overflow-y-auto text-sm">
          {pending?.runs.map((run) => (
            <li key={run.id} className="truncate">
              <Link
                to={ROUTES.COMPANION.RUN.PAGE(run.id)}
                className="underline-offset-2 hover:underline"
                onClick={() => setPending(null)}
              >
                {run.workflowName}
              </Link>
            </li>
          ))}
        </ul>
        <AlertDialogFooter>
          <AlertDialogCancel>{t("logout.dialog.cancel")}</AlertDialogCancel>
          <AlertDialogAction
            className={
              deleting ? buttonVariants({ variant: "destructive" }) : undefined
            }
            onClick={confirm}
          >
            {deleting
              ? t("companion.workflows.deleteAnyway")
              : t("companion.workflows.saveAnyway")}
          </AlertDialogAction>
        </AlertDialogFooter>
      </AlertDialogContent>
    </AlertDialog>
  );

  return { guard, dialog };
}

/**
 * New workflow: asks for the file name and id, then opens an editor on a
 * template that is saved only when the user saves it.
 */
export function NewWorkflowDialog({
  open,
  onOpenChange,
  files,
}: {
  open: boolean;
  onOpenChange: (open: boolean) => void;
  files: readonly CompanionWorkflowFile[];
}) {
  const { t } = useTranslation();
  const openWorkflow = useCompanionSettingsStore((state) => state.openWorkflow);
  return (
    <WorkflowNameDialog
      open={open}
      onOpenChange={onOpenChange}
      title={t("companion.workflows.new")}
      confirmLabel={t("companion.workflows.create")}
      files={files}
      initialFile=""
      initialId=""
      onSubmit={(file, id) => {
        openWorkflow({ source: "custom", file, newId: id });
        window.scrollTo(0, 0);
      }}
    />
  );
}
