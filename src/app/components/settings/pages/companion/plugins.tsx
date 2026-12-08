import {
  ChevronDown,
  ExternalLink,
  Loader2,
  Package,
  RotateCw,
  Trash2,
  Upload,
} from "lucide-react";
import { useRef, useState } from "react";
import { useTranslation } from "react-i18next";
import { toast } from "react-toastify";
import { companionErrorMessage } from "@/app/components/settings/pages/companion";
import { PluginSettingsForm } from "@/app/components/settings/pages/companion/plugin-settings-form";
import { Badge } from "@/app/components/ui/badge";
import { Button } from "@/app/components/ui/button";
import {
  Collapsible,
  CollapsibleContent,
  CollapsibleTrigger,
} from "@/app/components/ui/collapsible";
import { ConfirmationDialog } from "@/app/components/ui/confirmation-dialog";
import { Switch } from "@/app/components/ui/switch";
import { CompanionError } from "@/companion/client";
import type { CompanionPlugin } from "@/companion/types";
import { cn } from "@/lib/utils";
import {
  useCompanionAdminMutations,
  useCompanionPlugins,
} from "@/queries/companion";

function statusVariant(status: CompanionPlugin["status"]) {
  if (status === "healthy") return "default" as const;
  if (status === "unavailable") return "destructive" as const;
  return "secondary" as const;
}

/**
 * Plugins on the Companion Server: the bundled ones (yt-dlp) and the ones
 * installed from `.tar.gz` archives. Each can be turned off, restarted and
 * configured; installed ones can be removed.
 */
export function CompanionPlugins() {
  const { t } = useTranslation();
  const list = useCompanionPlugins();
  const { installPlugin } = useCompanionAdminMutations();
  const input = useRef<HTMLInputElement>(null);
  const [replace, setReplace] = useState<{ file: File; id: string } | null>(
    null,
  );

  async function install(file: File, force: boolean) {
    try {
      const plugin = await installPlugin.mutateAsync({ file, replace: force });
      toast.success(t("companion.plugins.installed", { name: plugin.name }));
    } catch (error) {
      if (
        !force &&
        error instanceof CompanionError &&
        error.status === 409 &&
        typeof error.details?.id === "string"
      ) {
        setReplace({ file, id: error.details.id });
        return;
      }
      toast.error(companionErrorMessage(error, t));
    }
  }

  if (list.isPending) {
    return (
      <div className="flex justify-center py-6">
        <Loader2 className="size-5 animate-spin text-muted-foreground" />
      </div>
    );
  }
  if (list.error || !list.data) {
    return (
      <p className="text-sm text-destructive">
        {companionErrorMessage(list.error, t)}
      </p>
    );
  }
  const { plugins, errors, installAllowed } = list.data;

  return (
    <div className="flex flex-col gap-3">
      <div className="flex flex-wrap items-center gap-2">
        <p className="mr-auto text-xs text-muted-foreground">
          {installAllowed
            ? t("companion.plugins.installHint")
            : t("companion.plugins.installOff")}
        </p>
        {installAllowed && (
          <>
            <input
              ref={input}
              type="file"
              accept=".tar.gz,.tgz,.tar,application/gzip,application/x-tar"
              className="hidden"
              onChange={(event) => {
                const file = event.target.files?.[0];
                event.target.value = "";
                if (file) install(file, false);
              }}
            />
            <Button
              size="sm"
              variant="outline"
              disabled={installPlugin.isPending}
              onClick={() => input.current?.click()}
            >
              {installPlugin.isPending ? (
                <Loader2 className="mr-2 size-4 animate-spin" />
              ) : (
                <Upload className="mr-2 size-4" />
              )}
              {t("companion.plugins.install")}
            </Button>
          </>
        )}
      </div>

      {plugins.length === 0 ? (
        <p className="rounded-lg border p-4 text-center text-sm text-muted-foreground">
          {t("companion.plugins.empty")}
        </p>
      ) : (
        <ul className="flex flex-col gap-2">
          {plugins.map((plugin) => (
            <PluginCard key={plugin.id} plugin={plugin} />
          ))}
        </ul>
      )}

      {errors.map((error) => (
        <p key={error.dir} className="text-xs text-destructive">
          {t("companion.plugins.loadError", {
            dir: error.dir,
            error: error.error,
          })}
        </p>
      ))}

      <p className="text-xs text-muted-foreground">
        {t("companion.plugins.warning")}
      </p>

      <ConfirmationDialog
        open={replace !== null}
        onOpenChange={(open) => !open && setReplace(null)}
        title={t("companion.plugins.replaceTitle")}
        description={t("companion.plugins.replaceDescription", {
          id: replace?.id ?? "",
        })}
        confirmLabel={t("companion.plugins.replace")}
        onConfirm={() => {
          const pending = replace;
          setReplace(null);
          if (pending) install(pending.file, true);
        }}
      />
    </div>
  );
}

