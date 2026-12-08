import { ArrowDown, ArrowUp, ChevronDown, Plus, X } from "lucide-react";
import { type ReactNode, useId, useRef, useState } from "react";
import { useTranslation } from "react-i18next";
import { SectionGroupTitle } from "@/app/components/companion/settings/section-header";
import { Button } from "@/app/components/ui/button";
import {
  DropdownMenu,
  DropdownMenuContent,
  DropdownMenuGroup,
  DropdownMenuItem,
  DropdownMenuLabel,
  DropdownMenuTrigger,
} from "@/app/components/ui/dropdown-menu";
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
import { Textarea } from "@/app/components/ui/textarea";
import type { CompanionWorkflowStepType } from "@/companion/types";
import {
  asObject,
  freeName,
  INPUT_KEYS,
  type MapRow,
  modelHasProblems,
  newRow,
  newStep,
  ROOT_KEYS,
  rowProblem,
  STEP_KEYS,
  type StepModel,
  setKey,
  toDocument,
  toModel,
  type WorkflowDocument,
  type WorkflowModel,
} from "@/companion/workflow-document";
import { cn } from "@/lib/utils";

const INPUT_TYPES = ["string", "select", "boolean", "number"] as const;
type InputType = (typeof INPUT_TYPES)[number];

/** Radix Select items cannot have an empty value. */
const NONE = "__none__";

/** A scalar as the text an input shows. */
function text(value: unknown) {
  return typeof value === "string" || typeof value === "number"
    ? String(value)
    : "";
}

/** Text for an optional key: empty removes it. */
const optional = (value: string) => (value === "" ? undefined : value);

/** A number field: empty or not a number removes the key. */
function numberOrNone(value: string) {
  if (value.trim() === "") return undefined;
  const number = Number(value);
  return Number.isFinite(number) ? number : undefined;
}

function inputType(spec: WorkflowDocument): InputType {
  const type = spec.type ?? "string";
  return INPUT_TYPES.includes(type as InputType)
    ? (type as InputType)
    : "string";
}

function fitsType(value: unknown, type: InputType) {
  if (value === undefined) return true;
  if (type === "number") return typeof value === "number";
  if (type === "boolean") return typeof value === "boolean";
  return typeof value === "string";
}

/** A `with:` value as text; lists and maps are edited in YAML. */
function withText(value: unknown) {
  if (typeof value === "string") return value;
  if (value === null || value === undefined) return "";
  return typeof value === "object" ? JSON.stringify(value) : String(value);
}

/**
 * Text back into a `with:` value, read as YAML reads a plain value:
 * `true` and `false` are switches, numbers are numbers.
 */
function withValue(value: string): unknown {
  if (value === "true" || value === "false") return value === "true";
  if (/^-?(?:0|[1-9]\d*)(?:\.\d+)?$/.test(value)) return Number(value);
  return value;
}

/**
 * The form editor. It edits the parsed document: its own fields, inputs,
 * required services, concurrency and steps; keys it does not show are
 * kept. `onChange` gets the whole document after every change, and
 * whether a key is empty or used twice (which a document cannot hold).
 * It reads `initial` once: give it a new `key` to start over.
 */
