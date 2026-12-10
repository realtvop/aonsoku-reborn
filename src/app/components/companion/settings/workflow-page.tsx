import {
  CircleCheck,
  Copy,
  ListChecks,
  Loader2,
  PencilLine,
  Trash2,
} from "lucide-react";
import { useEffect, useMemo, useRef, useState } from "react";
import { useTranslation } from "react-i18next";
import { toast } from "react-toastify";
import { SectionHeader } from "@/app/components/companion/settings/section-header";
import {
  useWorkflowBusyGuard,
  WorkflowConfirmDialog,
  WorkflowNameDialog,
} from "@/app/components/companion/settings/workflow-dialogs";
import { WorkflowForm } from "@/app/components/companion/settings/workflow-form";
import {
  WorkflowFileBadges,
  workflowFileLabel,
} from "@/app/components/companion/settings/workflow-status";
import {
  selectLine,
  WorkflowYamlEditor,
} from "@/app/components/companion/settings/workflow-yaml";
import { Badge } from "@/app/components/ui/badge";
import { Button } from "@/app/components/ui/button";
import {
  Tabs,
  TabsContent,
  TabsList,
  TabsTrigger,
} from "@/app/components/ui/tabs";
import { workflowErrorMessage, workflowLineLabel } from "@/companion/errors";
import type {
  CompanionWorkflowContent,
  CompanionWorkflowDocument,
  CompanionWorkflowFileList,
  CompanionWorkflowProblem,
} from "@/companion/types";
import {
  asObject,
  customFileTaken,
  customIdTaken,
  fileStem,
  freeFileName,
  freeName,
  idFrom,
  isPlainObject,
  ROOT_KEYS,
  setKey,
  workflowTemplate,
  yamlWithId,
} from "@/companion/workflow-document";
import {
  useCompanionWorkflowCheck,
  useCompanionWorkflowConvert,
  useCompanionWorkflowFile,
  useCompanionWorkflowFiles,
  useCompanionWorkflowMutations,
} from "@/queries/companion";
import {
  type CompanionWorkflowTarget,
  type CompanionWorkflowEditorMode as Mode,
  useCompanionSettingsStore,
} from "@/store/companion-settings.store";

/** How long typing pauses before the workflow is checked. */
const CHECK_DELAY = 600;

/** What the editor holds. */
interface Draft {
  mode: Mode;
  /** The YAML editor's text. */
  yaml: string;
  /** The form's document. */
  document: unknown;
  /**
   * The YAML the document was read from (or converted to), with the
   * document as JSON: while the form leaves the document as it was, that
   * text is the content, comments and layout included.
   */
  origin: { yaml: string; json: string } | null;
  /** A key is empty or used twice in the form. */
  problems: boolean;
  /** Bumped when the document is replaced, so the form starts over. */
  revision: number;
  /** The saved version the draft started from. */
  base: CompanionWorkflowDocument | null;
}

const json = (value: unknown) => JSON.stringify(value ?? null);

function draftFrom(
  content: { yaml: string; document: unknown },
  mode: Mode,
  revision: number,
  base: CompanionWorkflowDocument | null,
): Draft {
  return {
    // The form needs a document that parses into a map.
    mode: isPlainObject(content.document) ? mode : "yaml",
    yaml: content.yaml,
    document: content.document,
    origin: { yaml: content.yaml, json: json(content.document) },
    problems: false,
    revision,
    base,
  };
}

/** What saving would send: the YAML, or the form's document. */
function contentOf(draft: Draft): CompanionWorkflowContent {
  if (draft.mode === "yaml") return { yaml: draft.yaml };
  if (draft.origin && json(draft.document) === draft.origin.json) {
    return { yaml: draft.origin.yaml };
  }
  return { document: draft.document };
}

function sameContent(
  content: CompanionWorkflowContent,
  file: CompanionWorkflowDocument | null,
) {
  if (!file) return false;
  return "yaml" in content
    ? content.yaml === file.yaml
    : json(content.document) === json(file.document);
}

/** The content with another workflow id. */
function withId(
  content: CompanionWorkflowContent,
  id: string,
): CompanionWorkflowContent {
  return "yaml" in content
    ? { yaml: yamlWithId(content.yaml, id) }
    : { document: setKey(asObject(content.document), "id", id, ROOT_KEYS) };
}

/**
 * One workflow file's page: Form and YAML editors over the same content,
 * with the check, saving, deleting, duplicating and customizing.
 */
