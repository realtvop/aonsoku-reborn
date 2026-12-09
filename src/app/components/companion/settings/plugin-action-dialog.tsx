import type {
  CompanionActionResult,
  CompanionPluginAction,
  CompanionPluginInput,
} from "@aonsoku/core/companion-shared";
import { Loader2 } from "lucide-react";
import { type FormEvent, useEffect, useState } from "react";
import { useTranslation } from "react-i18next";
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
import {
  Select,
  SelectContent,
  SelectItem,
  SelectTrigger,
  SelectValue,
} from "@/app/components/ui/select";
import { Switch } from "@/app/components/ui/switch";
import { Textarea } from "@/app/components/ui/textarea";
import { companionErrorMessage } from "@/companion/errors";
import type { CompanionPlugin } from "@/companion/types";
import { useCompanionAdminMutations } from "@/queries/companion";

type Value = string | number | boolean | null;

/** What the dialog shows: the action's own fields, or a follow-up's. */
export interface PluginActionStep {
  action: CompanionPluginAction;
  /** The follow-up being answered; null for the action's own fields. */
  step: string | null;
  inputs: readonly CompanionPluginInput[];
  message: string | null;
}

export function firstStep(action: CompanionPluginAction): PluginActionStep {
  return { action, step: null, inputs: action.inputs, message: null };
}

/** The follow-up an answer asks for, or null when the action is done. */
export function nextStep(
  action: CompanionPluginAction,
  result: CompanionActionResult,
): PluginActionStep | null {
  if (!result.next) return null;
  return {
    action,
    step: result.next.step,
    inputs: result.next.inputs,
    message:
      [result.message, result.next.message].filter(Boolean).join("\n") || null,
  };
}

/** Tells the user how an action ended. */
export function announceAction(result: CompanionActionResult, done: string) {
  const message = result.message || done;
  if (result.ok) toast.success(message);
  else toast.error(message);
}

const initialValues = (inputs: readonly CompanionPluginInput[]) =>
  Object.fromEntries(
    inputs.map((input) => [input.key, input.default ?? null]),
  ) as Record<string, Value>;

/**
 * Asks for an action's fields (an Apple ID and password, say), runs it, and
 * keeps asking while the plugin answers with a follow-up (a two-step code).
 * Field values live only in this dialog: they go to the server once and
 * are dropped when it closes.
 */
export function PluginActionDialog({
  plugin,
  current,
  onChange,
}: {
  plugin: CompanionPlugin;
  current: PluginActionStep | null;
  onChange: (step: PluginActionStep | null) => void;
}) {
  const { t } = useTranslation();
  const { runPluginAction } = useCompanionAdminMutations();
  const [values, setValues] = useState<Record<string, Value>>({});
  const [failure, setFailure] = useState<string | null>(null);

  useEffect(() => {
    setValues(current ? initialValues(current.inputs) : {});
    setFailure(null);
  }, [current]);

  const missing =
    current?.inputs.some(
      (input) =>
        input.required &&
        (values[input.key] === null || values[input.key] === ""),
    ) ?? true;

  async function submit(event: FormEvent) {
    event.preventDefault();
    if (!current || missing || runPluginAction.isPending) return;
    setFailure(null);
    try {
      const result = await runPluginAction.mutateAsync({
        id: plugin.id,
        action: current.action.id,
        inputs: values,
        step: current.step,
      });
      const next = nextStep(current.action, result);
      if (next) {
        onChange(next);
        return;
      }
      if (result.ok) {
        announceAction(result, t("companion.plugins.actionDone"));
        onChange(null);
      } else {
        // Stay open so a mistyped password can be fixed.
        setFailure(result.message || t("companion.plugins.actionFailed"));
      }
    } catch (error) {
      setFailure(companionErrorMessage(error, t));
    }
  }

  return (
    <Dialog
      open={current !== null}
      onOpenChange={(open) => {
        if (!open && !runPluginAction.isPending) onChange(null);
      }}
    >
      <DialogContent className="sm:max-w-md">
        <form className="flex flex-col gap-4" onSubmit={submit}>
          <DialogHeader>
            <DialogTitle>{current?.action.label}</DialogTitle>
            {(current?.message ?? current?.action.description) && (
              <DialogDescription className="whitespace-pre-line">
                {current?.message ?? current?.action.description}
              </DialogDescription>
            )}
          </DialogHeader>
          {current?.inputs.map((input, index) => (
            <div key={input.key} className="flex flex-col gap-1.5">
              <label
                htmlFor={`action-input-${input.key}`}
                className="text-sm font-medium"
              >
                {input.label}
              </label>
              <InputControl
                input={input}
                autoFocus={index === 0}
                value={values[input.key] ?? null}
                onChange={(value) =>
                  setValues((current) => ({ ...current, [input.key]: value }))
                }
              />
              {input.description && (
                <p className="text-xs text-muted-foreground">
                  {input.description}
                </p>
              )}
            </div>
          ))}
          {failure && (
            <p className="whitespace-pre-line text-sm text-destructive">
              {failure}
            </p>
          )}
          <DialogFooter>
            <Button
              type="button"
              variant="ghost"
              disabled={runPluginAction.isPending}
              onClick={() => onChange(null)}
            >
              {t("generic.cancel")}
            </Button>
            <Button
              type="submit"
              disabled={missing || runPluginAction.isPending}
            >
              {runPluginAction.isPending && (
                <Loader2 className="mr-2 size-4 animate-spin" />
              )}
              {current?.step
                ? t("companion.plugins.actionContinue")
                : current?.action.label}
            </Button>
          </DialogFooter>
        </form>
      </DialogContent>
    </Dialog>
  );
}

function InputControl({
  input,
  value,
  autoFocus,
  onChange,
}: {
  input: CompanionPluginInput;
  value: Value;
  autoFocus: boolean;
  onChange: (value: Value) => void;
}) {
  const id = `action-input-${input.key}`;
  switch (input.type) {
    case "boolean":
      return (
        <Switch
          id={id}
          checked={value === true}
          onCheckedChange={(checked) => onChange(checked)}
        />
      );
    case "number":
      return (
        <Input
          id={id}
          type="number"
          className="w-40"
          autoFocus={autoFocus}
          value={typeof value === "number" ? String(value) : ""}
          placeholder={input.placeholder ?? ""}
          onChange={(event) =>
            onChange(
              event.target.value === "" ? null : Number(event.target.value),
            )
          }
        />
      );
    case "select":
      return (
        <Select
          value={typeof value === "string" ? value : undefined}
          onValueChange={onChange}
        >
          <SelectTrigger id={id} className="w-56">
            <SelectValue placeholder={input.placeholder ?? ""} />
          </SelectTrigger>
          <SelectContent>
            {input.options.map((option) => (
              <SelectItem key={option} value={option}>
                {option}
              </SelectItem>
            ))}
          </SelectContent>
        </Select>
      );
    case "text":
      return (
        <Textarea
          id={id}
          rows={4}
          autoFocus={autoFocus}
          value={typeof value === "string" ? value : ""}
          placeholder={input.placeholder ?? ""}
          spellCheck={false}
          onChange={(event) => onChange(event.target.value)}
        />
      );
    default:
      return (
        <Input
          id={id}
          type={input.type === "secret" ? "password" : "text"}
          autoComplete={input.type === "secret" ? "current-password" : "off"}
          autoFocus={autoFocus}
          value={typeof value === "string" ? value : ""}
          placeholder={input.placeholder ?? ""}
          spellCheck={false}
          autoCorrect="off"
          autoCapitalize="off"
          onChange={(event) => onChange(event.target.value)}
        />
      );
  }
}