export function WorkflowForm({
  initial,
  stepTypes,
  allowShellSteps,
  readOnly,
  onChange,
}: {
  initial: WorkflowDocument;
  stepTypes: readonly CompanionWorkflowStepType[];
  allowShellSteps: boolean;
  readOnly: boolean;
  onChange: (document: WorkflowDocument, problems: boolean) => void;
}) {
  const { t } = useTranslation();
  const [model, setModel] = useState(() => toModel(initial));
  const latest = useRef(model);

  const update = (change: (model: WorkflowModel) => WorkflowModel) => {
    const next = change(latest.current);
    latest.current = next;
    setModel(next);
    onChange(toDocument(next), modelHasProblems(next));
  };
  const setRoot = (key: string, value: unknown) =>
    update((current) => ({
      ...current,
      root: setKey(current.root, key, value, ROOT_KEYS),
    }));
  /** Sets a key of a map at the top (`requires`, `concurrency`). */
  const setNested = (parent: string, key: string, value: unknown) =>
    update((current) => {
      const object = setKey(asObject(current.root[parent]), key, value, []);
      const empty = Object.keys(object).length === 0;
      return {
        ...current,
        root: setKey(
          current.root,
          parent,
          empty ? undefined : object,
          ROOT_KEYS,
        ),
      };
    });

  const { root, inputs, steps } = model;
  const requires = asObject(root.requires);
  const services = Array.isArray(requires.services)
    ? requires.services.map(text)
    : [];
  const concurrency = asObject(root.concurrency);

  const setInput = (uid: number, change: (row: MapRow) => MapRow) =>
    update((current) => ({
      ...current,
      inputs: current.inputs.map((row) =>
        row.uid === uid ? change(row) : row,
      ),
    }));
  const setStep = (uid: number, change: (step: StepModel) => StepModel) =>
    update((current) => ({
      ...current,
      steps: current.steps.map((step) =>
        step.uid === uid ? change(step) : step,
      ),
    }));

  return (
    <div className="flex flex-col gap-8">
      <section className="grid gap-4 sm:grid-cols-[1fr_1fr_8rem]">
        <Field label={t("companion.workflows.id")}>
          {(id) => (
            <Input
              id={id}
              className="h-9 font-mono"
              value={text(root.id)}
              readOnly={readOnly}
              spellCheck={false}
              autoCapitalize="off"
              onChange={(event) => setRoot("id", event.target.value)}
            />
          )}
        </Field>
        <Field label={t("companion.workflows.name")}>
          {(id) => (
            <Input
              id={id}
              className="h-9"
              value={text(root.name)}
              readOnly={readOnly}
              onChange={(event) =>
                setRoot("name", optional(event.target.value))
              }
            />
          )}
        </Field>
        <Field label={t("companion.workflows.version")}>
          {(id) => (
            <Input
              id={id}
              type="number"
              className="h-9"
              value={text(root.version)}
              readOnly={readOnly}
              onChange={(event) =>
                setRoot("version", numberOrNone(event.target.value))
              }
            />
          )}
        </Field>
        <Field
          label={t("companion.workflows.description")}
          className="sm:col-span-3"
        >
          {(id) => (
            <Textarea
              id={id}
              rows={2}
              className="min-h-0"
              value={text(root.description)}
              readOnly={readOnly}
              onChange={(event) =>
                setRoot("description", optional(event.target.value))
              }
            />
          )}
        </Field>
      </section>

      <section className="flex flex-col gap-3">
        <SectionGroupTitle>{t("companion.workflows.inputs")}</SectionGroupTitle>
        {inputs.map((row, index) => (
          <InputCard
            key={row.uid}
            row={row}
            problem={rowProblem(inputs, index)}
            readOnly={readOnly}
            first={index === 0}
            last={index === inputs.length - 1}
            onChange={(change) => setInput(row.uid, change)}
            onMove={(delta) =>
              update((current) => ({
                ...current,
                inputs: moved(current.inputs, index, delta),
              }))
            }
            onRemove={() =>
              update((current) => ({
                ...current,
                inputs: current.inputs.filter((item) => item.uid !== row.uid),
              }))
            }
          />
        ))}
        {!readOnly && (
          <AddButton
            label={t("companion.workflows.addInput")}
            onClick={() =>
              update((current) => ({
                ...current,
                inputs: [
                  ...current.inputs,
                  newRow(
                    freeName("input", (name) =>
                      current.inputs.some((row) => row.key === name),
                    ),
                    { type: "string" },
                  ),
                ],
              }))
            }
          />
        )}
      </section>

      <section className="grid gap-4 sm:grid-cols-2">
        <div className="flex flex-col gap-3">
          <SectionGroupTitle>
            {t("companion.workflows.services")}
          </SectionGroupTitle>
          <StringList
            values={services}
            readOnly={readOnly}
            addLabel={t("companion.workflows.addService")}
            itemLabel={t("companion.workflows.services")}
            onChange={(list) =>
              setNested(
                "requires",
                "services",
                list.length > 0 ? list : undefined,
              )
            }
          />
        </div>
        <div className="flex flex-col gap-3">
          <SectionGroupTitle>
            {t("companion.workflows.concurrency")}
          </SectionGroupTitle>
          <div className="grid grid-cols-[1fr_8rem] gap-3">
            <Field label={t("companion.workflows.group")}>
              {(id) => (
                <Input
                  id={id}
                  className="h-9 font-mono"
                  value={text(concurrency.group)}
                  readOnly={readOnly}
                  spellCheck={false}
                  autoCapitalize="off"
                  onChange={(event) =>
                    setNested(
                      "concurrency",
                      "group",
                      optional(event.target.value),
                    )
                  }
                />
              )}
            </Field>
            <Field label={t("companion.workflows.maxParallel")}>
              {(id) => (
                <Input
                  id={id}
                  type="number"
                  min={1}
                  className="h-9"
                  value={text(concurrency.max_parallel)}
                  readOnly={readOnly}
                  onChange={(event) =>
                    setNested(
                      "concurrency",
                      "max_parallel",
                      numberOrNone(event.target.value),
                    )
                  }
                />
              )}
            </Field>
          </div>
        </div>
      </section>

      <section className="flex flex-col gap-3">
        <SectionGroupTitle>{t("companion.workflows.steps")}</SectionGroupTitle>
        {steps.map((step, index) => (
          <StepCard
            key={step.uid}
            step={step}
            index={index}
            last={index === steps.length - 1}
            stepTypes={stepTypes}
            allowShellSteps={allowShellSteps}
            readOnly={readOnly}
            onChange={(change) => setStep(step.uid, change)}
            onMove={(delta) =>
              update((current) => ({
                ...current,
                steps: moved(current.steps, index, delta),
              }))
            }
            onRemove={() =>
              update((current) => ({
                ...current,
                steps: current.steps.filter((item) => item.uid !== step.uid),
              }))
            }
          />
        ))}
        {!readOnly && (
          <AddButton
            label={t("companion.workflows.addStep")}
            onClick={() =>
              update((current) => {
                const ids = current.steps.map(
                  (item) => asObject(item.value).id,
                );
                const id = freeName(
                  `step-${current.steps.length + 1}`,
                  (name) => ids.includes(name),
                  "-",
                );
                return {
                  ...current,
                  steps: [...current.steps, newStep({ id, uses: "" })],
                };
              })
            }
          />
        )}
      </section>
    </div>
  );
}

