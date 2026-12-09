import { FileUp, Loader2, X } from "lucide-react";
import { useEffect, useMemo, useRef, useState } from "react";
import { useTranslation } from "react-i18next";
import { toast } from "react-toastify";
import { usePluginBusyGuard } from "@/app/components/companion/settings/plugin-busy";
import { Button } from "@/app/components/ui/button";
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
import type {
  CompanionPlugin,
  PluginSettingSpec,
  PluginSettingView,
} from "@/companion/types";
import { useCompanionAdminMutations } from "@/queries/companion";
import dateTime from "@/utils/dateTime";

/** A file waiting to upload, or a request to remove the stored one. */
type FileChange = { name: string; content: string } | "clear";

type Draft = Record<string, unknown>;

const isStored = (view: PluginSettingView | undefined) =>
  Boolean(view && typeof view === "object" && view.isSet);

function initialDraft(plugin: CompanionPlugin): Draft {
  const draft: Draft = {};
  for (const spec of plugin.settings) {
    const view = plugin.values[spec.key];
    draft[spec.key] =
      spec.type === "secret" || spec.type === "file"
        ? undefined
        : (view ?? null);
  }
  return draft;
}

/**
 * The settings a plugin declares in its manifest. Secrets and files are
 * write-only: the server only says whether one is stored.
 */
export function PluginSettingsForm({ plugin }: { plugin: CompanionPlugin }) {
  const { t } = useTranslation();
  const { savePluginSettings } = useCompanionAdminMutations();
  const { guard, dialog: busyDialog } = usePluginBusyGuard();
  const [draft, setDraft] = useState<Draft>(() => initialDraft(plugin));

  useEffect(() => {
    setDraft(initialDraft(plugin));
  }, [plugin]);

  const changes = useMemo(() => {
    const out: Record<string, unknown> = {};
    for (const spec of plugin.settings) {
      const value = draft[spec.key];
      if (spec.type === "file") {
        const change = value as FileChange | undefined;
        if (change === "clear") out[spec.key] = null;
        else if (change) out[spec.key] = { content: change.content };
      } else if (spec.type === "secret") {
        if (value === null) out[spec.key] = null;
        else if (typeof value === "string" && value !== "")
          out[spec.key] = value;
      } else {
        const normalized = value === "" ? null : value;
        if (normalized !== (plugin.values[spec.key] ?? null)) {
          out[spec.key] = normalized ?? null;
        }
      }
    }
    return out;
  }, [draft, plugin]);
  const dirty = Object.keys(changes).length > 0;

  const set = (key: string, value: unknown) =>
    setDraft((current) => ({ ...current, [key]: value }));

  async function save() {
    // Saving restarts the plugin, which would stop runs' downloads.
    const values = changes;
    await guard(async (force) => {
      await savePluginSettings.mutateAsync({ id: plugin.id, values, force });
      toast.success(t("companion.plugins.settingsSaved"));
    });
  }

  return (
    <>
      <form
        className="flex flex-col gap-4"
        onSubmit={(event) => {
          event.preventDefault();
          if (dirty && !savePluginSettings.isPending) save();
        }}
      >
        {plugin.settings.map((spec) => (
          <div key={spec.key} className="flex flex-col gap-1.5">
            <span className="text-sm font-medium">{spec.label}</span>
            <SettingControl
              spec={spec}
              view={plugin.values[spec.key]}
              value={draft[spec.key]}
              onChange={(value) => set(spec.key, value)}
            />
            {spec.description && (
              <p className="text-xs text-muted-foreground">
                {spec.description}
              </p>
            )}
          </div>
        ))}
        <div className="flex justify-end gap-2">
          {dirty && (
            <Button
              type="button"
              size="sm"
              variant="ghost"
              onClick={() => setDraft(initialDraft(plugin))}
            >
              {t("companion.admin.discard")}
            </Button>
          )}
          <Button
            type="submit"
            size="sm"
            disabled={!dirty || savePluginSettings.isPending}
          >
            {savePluginSettings.isPending && (
              <Loader2 className="mr-2 size-4 animate-spin" />
            )}
            {t("companion.plugins.saveSettings")}
          </Button>
        </div>
      </form>
      {busyDialog}
    </>
  );
}

