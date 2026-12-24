import { Loader2 } from "lucide-react";
import { FormEvent, useEffect, useMemo, useState } from "react";
import { useTranslation } from "react-i18next";
import { useNavigate } from "react-router-dom";
import { toast } from "react-toastify";
import { Button } from "@/app/components/ui/button";
import {
  Dialog,
  DialogContent,
  DialogDescription,
  DialogFooter,
  DialogHeader,
  DialogTitle,
} from "@/app/components/ui/dialog";
import { Input } from "@/app/components/ui/input";
import { Label } from "@/app/components/ui/label";
import {
  Select,
  SelectContent,
  SelectItem,
  SelectTrigger,
  SelectValue,
} from "@/app/components/ui/select";
import { Switch } from "@/app/components/ui/switch";
import { CompanionError } from "@/companion/client";
import { companionErrorMessage } from "@/companion/errors";
import type { WorkflowInputSpec, WorkflowSummary } from "@/companion/types";
import { useCompanionMutations, useWorkflows } from "@/queries/companion";
import { ROUTES } from "@/routes/routesList";
import type { CompanionDownloadTarget } from "@/store/companion-download.store";

type Values = Record<string, string | boolean>;
const SELECTED_PROVIDER = `provider/\${{ inputs.provider }}`;

function defaults(workflow: WorkflowSummary | undefined, preset: Values) {
  const values: Values = {};
  for (const [name, spec] of Object.entries(workflow?.inputs ?? {})) {
    if (name in preset) values[name] = preset[name];
    else if (spec.type === "boolean") values[name] = spec.default === true;
    else values[name] = spec.default === undefined ? "" : String(spec.default);
  }
  return values;
}

function localProblem(spec: WorkflowInputSpec, value: string | boolean) {
  if (spec.type === "boolean") return null;
  const text = String(value).trim();
  if (!text) return spec.required ? "companion.trigger.required" : null;
  if (spec.pattern) {
    try {
      if (!new RegExp(spec.pattern).test(text))
        return "companion.trigger.invalid";
    } catch {
      return null;
    }
  }
  if (spec.type === "number" && !Number.isFinite(Number(text))) {
    return "companion.trigger.invalid";
  }
  if (spec.type === "select" && !spec.options?.includes(text)) {
    return "companion.trigger.invalid";
  }
  return null;
}

interface RunTriggerDialogProps {
  open: boolean;
  onOpenChange: (open: boolean) => void;
  discoveryResult?: CompanionDownloadTarget | null;
}