function moved<T>(list: readonly T[], index: number, delta: number): T[] {
  const target = index + delta;
  if (target < 0 || target >= list.length) return [...list];
  const next = [...list];
  const [item] = next.splice(index, 1);
  next.splice(target, 0, item);
  return next;
}

function Field({
  label,
  error,
  className,
  children,
}: {
  label: string;
  error?: string | null;
  className?: string;
  children: (id: string) => ReactNode;
}) {
  const id = useId();
  return (
    <div className={cn("flex min-w-0 flex-col gap-1.5", className)}>
      <Label htmlFor={id} className="text-xs font-normal text-muted-foreground">
        {label}
      </Label>
      {children(id)}
      {error && <p className="text-xs text-destructive">{error}</p>}
    </div>
  );
}

function AddButton({ label, onClick }: { label: string; onClick: () => void }) {
  return (
    <Button
      type="button"
      size="sm"
      variant="outline"
      className="self-start"
      onClick={onClick}
    >
      <Plus className="mr-2 size-4" />
      {label}
    </Button>
  );
}

function IconButton({
  label,
  onClick,
  disabled,
  children,
}: {
  label: string;
  onClick: () => void;
  disabled?: boolean;
  children: ReactNode;
}) {
  return (
    <Button
      type="button"
      size="icon"
      variant="ghost"
      className="size-8 shrink-0"
      aria-label={label}
      title={label}
      disabled={disabled}
      onClick={onClick}
    >
      {children}
    </Button>
  );
}