function PluginCard({ plugin }: { plugin: CompanionPlugin }) {
  const { t } = useTranslation();
  const { setPluginEnabled, restartPlugin, runPluginAction, removePlugin } =
    useCompanionAdminMutations();
  const [open, setOpen] = useState(false);
  const [confirmRemove, setConfirmRemove] = useState(false);
  const [running, setRunning] = useState<string | null>(null);
  const configurable = plugin.settings.length > 0 || plugin.actions.length > 0;

  const run = async (task: () => Promise<unknown>, success?: string) => {
    try {
      await task();
      if (success) toast.success(success);
    } catch (error) {
      toast.error(companionErrorMessage(error, t));
    }
  };

  async function action(id: string) {
    setRunning(id);
    try {
      const result = await runPluginAction.mutateAsync({
        id: plugin.id,
        action: id,
      });
      const message = result.message || t("companion.plugins.actionDone");
      if (result.ok) toast.success(message);
      else toast.error(message);
    } catch (error) {
      toast.error(companionErrorMessage(error, t));
    } finally {
      setRunning(null);
    }
  }

  return (
    <li className="rounded-lg border">
      <Collapsible open={open} onOpenChange={setOpen}>
        <div className="flex items-start gap-3 p-3">
          <Package className="mt-0.5 size-5 shrink-0 text-muted-foreground" />
          <div className="min-w-0 flex-1">
            <div className="flex flex-wrap items-center gap-1.5">
              <span className="text-sm font-medium">{plugin.name}</span>
              {plugin.version && (
                <span className="text-xs text-muted-foreground">
                  {plugin.version}
                </span>
              )}
              <Badge variant="outline" className="px-1.5 py-0 text-[10px]">
                {t(
                  plugin.overridesBundled
                    ? "companion.plugins.source.override"
                    : `companion.plugins.source.${plugin.source}`,
                )}
              </Badge>
              {plugin.enabled && plugin.status && (
                <Badge
                  variant={statusVariant(plugin.status)}
                  className="px-1.5 py-0 text-[10px]"
                >
                  {t(`companion.status.${plugin.status}`)}
                </Badge>
              )}
            </div>
            {plugin.description && (
              <p className="mt-0.5 text-xs text-muted-foreground">
                {plugin.description}
              </p>
            )}
            {plugin.enabled && plugin.message && (
              <p className="mt-0.5 truncate text-[11px] text-muted-foreground">
                {plugin.message}
              </p>
            )}
          </div>
          <Switch
            checked={plugin.enabled}
            disabled={setPluginEnabled.isPending}
            aria-label={t("companion.plugins.enabled")}
            onCheckedChange={(enabled) =>
              run(() =>
                setPluginEnabled.mutateAsync({ id: plugin.id, enabled }),
              )
            }
          />
        </div>

        <div className="flex flex-wrap items-center gap-1 border-t px-2 py-1.5">
          {configurable && (
            <CollapsibleTrigger asChild>
              <Button size="sm" variant="ghost" className="h-8">
                <ChevronDown
                  className={cn(
                    "mr-1 size-4 transition-transform",
                    open && "rotate-180",
                  )}
                />
                {t("companion.plugins.settings")}
              </Button>
            </CollapsibleTrigger>
          )}
          {plugin.enabled && (
            <Button
              size="sm"
              variant="ghost"
              className="h-8"
              disabled={restartPlugin.isPending}
              onClick={() =>
                run(
                  () => restartPlugin.mutateAsync(plugin.id),
                  t("companion.plugins.restarted"),
                )
              }
            >
              <RotateCw className="mr-1 size-4" />
              {t("companion.plugins.restart")}
            </Button>
          )}
          {plugin.homepage && (
            <Button size="sm" variant="ghost" className="h-8" asChild>
              <a href={plugin.homepage} target="_blank" rel="noreferrer">
                <ExternalLink className="mr-1 size-4" />
                {t("companion.plugins.homepage")}
              </a>
            </Button>
          )}
          {plugin.removable && (
            <Button
              size="sm"
              variant="ghost"
              className="ml-auto h-8 text-destructive"
              onClick={() => setConfirmRemove(true)}
            >
              <Trash2 className="mr-1 size-4" />
              {t("companion.plugins.remove")}
            </Button>
          )}
        </div>

        <CollapsibleContent>
          <div className="flex flex-col gap-4 border-t p-3">
            {plugin.actions.length > 0 && (
              <div className="flex flex-wrap gap-2">
                {plugin.actions.map((item) => (
                  <Button
                    key={item.id}
                    size="sm"
                    variant="secondary"
                    title={item.description ?? undefined}
                    disabled={!plugin.enabled || running !== null}
                    onClick={() => action(item.id)}
                  >
                    {running === item.id && (
                      <Loader2 className="mr-2 size-4 animate-spin" />
                    )}
                    {item.label}
                  </Button>
                ))}
              </div>
            )}
            {plugin.settings.length > 0 && (
              <PluginSettingsForm plugin={plugin} />
            )}
          </div>
        </CollapsibleContent>
      </Collapsible>

      <ConfirmationDialog
        open={confirmRemove}
        onOpenChange={setConfirmRemove}
        title={t("companion.plugins.removeTitle", { name: plugin.name })}
        description={t(
          plugin.overridesBundled
            ? "companion.plugins.removeOverrideDescription"
            : "companion.plugins.removeDescription",
        )}
        confirmLabel={t("companion.plugins.remove")}
        onConfirm={() => {
          setConfirmRemove(false);
          run(
            () => removePlugin.mutateAsync(plugin.id),
            t("companion.plugins.removed", { name: plugin.name }),
          );
        }}
      />
    </li>
  );
}