function SettingControl({
  spec,
  view,
  value,
  onChange,
}: {
  spec: PluginSettingSpec;
  view: PluginSettingView | undefined;
  value: unknown;
  onChange: (value: unknown) => void;
}) {
  const { t } = useTranslation();
  const input = useRef<HTMLInputElement>(null);

  switch (spec.type) {
    case "boolean":
      return (
        <Switch
          checked={value === true}
          onCheckedChange={(checked) => onChange(checked)}
        />
      );
    case "number":
      return (
        <Input
          type="number"
          className="w-40"
          value={typeof value === "number" ? String(value) : ""}
          placeholder={spec.placeholder ?? ""}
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
          <SelectTrigger className="w-56">
            <SelectValue placeholder={spec.placeholder ?? ""} />
          </SelectTrigger>
          <SelectContent>
            {spec.options.map((option) => (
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
          rows={4}
          value={typeof value === "string" ? value : ""}
          placeholder={spec.placeholder ?? ""}
          spellCheck={false}
          onChange={(event) => onChange(event.target.value)}
        />
      );
    case "secret": {
      const stored = isStored(view);
      return (
        <div className="flex items-center gap-2">
          <Input
            type="password"
            autoComplete="new-password"
            value={typeof value === "string" ? value : ""}
            placeholder={
              value === null
                ? t("companion.plugins.willClear")
                : stored
                  ? t("companion.admin.secretSet")
                  : (spec.placeholder ?? t("companion.admin.secretUnset"))
            }
            onChange={(event) => onChange(event.target.value)}
          />
          {stored && value !== null && (
            <Button
              type="button"
              size="sm"
              variant="ghost"
              className="h-8 shrink-0"
              onClick={() => onChange(null)}
            >
              {t("companion.plugins.clear")}
            </Button>
          )}
        </div>
      );
    }
    case "file": {
      const change = value as FileChange | undefined;
      const info = view && typeof view === "object" && view.isSet ? view : null;
      let status: string;
      if (change === "clear") status = t("companion.plugins.willClear");
      else if (change)
        status = t("companion.plugins.fileReady", { name: change.name });
      else if (info)
        status = t("companion.plugins.fileStored", {
          size: Math.max(1, Math.round((info.sizeBytes ?? 0) / 1024)),
          time: info.updatedAt ? dateTime(info.updatedAt).fromNow() : "",
        });
      else status = t("companion.plugins.fileNone");
      return (
        <div className="flex flex-wrap items-center gap-2">
          <input
            ref={input}
            type="file"
            className="hidden"
            onChange={async (event) => {
              const file = event.target.files?.[0];
              event.target.value = "";
              if (!file) return;
              if (file.size > spec.maxBytes) {
                toast.error(
                  t("companion.plugins.fileTooLarge", {
                    size: Math.round(spec.maxBytes / 1024),
                  }),
                );
                return;
              }
              onChange({ name: file.name, content: await file.text() });
            }}
          />
          <Button
            type="button"
            size="sm"
            variant="outline"
            onClick={() => input.current?.click()}
          >
            <FileUp className="mr-2 size-4" />
            {t(
              info
                ? "companion.plugins.replaceFile"
                : "companion.plugins.chooseFile",
            )}
          </Button>
          {(info || change) && change !== "clear" && (
            <Button
              type="button"
              size="sm"
              variant="ghost"
              onClick={() => onChange(change ? undefined : "clear")}
            >
              <X className="mr-1 size-4" />
              {t(
                change ? "companion.admin.discard" : "companion.plugins.clear",
              )}
            </Button>
          )}
          <span className="text-xs text-muted-foreground">{status}</span>
        </div>
      );
    }
    default:
      return (
        <Input
          value={typeof value === "string" ? value : ""}
          placeholder={spec.placeholder ?? ""}
          spellCheck={false}
          autoCorrect="off"
          autoCapitalize="off"
          onChange={(event) => onChange(event.target.value)}
        />
      );
  }
}