/** Move up, move down and remove, for a card's header. */
function CardActions({
  first,
  last,
  onMove,
  onRemove,
}: {
  first: boolean;
  last: boolean;
  onMove: (delta: number) => void;
  onRemove: () => void;
}) {
  const { t } = useTranslation();
  return (
    <div className="flex shrink-0 items-center">
      <IconButton
        label={t("companion.workflows.moveUp")}
        disabled={first}
        onClick={() => onMove(-1)}
      >
        <ArrowUp className="size-4" />
      </IconButton>
      <IconButton
        label={t("companion.workflows.moveDown")}
        disabled={last}
        onClick={() => onMove(1)}
      >
        <ArrowDown className="size-4" />
      </IconButton>
      <IconButton label={t("companion.workflows.remove")} onClick={onRemove}>
        <X className="size-4" />
      </IconButton>
    </div>
  );
}

function useKeyError(problem: "empty" | "taken" | null) {
  const { t } = useTranslation();
  if (problem === "empty") return t("companion.workflows.keyEmpty");
  if (problem === "taken") return t("companion.workflows.keyTaken");
  return null;
}

/** A list of strings (required services, select options). */
function StringList({
  values,
  readOnly,
  addLabel,
  itemLabel,
  onChange,
}: {
  values: readonly string[];
  readOnly: boolean;
  addLabel: string;
  itemLabel: string;
  onChange: (values: string[]) => void;
}) {
  const { t } = useTranslation();
  return (
    <div className="flex flex-col gap-2">
      {values.map((value, index) => (
        <div key={index} className="flex items-center gap-1">
          <Input
            className="h-9 font-mono"
            aria-label={itemLabel}
            value={value}
            readOnly={readOnly}
            spellCheck={false}
            autoCapitalize="off"
            onChange={(event) =>
              onChange(
                values.map((item, at) =>
                  at === index ? event.target.value : item,
                ),
              )
            }
          />
          {!readOnly && (
            <IconButton
              label={t("companion.workflows.remove")}
              onClick={() => onChange(values.filter((_, at) => at !== index))}
            >
              <X className="size-4" />
            </IconButton>
          )}
        </div>
      ))}
      {!readOnly && (
        <AddButton label={addLabel} onClick={() => onChange([...values, ""])} />
      )}
    </div>
  );
}