export function CompanionWorkflowPage({
  target,
}: {
  target: CompanionWorkflowTarget;
}) {
  const { t } = useTranslation();
  const isNew = target.newId !== undefined;
  const list = useCompanionWorkflowFiles();
  const detail = useCompanionWorkflowFile(isNew ? null : target);
  const saved = isNew ? null : (detail.data ?? null);

  if (!list.data || (!isNew && !saved)) {
    const error = list.error ?? detail.error;
    if (error) {
      return (
        <p className="text-sm text-destructive">
          {workflowErrorMessage(error, t)}
        </p>
      );
    }
    return (
      <div className="flex justify-center py-10">
        <Loader2 className="size-5 animate-spin text-muted-foreground" />
      </div>
    );
  }
  return <WorkflowEditor target={target} list={list.data} saved={saved} />;
}

type Naming = {
  kind: "duplicate" | "customize";
  file: string;
  id: string;
  /** Customize keeps the preset's id. */
  fixedId: boolean;
};

function WorkflowEditor({
  target,
  list,
  saved,
}: {
  target: CompanionWorkflowTarget;
  list: CompanionWorkflowFileList;
  /** The file as saved; null for a new one. */
  saved: CompanionWorkflowDocument | null;
}) {
  const { t } = useTranslation();
  const preferredMode = useCompanionSettingsStore(
    (state) => state.workflowMode,
  );
  const setWorkflowMode = useCompanionSettingsStore(
    (state) => state.setWorkflowMode,
  );
  const setDirty = useCompanionSettingsStore((state) => state.setDirty);
  const open = useCompanionSettingsStore((state) => state.open);
  const openWorkflow = useCompanionSettingsStore((state) => state.openWorkflow);
  const { saveWorkflow, deleteWorkflow } = useCompanionWorkflowMutations();
  const convert = useCompanionWorkflowConvert();
  const { guard, dialog: busyDialog } = useWorkflowBusyGuard();
  const editor = useRef<HTMLTextAreaElement>(null);

  const isNew = target.newId !== undefined;
  const readOnly = target.source === "preset";
  // Its own id does not count as taken while a custom file is checked.
  const checkFile = target.source === "custom" ? target.file : null;
  const label = saved ? workflowFileLabel(saved) : fileStem(target.file);

  const [draft, setDraft] = useState<Draft>(() =>
    draftFrom(
      saved ??
        workflowTemplate(
          target.newId ?? "",
          fileStem(target.file),
          list.stepTypes,
        ),
      preferredMode,
      0,
      saved,
    ),
  );
  const [converting, setConverting] = useState(false);
  const [checked, setChecked] = useState(false);
  const [confirm, setConfirm] = useState<"delete" | "discard" | null>(null);
  const [naming, setNaming] = useState<Naming | null>(null);

  const content = useMemo(() => contentOf(draft), [draft]);
  const dirty = !sameContent(content, saved);
  const formBlocked = draft.mode === "form" && draft.problems;

  useEffect(() => {
    setDirty(dirty);
  }, [dirty, setDirty]);
  useEffect(() => () => setDirty(false), [setDirty]);

  // The file changed on the server (edited by hand, or read again after a
  // save): show it, unless it is being edited here.
  useEffect(() => {
    if (!saved) return;
    setDraft((current) => {
      if (current.base === saved) return current;
      if (!current.base || current.base.yaml === saved.yaml) {
        return { ...current, base: saved };
      }
      return sameContent(contentOf(current), current.base)
        ? draftFrom(saved, current.mode, current.revision + 1, saved)
        : { ...current, base: saved };
    });
  }, [saved]);

  // Checks run while the content differs from the saved file, and after
  // Check; a pause in typing sends one.
  const wanted = dirty || checked ? content : null;
  const [checking, setChecking] = useState<CompanionWorkflowContent | null>(
    null,
  );
  useEffect(() => {
    if (!wanted) {
      setChecking(null);
      return;
    }
    const timer = window.setTimeout(() => setChecking(wanted), CHECK_DELAY);
    return () => window.clearTimeout(timer);
  }, [wanted]);
  const check = useCompanionWorkflowCheck(checking, checkFile);
  const busyChecking =
    wanted !== null && (wanted !== checking || check.isFetching);
  const fetching = wanted !== null && check.isFetching;

  const problem: CompanionWorkflowProblem | null = wanted
    ? (check.data?.error ?? null)
    : (saved?.error ?? null);
  const warnings = wanted
    ? (check.data?.warnings ?? [])
    : (saved?.warnings ?? []);
  const valid =
    checked &&
    !busyChecking &&
    !check.error &&
    check.data?.ok === true &&
    check.data.warnings.length === 0;

  function runCheck() {
    setChecked(true);
    setChecking(content);
  }

  async function switchMode(mode: Mode) {
    if (mode === draft.mode || converting) return;
    if (mode === "yaml") {
      if (draft.problems) return;
      const next = contentOf(draft);
      if ("yaml" in next) {
        setDraft((current) => ({ ...current, mode, yaml: next.yaml }));
        setWorkflowMode(mode);
        return;
      }
      const document = draft.document;
      setConverting(true);
      try {
        const result = await convert({ document }, checkFile);
        setDraft((current) =>
          current.document !== document
            ? current
            : {
                ...current,
                mode,
                yaml: result.yaml,
                origin: { yaml: result.yaml, json: json(document) },
              },
        );
        setWorkflowMode(mode);
      } catch (error) {
        toast.error(workflowErrorMessage(error, t));
      } finally {
        setConverting(false);
      }
      return;
    }

    const yaml = draft.yaml;
    if (
      draft.origin?.yaml === yaml &&
      isPlainObject(draft.document) &&
      json(draft.document) === draft.origin.json
    ) {
      setDraft((current) => ({
        ...current,
        mode,
        problems: false,
        revision: current.revision + 1,
      }));
      setWorkflowMode(mode);
      return;
    }
    setConverting(true);
    try {
      const result = await convert({ yaml }, checkFile);
      if (!isPlainObject(result.document)) {
        // It does not parse into a map: stay here and show why.
        runCheck();
        return;
      }
      const document = result.document;
      setDraft((current) =>
        current.yaml !== yaml
          ? current
          : {
              ...current,
              mode,
              document,
              origin: { yaml, json: json(document) },
              problems: false,
              revision: current.revision + 1,
            },
      );
      setWorkflowMode(mode);
    } catch (error) {
      toast.error(workflowErrorMessage(error, t));
    } finally {
      setConverting(false);
    }
  }

  async function save() {
    if (readOnly || formBlocked || saveWorkflow.isPending) return;
    const file = target.file;
    if (isNew && customFileTaken(list.files, file)) {
      toast.error(t("companion.workflows.fileExists"));
      return;
    }
    const body = content;
    await guard("save", label, async (force) => {
      const result = await saveWorkflow.mutateAsync({
        file,
        content: body,
        force,
      });
      toast.success(t("companion.workflows.saved"));
      if (isNew) {
        openWorkflow({ source: "custom", file: result.file }, true);
        return;
      }
      setChecked(false);
      setDraft((current) => {
        // Typed on while it saved: keep that.
        if (json(contentOf(current)) !== json(body)) {
          return { ...current, base: result };
        }
        const same = json(result.document) === json(current.document);
        return draftFrom(
          result,
          current.mode,
          current.revision + (same ? 0 : 1),
          result,
        );
      });
    });
  }

  async function remove() {
    await guard("delete", label, async (force) => {
      await deleteWorkflow.mutateAsync({ file: target.file, force });
      toast.success(t("companion.workflows.deleted"));
      open("workflows", true);
    });
  }

  function discard() {
    if (!saved) return;
    setChecked(false);
    setDraft((current) =>
      draftFrom(saved, current.mode, current.revision + 1, saved),
    );
  }

  /** Saves a copy as a new custom file and opens it. */
  async function createCopy(next: Naming) {
    const source: CompanionWorkflowContent =
      next.kind === "customize" && saved ? { yaml: saved.yaml } : content;
    const body =
      next.kind === "customize" && next.id === saved?.id
        ? source
        : withId(source, next.id);
    await guard("save", next.file, async (force) => {
      await saveWorkflow.mutateAsync({ file: next.file, content: body, force });
      toast.success(t("companion.workflows.saved"));
      openWorkflow({ source: "custom", file: next.file }, true);
    });
  }

  function duplicate() {
    const current = asObject(draft.document).id;
    const id =
      typeof current === "string" && current
        ? current
        : (saved?.id ?? idFrom(fileStem(target.file)));
    setNaming({
      kind: "duplicate",
      file: freeFileName(list.files, `${fileStem(target.file)}-copy`),
      id: freeName(
        idFrom(`${id}-copy`),
        (name) => customIdTaken(list.files, name),
        "-",
      ),
      fixedId: false,
    });
  }

  /**
   * A custom copy of a preset, with its id under its file name. A preset a
   * custom file already replaces opens that file instead.
   */
  function customize() {
    if (!saved) return;
    const id = saved.id;
    const custom = id
      ? list.files.filter((file) => file.source === "custom" && file.id === id)
      : [];
    const replacing = custom.find((file) => file.active) ?? custom[0];
    if (replacing) {
      openWorkflow({ source: "custom", file: replacing.file });
      return;
    }
    if (!id || customFileTaken(list.files, target.file)) {
      setNaming({
        kind: "customize",
        file: freeFileName(list.files, fileStem(target.file)),
        id: id ?? "",
        fixedId: Boolean(id),
      });
      return;
    }
    createCopy({ kind: "customize", file: target.file, id, fixedId: true });
  }

  const errorLine =
    draft.mode === "yaml" && problem?.line ? problem.line : null;
  const lineLabel =
    draft.mode === "yaml" && problem
      ? workflowLineLabel(problem.line, problem.column, t)
      : null;

  return (
    <div className="w-full">
      <SectionHeader
        className="mb-4"
        title={<span className="break-words">{label}</span>}
        description={
          <div className="flex flex-wrap items-center gap-1.5">
            <span className="mr-1 break-all font-mono text-xs">
              {target.file}
            </span>
            {saved ? (
              <WorkflowFileBadges file={saved} />
            ) : (
              <Badge variant="outline" className="px-1.5 py-0 text-[10px]">
                {t("companion.workflows.source.custom")}
              </Badge>
            )}
          </div>
        }
      />

      <Tabs
        value={draft.mode}
        onValueChange={(value) => switchMode(value as Mode)}
      >
        <div className="flex flex-wrap items-center gap-2">
          <TabsList className="h-9">
            <TabsTrigger value="form" disabled={converting} className="py-1">
              {t("companion.workflows.form")}
            </TabsTrigger>
            <TabsTrigger
              value="yaml"
              disabled={converting || formBlocked}
              className="py-1"
            >
              {t("companion.workflows.yaml")}
            </TabsTrigger>
          </TabsList>
          {converting && (
            <Loader2 className="size-4 animate-spin text-muted-foreground" />
          )}
          <div className="ml-auto flex flex-wrap items-center justify-end gap-2">
            {dirty && saved && !readOnly && (
              <Button
                size="sm"
                variant="ghost"
                onClick={() => setConfirm("discard")}
              >
                {t("companion.workflows.discard")}
              </Button>
            )}
            <Button
              size="sm"
              variant="outline"
              disabled={converting}
              onClick={runCheck}
            >
              {fetching ? (
                <Loader2 className="mr-2 size-4 animate-spin" />
              ) : (
                <ListChecks className="mr-2 size-4" />
              )}
              {t("companion.workflows.check")}
            </Button>
            {saved && (
              <Button
                size="sm"
                variant="outline"
                disabled={formBlocked || converting}
                onClick={duplicate}
              >
                <Copy className="mr-2 size-4" />
                {t("companion.workflows.duplicate")}
              </Button>
            )}
            {readOnly && (
              <Button size="sm" variant="outline" onClick={customize}>
                <PencilLine className="mr-2 size-4" />
                {t("companion.workflows.customize")}
              </Button>
            )}
            {saved && !readOnly && (
              <Button
                size="sm"
                variant="outline"
                className="text-destructive hover-supported:text-destructive"
                disabled={deleteWorkflow.isPending}
                onClick={() => setConfirm("delete")}
              >
                <Trash2 className="mr-2 size-4" />
                {t("companion.workflows.delete")}
              </Button>
            )}
            {!readOnly && (
              <Button
                size="sm"
                disabled={
                  !dirty || formBlocked || converting || saveWorkflow.isPending
                }
                onClick={save}
              >
                {saveWorkflow.isPending && (
                  <Loader2 className="mr-2 size-4 animate-spin" />
                )}
                {t("companion.workflows.save")}
              </Button>
            )}
          </div>
        </div>

        <CheckResult
          problem={problem}
          lineLabel={lineLabel}
          warnings={warnings}
          failure={
            wanted && check.error ? workflowErrorMessage(check.error, t) : null
          }
          valid={valid}
          onLine={
            errorLine ? () => selectLine(editor.current, errorLine) : undefined
          }
        />

        <TabsContent value="form" className="mt-4">
          {isPlainObject(draft.document) && (
            <WorkflowForm
              key={draft.revision}
              initial={draft.document}
              stepTypes={list.stepTypes}
              allowShellSteps={list.allowShellSteps}
              readOnly={readOnly}
              onChange={(document, problems) =>
                setDraft((current) => ({ ...current, document, problems }))
              }
            />
          )}
        </TabsContent>
        <TabsContent value="yaml" className="mt-4">
          <WorkflowYamlEditor
            editorRef={editor}
            value={draft.yaml}
            readOnly={readOnly || converting}
            errorLine={errorLine}
            onChange={(yaml) => setDraft((current) => ({ ...current, yaml }))}
          />
        </TabsContent>
      </Tabs>

      <WorkflowConfirmDialog
        open={confirm === "delete"}
        onOpenChange={(value) => !value && setConfirm(null)}
        title={t("companion.workflows.deleteTitle", { name: label })}
        confirmLabel={t("companion.workflows.delete")}
        destructive
        onConfirm={() => {
          setConfirm(null);
          remove();
        }}
      />
      <WorkflowConfirmDialog
        open={confirm === "discard"}
        onOpenChange={(value) => !value && setConfirm(null)}
        title={t("companion.workflows.unsaved")}
        confirmLabel={t("companion.workflows.discard")}
        destructive
        onConfirm={() => {
          setConfirm(null);
          discard();
        }}
      />
      <WorkflowNameDialog
        open={naming !== null}
        onOpenChange={(value) => !value && setNaming(null)}
        title={t(
          naming?.kind === "customize"
            ? "companion.workflows.customize"
            : "companion.workflows.duplicate",
        )}
        confirmLabel={t("companion.workflows.create")}
        files={list.files}
        initialFile={naming?.file ?? ""}
        initialId={naming?.id ?? ""}
        fixedId={naming?.fixedId}
        onSubmit={(file, id) => {
          if (naming) createCopy({ ...naming, file, id });
        }}
      />
      {busyDialog}
    </div>
  );
}