/** Builds the trigger form from a workflow's `inputs` schema. */
export function RunTriggerDialog({
  open,
  onOpenChange,
  discoveryResult,
}: RunTriggerDialogProps) {
  const { t } = useTranslation();
  const navigate = useNavigate();
  const workflows = useWorkflows(open);
  const { triggerRun } = useCompanionMutations();
  const list = useMemo(() => {
    const all = workflows.data?.workflows ?? [];
    if (!discoveryResult) return all;
    const available = all.filter(
      (workflow) =>
        workflow.available &&
        (!workflow.steps.some((step) => step.uses === SELECTED_PROVIDER) ||
          workflow.inputs.provider?.options?.includes(
            discoveryResult.provider,
          )),
    );
    const ids = discoveryResult.downloadWorkflowIds;
    if (ids) {
      return ids.flatMap((id) =>
        available.filter((workflow) => workflow.id === id),
      );
    }
    return available.filter(
      (workflow) =>
        // A song of the player has no link, only its ID.
        ((discoveryResult.sourceUrl || !workflow.inputs.url?.required) &&
          workflow.steps.some(
            (step) =>
              step.uses === `provider/${discoveryResult.provider}` ||
              step.uses === SELECTED_PROVIDER,
          )) ||
        (workflow.id === discoveryResult.recommendedWorkflowId &&
          !workflow.steps.some((step) => step.uses?.startsWith("provider/"))),
    );
  }, [workflows.data, discoveryResult]);
  const [selected, setSelected] = useState<string>("");
  const [values, setValues] = useState<Values>({});
  const [errors, setErrors] = useState<Record<string, string>>({});
  const workflow = useMemo(
    () => list.find((item) => item.id === selected),
    [list, selected],
  );

  useEffect(() => {
    setSelected((current) => {
      if (!open) return "";
      if (list.some((item) => item.id === current)) return current;
      return (
        list.find((item) => item.id === discoveryResult?.recommendedWorkflowId)
          ?.id ??
        list.find((item) => item.available)?.id ??
        list[0]?.id ??
        ""
      );
    });
  }, [open, list, discoveryResult]);

  const sourceLocked =
    !!discoveryResult &&
    workflow?.steps.some((step) => step.uses === SELECTED_PROVIDER);

  useEffect(() => {
    const preset: Values = discoveryResult
      ? {
          ...(discoveryResult.sourceUrl
            ? { url: discoveryResult.sourceUrl }
            : {}),
          external_id: discoveryResult.externalId,
          media_type: discoveryResult.type,
          ...(sourceLocked ? { provider: discoveryResult.provider } : {}),
        }
      : {};
    setValues(defaults(workflow, preset));
    setErrors({});
  }, [workflow, discoveryResult, sourceLocked]);

  async function handleSubmit(event: FormEvent<HTMLFormElement>) {
    event.preventDefault();
    if (!workflow) return;
    const problems: Record<string, string> = {};
    for (const [name, spec] of Object.entries(workflow.inputs)) {
      const problem = localProblem(spec, values[name] ?? "");
      if (problem) problems[name] = t(problem);
    }
    setErrors(problems);
    if (Object.keys(problems).length > 0) return;

    const inputs: Record<string, unknown> = {};
    for (const [name, spec] of Object.entries(workflow.inputs)) {
      const value = values[name];
      if (spec.type === "boolean") inputs[name] = value === true;
      else if (String(value).trim() === "") continue;
      else if (spec.type === "number") inputs[name] = Number(value);
      else inputs[name] = String(value).trim();
    }
    try {
      const run = await triggerRun.mutateAsync({
        workflowId: workflow.id,
        inputs,
      });
      toast.success(t("companion.trigger.started"));
      onOpenChange(false);
      navigate(ROUTES.COMPANION.RUN.PAGE(run.id));
    } catch (error) {
      const fields =
        error instanceof CompanionError
          ? (error.details.inputs as Record<string, string> | undefined)
          : undefined;
      if (fields) setErrors(fields);
      else toast.error(companionErrorMessage(error, t));
    }
  }

  return (
    <Dialog open={open} onOpenChange={onOpenChange}>
      <DialogContent className="max-h-[90dvh] overflow-y-auto sm:max-w-lg">
        <DialogHeader>
          <DialogTitle>{t("companion.trigger.title")}</DialogTitle>
          {workflow?.description && (
            <DialogDescription>{workflow.description}</DialogDescription>
          )}
        </DialogHeader>
        {workflows.isPending ? (
          <div className="flex justify-center py-8">
            <Loader2 className="size-5 animate-spin text-muted-foreground" />
          </div>
        ) : workflows.isError ? (
          <p className="py-6 text-center text-sm text-destructive">
            {companionErrorMessage(workflows.error, t)}
          </p>
        ) : list.length === 0 ? (
          <p className="py-6 text-center text-sm text-muted-foreground">
            {t(
              discoveryResult
                ? "companion.trigger.noMatchingWorkflows"
                : "companion.trigger.noWorkflows",
            )}
          </p>
        ) : (
          <form onSubmit={handleSubmit} className="flex flex-col gap-4">
            <div className="flex flex-col gap-1.5">
              <Label>{t("companion.trigger.workflow")}</Label>
              <Select value={selected} onValueChange={setSelected}>
                <SelectTrigger>
                  <SelectValue />
                </SelectTrigger>
                <SelectContent>
                  {list.map((item) => (
                    <SelectItem key={item.id} value={item.id}>
                      {item.name}
                    </SelectItem>
                  ))}
                </SelectContent>
              </Select>
              {workflow && !workflow.available && (
                <p className="text-xs text-destructive">
                  {t("companion.trigger.unavailable", {
                    reason: workflow.unavailableReason,
                  })}
                </p>
              )}
            </div>
            {workflow &&
              Object.entries(workflow.inputs).map(([name, spec]) => (
                <InputField
                  key={`${workflow.id}-${name}`}
                  name={name}
                  spec={spec}
                  value={values[name] ?? ""}
                  error={errors[name]}
                  disabled={sourceLocked && name === "provider"}
                  onChange={(value) =>
                    setValues((current) => ({ ...current, [name]: value }))
                  }
                />
              ))}
            <DialogFooter>
              <Button
                type="submit"
                disabled={!workflow?.available || triggerRun.isPending}
              >
                {triggerRun.isPending && (
                  <Loader2 className="mr-2 size-4 animate-spin" />
                )}
                {t("companion.trigger.start")}
              </Button>
            </DialogFooter>
          </form>
        )}
      </DialogContent>
    </Dialog>
  );
}

function InputField({
  name,
  spec,
  value,
  error,
  disabled,
  onChange,
}: {
  name: string;
  spec: WorkflowInputSpec;
  value: string | boolean;
  error?: string;
  disabled?: boolean;
  onChange: (value: string | boolean) => void;
}) {
  const id = `companion-input-${name}`;
  const label = (
    <Label htmlFor={id}>
      {spec.label}
      {spec.required && <span className="text-destructive"> *</span>}
    </Label>
  );
  let control: JSX.Element;
  if (spec.type === "boolean") {
    return (
      <div className="flex items-center justify-between gap-3">
        <div className="flex flex-col gap-0.5">
          {label}
          {spec.description && (
            <span className="text-xs text-muted-foreground">
              {spec.description}
            </span>
          )}
        </div>
        <Switch id={id} checked={value === true} onCheckedChange={onChange} />
      </div>
    );
  }
  if (spec.type === "select") {
    control = (
      <Select
        value={String(value)}
        onValueChange={onChange}
        disabled={disabled}
      >
        <SelectTrigger id={id}>
          <SelectValue />
        </SelectTrigger>
        <SelectContent>
          {(spec.options ?? []).map((option) => (
            <SelectItem key={option} value={option}>
              {option}
            </SelectItem>
          ))}
        </SelectContent>
      </Select>
    );
  } else {
    control = (
      <Input
        id={id}
        value={String(value)}
        inputMode={spec.type === "number" ? "decimal" : undefined}
        autoComplete="off"
        spellCheck={false}
        onChange={(event) => onChange(event.target.value)}
      />
    );
  }
  return (
    <div className="flex flex-col gap-1.5">
      {label}
      {control}
      {spec.description && (
        <span className="text-xs text-muted-foreground">
          {spec.description}
        </span>
      )}
      {error && <span className="text-xs text-destructive">{error}</span>}
    </div>
  );
}