function InputCard({
  row,
  problem,
  readOnly,
  first,
  last,
  onChange,
  onMove,
  onRemove,
}: {
  row: MapRow;
  problem: "empty" | "taken" | null;
  readOnly: boolean;
  first: boolean;
  last: boolean;
  onChange: (change: (row: MapRow) => MapRow) => void;
  onMove: (delta: number) => void;
  onRemove: () => void;
}) {
  const { t } = useTranslation();
  const keyError = useKeyError(problem);
  const spec = asObject(row.value);
  const type = inputType(spec);
  const options = Array.isArray(spec.options) ? spec.options.map(text) : [];
  const set = (key: string, value: unknown) =>
    onChange((current) => ({
      ...current,
      value: setKey(asObject(current.value), key, value, INPUT_KEYS),
    }));
  const setType = (next: InputType) =>
    onChange((current) => {
      let value = setKey(asObject(current.value), "type", next, INPUT_KEYS);
      if (!fitsType(value.default, next)) {
        value = setKey(value, "default", undefined, INPUT_KEYS);
      }
      return { ...current, value };
    });

  return (
    <div className="flex flex-col gap-3 rounded-lg border p-3">
      <div className="flex items-start gap-3">
        <div className="grid min-w-0 flex-1 gap-3 sm:grid-cols-2">
          <Field label={t("companion.workflows.key")} error={keyError}>
            {(id) => (
              <Input
                id={id}
                className={cn(
                  "h-9 font-mono",
                  keyError && "border-destructive",
                )}
                value={row.key}
                readOnly={readOnly}
                spellCheck={false}
                autoCapitalize="off"
                onChange={(event) => {
                  const key = event.target.value;
                  onChange((current) => ({ ...current, key }));
                }}
              />
            )}
          </Field>
          <Field label={t("companion.workflows.type")}>
            {(id) => (
              <Select
                value={type}
                disabled={readOnly}
                onValueChange={(value) => setType(value as InputType)}
              >
                <SelectTrigger id={id} className="h-9">
                  <SelectValue />
                </SelectTrigger>
                <SelectContent>
                  {INPUT_TYPES.map((item) => (
                    <SelectItem key={item} value={item}>
                      {t(`companion.workflows.types.${item}`)}
                    </SelectItem>
                  ))}
                </SelectContent>
              </Select>
            )}
          </Field>
        </div>
        {!readOnly && (
          <div className="pt-5">
            <CardActions
              first={first}
              last={last}
              onMove={onMove}
              onRemove={onRemove}
            />
          </div>
        )}
      </div>
      <div className="grid gap-3 sm:grid-cols-2">
        <Field label={t("companion.workflows.label")}>
          {(id) => (
            <Input
              id={id}
              className="h-9"
              value={text(spec.label)}
              readOnly={readOnly}
              onChange={(event) => set("label", optional(event.target.value))}
            />
          )}
        </Field>
        <Field label={t("companion.workflows.description")}>
          {(id) => (
            <Input
              id={id}
              className="h-9"
              value={text(spec.description)}
              readOnly={readOnly}
              onChange={(event) =>
                set("description", optional(event.target.value))
              }
            />
          )}
        </Field>
        {type === "string" && (
          <Field label={t("companion.workflows.pattern")}>
            {(id) => (
              <Input
                id={id}
                className="h-9 font-mono"
                value={text(spec.pattern)}
                readOnly={readOnly}
                spellCheck={false}
                autoCapitalize="off"
                onChange={(event) =>
                  set("pattern", optional(event.target.value))
                }
              />
            )}
          </Field>
        )}
        <DefaultField
          type={type}
          value={spec.default}
          options={options}
          readOnly={readOnly}
          onChange={(value) => set("default", value)}
        />
        {type === "select" && (
          <div className="flex flex-col gap-1.5 sm:col-span-2">
            <span className="text-xs text-muted-foreground">
              {t("companion.workflows.options")}
            </span>
            <StringList
              values={options}
              readOnly={readOnly}
              addLabel={t("companion.workflows.addOption")}
              itemLabel={t("companion.workflows.options")}
              onChange={(list) =>
                set("options", list.length > 0 ? list : undefined)
              }
            />
          </div>
        )}
        <SwitchField
          label={t("companion.workflows.required")}
          checked={spec.required === true}
          readOnly={readOnly}
          onChange={(checked) => set("required", checked ? true : undefined)}
        />
      </div>
    </div>
  );
}

/** An input's default, as its type allows. */
function DefaultField({
  type,
  value,
  options,
  readOnly,
  onChange,
}: {
  type: InputType;
  value: unknown;
  options: readonly string[];
  readOnly: boolean;
  onChange: (value: unknown) => void;
}) {
  const { t } = useTranslation();
  const label = t("companion.workflows.default");

  if (type === "boolean" || type === "select") {
    const choices =
      type === "boolean"
        ? [
            { value: "true", label: t("companion.status.enabled") },
            { value: "false", label: t("companion.status.disabled") },
          ]
        : [...new Set(options.filter((option) => option !== ""))].map(
            (option) => ({ value: option, label: option }),
          );
    const current =
      value === undefined || value === null
        ? NONE
        : type === "boolean"
          ? String(value)
          : text(value);
    return (
      <Field label={label}>
        {(id) => (
          <Select
            value={current}
            disabled={readOnly}
            onValueChange={(next) =>
              onChange(
                next === NONE
                  ? undefined
                  : type === "boolean"
                    ? next === "true"
                    : next,
              )
            }
          >
            <SelectTrigger id={id} className="h-9">
              <SelectValue />
            </SelectTrigger>
            <SelectContent>
              <SelectItem value={NONE}>
                {t("companion.workflows.none")}
              </SelectItem>
              {choices.map((choice) => (
                <SelectItem key={choice.value} value={choice.value}>
                  {choice.label}
                </SelectItem>
              ))}
            </SelectContent>
          </Select>
        )}
      </Field>
    );
  }

  return (
    <Field label={label}>
      {(id) => (
        <Input
          id={id}
          type={type === "number" ? "number" : "text"}
          className="h-9"
          value={text(value)}
          readOnly={readOnly}
          onChange={(event) =>
            onChange(
              type === "number"
                ? numberOrNone(event.target.value)
                : optional(event.target.value),
            )
          }
        />
      )}
    </Field>
  );
}