/** The check's answer: the problem with its line, warnings, or none. */
function CheckResult({
  problem,
  lineLabel,
  warnings,
  failure,
  valid,
  onLine,
}: {
  problem: CompanionWorkflowProblem | null;
  lineLabel: string | null;
  warnings: readonly string[];
  /** The check itself failed. */
  failure: string | null;
  valid: boolean;
  /** Selects the problem's line in the YAML editor. */
  onLine?: () => void;
}) {
  const { t } = useTranslation();
  if (!problem && warnings.length === 0 && !failure && !valid) return null;
  return (
    <div className="mt-4 flex flex-col gap-2 text-sm">
      {failure && <p className="text-destructive">{failure}</p>}
      {problem && (
        <div className="flex flex-wrap items-baseline gap-x-2 gap-y-1 rounded-md border border-destructive/50 bg-destructive/10 px-3 py-2 text-destructive">
          <span className="min-w-0 break-words">
            {t("companion.error.invalidWorkflow", { message: problem.message })}
          </span>
          {lineLabel &&
            (onLine ? (
              <button
                type="button"
                className="shrink-0 font-medium underline underline-offset-2"
                onClick={onLine}
              >
                {lineLabel}
              </button>
            ) : (
              <span className="shrink-0 font-medium">{lineLabel}</span>
            ))}
        </div>
      )}
      {warnings.length > 0 && (
        <div className="rounded-md border border-amber-500/50 bg-amber-500/10 px-3 py-2">
          <p className="text-xs font-medium uppercase tracking-wide text-amber-700 dark:text-amber-400">
            {t("companion.workflows.warnings")}
          </p>
          <ul className="mt-1 flex list-disc flex-col gap-0.5 pl-5">
            {warnings.map((warning) => (
              <li key={warning} className="break-words">
                {warning}
              </li>
            ))}
          </ul>
        </div>
      )}
      {valid && (
        <p className="flex items-center gap-1.5 text-emerald-600 dark:text-emerald-400">
          <CircleCheck className="size-4" />
          {t("companion.workflows.valid")}
        </p>
      )}
    </div>
  );
}
