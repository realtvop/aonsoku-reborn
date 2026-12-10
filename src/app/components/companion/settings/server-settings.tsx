import { Loader2, Lock, RotateCw } from "lucide-react";
import { useEffect, useMemo, useState } from "react";
import { useTranslation } from "react-i18next";
import { toast } from "react-toastify";
import {
  ContentItem,
  ContentItemForm,
  ContentItemTitle,
} from "@/app/components/settings/section";
import { Button } from "@/app/components/ui/button";
import { ConfirmationDialog } from "@/app/components/ui/confirmation-dialog";
import { Input } from "@/app/components/ui/input";
import {
  Select,
  SelectContent,
  SelectItem,
  SelectTrigger,
  SelectValue,
} from "@/app/components/ui/select";
import { Switch } from "@/app/components/ui/switch";
import { companionErrorMessage } from "@/companion/errors";
import type {
  CompanionSettingState,
  CompanionSettingValue,
} from "@/companion/types";
import {
  useCompanionAdminMutations,
  useCompanionAdminSettings,
} from "@/queries/companion";

const GROUPS = [
  "modules",
  "library",
  "navidrome",
  "workflows",
  "discovery",
  "plugins",
] as const;

/** `navidrome.url` → `companion.admin.field.navidrome_url` */
const fieldKey = (key: string) =>
  `companion.admin.field.${key.replace(/\./g, "_")}`;

type Draft = Record<string, CompanionSettingValue>;

function initialDraft(settings: readonly CompanionSettingState[]): Draft {
  const draft: Draft = {};
  for (const setting of settings) {
    draft[setting.key] = setting.type === "secret" ? "" : setting.value;
  }
  return draft;
}

/**
 * Server settings the app may change. They are saved to the server's
 * `settings.json` and applied by rebuilding the server in place. Values set
 * by an environment variable are shown locked.
 */
export function CompanionServerSettings() {
  const { t } = useTranslation();
  const settings = useCompanionAdminSettings();
  const { saveSettings, reload } = useCompanionAdminMutations();
  const [draft, setDraft] = useState<Draft>({});
  const [pending, setPending] = useState(false);
  const [confirmForce, setConfirmForce] = useState(false);
  const data = settings.data;

  useEffect(() => {
    if (data) setDraft(initialDraft(data.settings));
  }, [data]);

  const changes = useMemo(() => {
    if (!data) return {};
    const out: Draft = {};
    for (const setting of data.settings) {
      if (setting.locked) continue;
      const value = draft[setting.key];
      if (setting.type === "secret") {
        if (typeof value === "string" && value !== "") out[setting.key] = value;
      } else {
        const normalized = value === "" || value === undefined ? null : value;
        if (normalized !== setting.value) out[setting.key] = normalized;
      }
    }
    return out;
  }, [data, draft]);
  const dirty = Object.keys(changes).length > 0;

  if (settings.isPending) {
    return (
      <div className="flex justify-center py-6">
        <Loader2 className="size-5 animate-spin text-muted-foreground" />
      </div>
    );
  }
  if (settings.error || !data) {
    return (
      <p className="text-sm text-destructive">
        {companionErrorMessage(settings.error, t)}
      </p>
    );
  }

  async function save() {
    try {
      await saveSettings.mutateAsync(changes);
      setPending(true);
      toast.success(t("companion.admin.saved"));
    } catch (error) {
      toast.error(companionErrorMessage(error, t));
    }
  }

  async function apply(force: boolean) {
    if (!data) return;
    if (data.activeRuns > 0 && !force) {
      setConfirmForce(true);
      return;
    }
    try {
      await reload.mutateAsync(force);
      setPending(false);
      toast.success(t("companion.admin.applied"));
    } catch (error) {
      toast.error(companionErrorMessage(error, t));
    }
  }

  const clear = (key: string) =>
    setDraft((current) => ({ ...current, [key]: null }));

  return (
    <form
      className="flex flex-col gap-4"
      onSubmit={(event) => {
        event.preventDefault();
        if (dirty && !saveSettings.isPending) save();
      }}
    >
      {GROUPS.map((group) => {
        const rows = data.settings.filter((s) => s.group === group);
        if (rows.length === 0) return null;
        return (
          <div key={group} className="flex flex-col gap-1">
            <p className="text-xs font-medium uppercase tracking-wide text-muted-foreground">
              {t(`companion.admin.group.${group}`)}
            </p>
            {rows.map((setting) => (
              <SettingRow
                key={setting.key}
                setting={setting}
                value={draft[setting.key] ?? null}
                onChange={(value) =>
                  setDraft((current) => ({ ...current, [setting.key]: value }))
                }
                onClear={() => clear(setting.key)}
              />
            ))}
          </div>
        );
      })}

      <div className="flex flex-col gap-1 rounded-md bg-muted/50 p-3 text-xs text-muted-foreground">
        <p>{t("companion.admin.fixedNote")}</p>
        <p>
          {t("companion.admin.fixed.shell")}:{" "}
          {t(
            data.fixed.allowShellSteps
              ? "companion.status.enabled"
              : "companion.status.disabled",
          )}{" "}
          · {t("companion.admin.fixed.install")}:{" "}
          {t(
            data.fixed.allowPluginInstall
              ? "companion.status.enabled"
              : "companion.status.disabled",
          )}{" "}
          · {data.fixed.host}:{data.fixed.port} · {data.fixed.dataDir}
        </p>
      </div>

      <div className="flex flex-wrap items-center justify-end gap-2">
        {pending && (
          <span className="mr-auto text-xs text-muted-foreground">
            {data.canReload
              ? t("companion.admin.pendingApply")
              : t("companion.admin.restartToApply")}
          </span>
        )}
        {dirty && (
          <Button
            type="button"
            size="sm"
            variant="ghost"
            onClick={() => setDraft(initialDraft(data.settings))}
          >
            {t("companion.admin.discard")}
          </Button>
        )}
        <Button
          type="submit"
          size="sm"
          variant="outline"
          disabled={!dirty || saveSettings.isPending}
        >
          {saveSettings.isPending && (
            <Loader2 className="mr-2 size-4 animate-spin" />
          )}
          {t("companion.admin.save")}
        </Button>
        {data.canReload && (
          <Button
            type="button"
            size="sm"
            disabled={dirty || reload.isPending}
            onClick={() => apply(false)}
          >
            {reload.isPending ? (
              <Loader2 className="mr-2 size-4 animate-spin" />
            ) : (
              <RotateCw className="mr-2 size-4" />
            )}
            {t("companion.admin.apply")}
          </Button>
        )}
      </div>

      <ConfirmationDialog
        open={confirmForce}
        onOpenChange={setConfirmForce}
        title={t("companion.admin.forceTitle")}
        description={t("companion.admin.forceDescription", {
          count: data.activeRuns,
        })}
        confirmLabel={t("companion.admin.apply")}
        onConfirm={() => {
          setConfirmForce(false);
          apply(true);
        }}
      />
    </form>
  );
}