function SwitchField({
  label,
  checked,
  readOnly,
  onChange,
}: {
  label: string;
  checked: boolean;
  readOnly: boolean;
  onChange: (checked: boolean) => void;
}) {
  const id = useId();
  return (
    <div className="flex items-center gap-3 self-end sm:min-h-9">
      <Switch
        id={id}
        checked={checked}
        disabled={readOnly}
        onCheckedChange={onChange}
      />
      <Label htmlFor={id} className="font-normal">
        {label}
      </Label>
    </div>
  );
}

function StepCard({
  step,
  index,
  last,
  stepTypes,
  allowShellSteps,
  readOnly,
  onChange,
  onMove,
  onRemove,
}: {
  step: StepModel;
  index: number;
  last: boolean;
  stepTypes: readonly CompanionWorkflowStepType[];
  allowShellSteps: boolean;
  readOnly: boolean;
  onChange: (change: (step: StepModel) => StepModel) => void;
  onMove: (delta: number) => void;
  onRemove: () => void;
}) {
  const { t } = useTranslation();
  const value = asObject(step.value);
  const shell = typeof value.run === "string" && typeof value.uses !== "string";
  const uses = text(value.uses);
  const stepType = stepTypes.find((type) => type.uses === uses.trim());
  const suggested = (stepType?.withKeys ?? []).filter(
    (key) => !step.rows.some((row) => row.key === key),
  );
  const set = (key: string, next: unknown) =>
    onChange((current) => ({
      ...current,
      value: setKey(asObject(current.value), key, next, STEP_KEYS),
    }));
  const setShell = (next: boolean) =>
    onChange((current) => {
      let object = asObject(current.value);
      object = setKey(object, next ? "uses" : "run", undefined, STEP_KEYS);
      object = setKey(object, next ? "run" : "uses", "", STEP_KEYS);
      return { ...current, value: object };
    });
  const setRows = (change: (rows: MapRow[]) => MapRow[]) =>
    onChange((current) => ({ ...current, rows: change(current.rows) }));

  return (
    <div className="flex flex-col gap-3 rounded-lg border p-3">
      <div className="flex items-start gap-3">
        <span className="mt-6 flex size-6 shrink-0 items-center justify-center rounded-full bg-muted text-xs font-medium tabular-nums text-muted-foreground">
          {index + 1}
        </span>
        <div className="grid min-w-0 flex-1 gap-3 sm:grid-cols-2">
          <Field label={t("companion.workflows.id")}>
            {(id) => (
              <Input
                id={id}
                className="h-9 font-mono"
                value={text(value.id)}
                readOnly={readOnly}
                spellCheck={false}
                autoCapitalize="off"
                onChange={(event) => set("id", event.target.value)}
              />
            )}
          </Field>
          <Field label={t("companion.workflows.name")}>
            {(id) => (
              <Input
                id={id}
                className="h-9"
                value={text(value.name)}
                readOnly={readOnly}
                onChange={(event) => set("name", optional(event.target.value))}
              />
            )}
          </Field>
        </div>
        {!readOnly && (
          <div className="pt-5">
            <CardActions
              first={index === 0}
              last={last}
              onMove={onMove}
              onRemove={onRemove}
            />
          </div>
        )}
      </div>

      <div className="flex flex-col gap-3 sm:pl-9">
        {(allowShellSteps || shell) && (
          <div
            role="radiogroup"
            className="inline-flex self-start rounded-md bg-muted p-1 text-sm"
          >
            {[false, true].map((option) => (
              <button
                key={String(option)}
                type="button"
                role="radio"
                aria-checked={shell === option}
                disabled={readOnly || (option && !allowShellSteps && !shell)}
                className={cn(
                  "rounded-sm px-3 py-1 font-medium text-muted-foreground transition-colors disabled:opacity-50",
                  shell === option && "bg-background text-foreground shadow-sm",
                )}
                onClick={() => shell !== option && setShell(option)}
              >
                {t(
                  option
                    ? "companion.workflows.run"
                    : "companion.workflows.uses",
                )}
              </button>
            ))}
          </div>
        )}

        {shell ? (
          <Field label={t("companion.workflows.run")}>
            {(id) => (
              <Textarea
                id={id}
                rows={3}
                className="min-h-0 font-mono text-xs"
                value={text(value.run)}
                readOnly={readOnly}
                spellCheck={false}
                autoCapitalize="off"
                onChange={(event) => set("run", event.target.value)}
              />
            )}
          </Field>
        ) : (
          <Field label={t("companion.workflows.uses")}>
            {(id) => (
              <div className="flex items-center gap-1">
                <Input
                  id={id}
                  className="h-9 font-mono"
                  value={uses}
                  readOnly={readOnly}
                  spellCheck={false}
                  autoCapitalize="off"
                  onChange={(event) => set("uses", event.target.value)}
                />
                {!readOnly && stepTypes.length > 0 && (
                  <StepTypePicker
                    stepTypes={stepTypes}
                    onPick={(next) => set("uses", next)}
                  />
                )}
              </div>
            )}
          </Field>
        )}

        <div className="flex flex-col gap-2">
          <span className="text-xs text-muted-foreground">
            {t("companion.workflows.with")}
          </span>
          {step.rows.map((row, rowIndex) => (
            <WithRow
              key={row.uid}
              row={row}
              problem={rowProblem(step.rows, rowIndex)}
              readOnly={readOnly}
              onChange={(next) =>
                setRows((rows) =>
                  rows.map((item) => (item.uid === row.uid ? next : item)),
                )
              }
              onRemove={() =>
                setRows((rows) => rows.filter((item) => item.uid !== row.uid))
              }
            />
          ))}
          {!readOnly && (
            <div className="flex flex-wrap items-center gap-1.5">
              {suggested.map((key) => (
                <Button
                  key={key}
                  type="button"
                  size="sm"
                  variant="outline"
                  className="h-7 px-2 font-mono text-xs"
                  onClick={() => setRows((rows) => [...rows, newRow(key, "")])}
                >
                  <Plus className="mr-1 size-3" />
                  {key}
                </Button>
              ))}
              <Button
                type="button"
                size="sm"
                variant="ghost"
                className="h-7 px-2 text-xs"
                onClick={() => setRows((rows) => [...rows, newRow("", "")])}
              >
                <Plus className="mr-1 size-3" />
                {t("companion.workflows.addParameter")}
              </Button>
            </div>
          )}
        </div>

        <div className="grid gap-3 sm:grid-cols-[1fr_10rem]">
          <Field label={t("companion.workflows.if")}>
            {(id) => (
              <Input
                id={id}
                className="h-9 font-mono"
                value={text(value.if)}
                readOnly={readOnly}
                spellCheck={false}
                autoCapitalize="off"
                onChange={(event) => set("if", optional(event.target.value))}
              />
            )}
          </Field>
          <Field label={t("companion.workflows.timeout")}>
            {(id) => (
              <Input
                id={id}
                type="number"
                min={0}
                className="h-9"
                value={text(value.timeout_minutes)}
                readOnly={readOnly}
                onChange={(event) =>
                  set("timeout_minutes", numberOrNone(event.target.value))
                }
              />
            )}
          </Field>
          <SwitchField
            label={t("companion.workflows.continueOnError")}
            checked={value.continue_on_error === true}
            readOnly={readOnly}
            onChange={(checked) =>
              set("continue_on_error", checked ? true : undefined)
            }
          />
        </div>
      </div>
    </div>
  );
}

function StepTypePicker({
  stepTypes,
  onPick,
}: {
  stepTypes: readonly CompanionWorkflowStepType[];
  onPick: (uses: string) => void;
}) {
  const { t } = useTranslation();
  const groups = [
    {
      label: t("companion.workflows.builtins"),
      items: stepTypes.filter((type) => type.kind === "builtin"),
    },
    {
      label: t("companion.settings.providers"),
      items: stepTypes.filter((type) => type.kind === "provider"),
    },
  ].filter((group) => group.items.length > 0);
  const label = t("companion.workflows.chooseAction");
  return (
    <DropdownMenu>
      <DropdownMenuTrigger asChild>
        <Button
          type="button"
          size="icon"
          variant="outline"
          className="size-9 shrink-0"
          aria-label={label}
          title={label}
        >
          <ChevronDown className="size-4" />
        </Button>
      </DropdownMenuTrigger>
      <DropdownMenuContent align="end" className="max-h-80 overflow-y-auto">
        {groups.map((group) => (
          <DropdownMenuGroup key={group.label}>
            <DropdownMenuLabel className="text-xs text-muted-foreground">
              {group.label}
            </DropdownMenuLabel>
            {group.items.map((item) => (
              <DropdownMenuItem
                key={item.uses}
                onSelect={() => onPick(item.uses)}
              >
                {item.kind === "provider" ? (
                  <>
                    <span className="truncate">{item.name}</span>
                    <span className="ml-auto pl-4 font-mono text-xs text-muted-foreground">
                      {item.uses}
                    </span>
                  </>
                ) : (
                  <span className="font-mono text-xs">{item.uses}</span>
                )}
              </DropdownMenuItem>
            ))}
          </DropdownMenuGroup>
        ))}
      </DropdownMenuContent>
    </DropdownMenu>
  );
}