function SettingRow({
  setting,
  value,
  onChange,
  onClear,
}: {
  setting: CompanionSettingState;
  value: CompanionSettingValue;
  onChange: (value: CompanionSettingValue) => void;
  onClear: () => void;
}) {
  const { t } = useTranslation();
  const disabled = setting.locked;
  const hint = setting.locked
    ? t("companion.admin.lockedBy", { env: setting.env })
    : setting.source === "file"
      ? t("companion.admin.fromFile")
      : undefined;

  let control: React.ReactNode;
  switch (setting.type) {
    case "boolean":
      control = (
        <Switch
          checked={value === true}
          disabled={disabled}
          onCheckedChange={(checked) => onChange(checked)}
        />
      );
      break;
    case "number":
      control = (
        <Input
          type="number"
          className="w-36"
          value={value === null ? "" : String(value)}
          min={setting.min ?? undefined}
          max={setting.max ?? undefined}
          disabled={disabled}
          placeholder={setting.default === null ? "" : String(setting.default)}
          onChange={(event) =>
            onChange(
              event.target.value === "" ? null : Number(event.target.value),
            )
          }
        />
      );
      break;
    case "select":
      control = (
        <Select
          value={typeof value === "string" ? value : String(setting.default)}
          disabled={disabled}
          onValueChange={(next) => onChange(next)}
        >
          <SelectTrigger className="w-44">
            <SelectValue />
          </SelectTrigger>
          <SelectContent>
            {(setting.options ?? []).map((option) => (
              <SelectItem key={option} value={option}>
                {t(`${fieldKey(setting.key)}_${option}`, {
                  defaultValue: option,
                })}
              </SelectItem>
            ))}
          </SelectContent>
        </Select>
      );
      break;
    case "secret":
      control = (
        <div className="flex w-full items-center gap-2">
          <Input
            type="password"
            autoComplete="new-password"
            value={typeof value === "string" ? value : ""}
            disabled={disabled}
            placeholder={
              setting.isSet
                ? t("companion.admin.secretSet")
                : t("companion.admin.secretUnset")
            }
            onChange={(event) => onChange(event.target.value)}
          />
        </div>
      );
      break;
    default:
      control = (
        <div className="flex w-full items-center gap-2">
          <Input
            value={typeof value === "string" ? value : ""}
            disabled={disabled}
            spellCheck={false}
            autoCorrect="off"
            autoCapitalize="off"
            placeholder={
              typeof setting.default === "string" ? setting.default : ""
            }
            onChange={(event) => onChange(event.target.value)}
          />
          {!disabled && setting.source === "app" && (
            <Button
              type="button"
              size="sm"
              variant="ghost"
              className="h-8 shrink-0"
              onClick={onClear}
            >
              {t("companion.admin.reset")}
            </Button>
          )}
        </div>
      );
  }

  return (
    <ContentItem>
      <ContentItemTitle info={hint}>
        <span className="flex items-center gap-1.5">
          {t(fieldKey(setting.key))}
          {setting.locked && (
            <Lock className="size-3 text-muted-foreground" aria-label={hint} />
          )}
        </span>
      </ContentItemTitle>
      <ContentItemForm
        className={
          setting.type === "boolean" ||
          setting.type === "number" ||
          setting.type === "select"
            ? "flex justify-end"
            : "w-3/5 max-w-none sm:w-1/2 sm:max-w-md"
        }
      >
        {control}
      </ContentItemForm>
    </ContentItem>
  );
}