function WithRow({
  row,
  problem,
  readOnly,
  onChange,
  onRemove,
}: {
  row: MapRow;
  problem: "empty" | "taken" | null;
  readOnly: boolean;
  onChange: (row: MapRow) => void;
  onRemove: () => void;
}) {
  const { t } = useTranslation();
  const keyError = useKeyError(problem);
  // Lists and maps are edited in YAML.
  const nested = typeof row.value === "object" && row.value !== null;
  return (
    <div className="flex flex-col gap-1">
      <div className="flex items-center gap-1">
        <Input
          className={cn(
            "h-9 w-2/5 shrink-0 font-mono sm:w-48",
            keyError && "border-destructive",
          )}
          aria-label={t("companion.workflows.key")}
          placeholder={t("companion.workflows.key")}
          value={row.key}
          readOnly={readOnly}
          spellCheck={false}
          autoCapitalize="off"
          onChange={(event) => onChange({ ...row, key: event.target.value })}
        />
        <Input
          className="h-9 min-w-0 flex-1 font-mono"
          aria-label={t("companion.workflows.value")}
          placeholder={t("companion.workflows.value")}
          value={withText(row.value)}
          readOnly={readOnly || nested}
          spellCheck={false}
          autoCapitalize="off"
          onChange={(event) =>
            onChange({
              ...row,
              value: withValue(event.target.value),
            })
          }
        />
        {!readOnly && (
          <IconButton
            label={t("companion.workflows.remove")}
            onClick={onRemove}
          >
            <X className="size-4" />
          </IconButton>
        )}
      </div>
      {keyError && <p className="text-xs text-destructive">{keyError}</p>}
    </div>
  );
}
