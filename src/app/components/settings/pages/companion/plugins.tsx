import {
  canPinPlugin,
  canUpdatePlugin,
  pluginsToUpdateAll,
} from "@aonsoku/core/companion-shared";
import {
  ChevronDown,
  ExternalLink,
  FolderSync,
  Github,
  History,
  Loader2,
  MoreHorizontal,
  Package,
  PackagePlus,
  Pin,
  PinOff,
  RefreshCw,
  RotateCw,
  Trash2,
  Upload,
} from "lucide-react";
import { useRef, useState } from "react";
import { useTranslation } from "react-i18next";
import { toast } from "react-toastify";
import {
  conflictingPlugin,
  GitHubInstallDialog,
} from "@/app/components/settings/pages/companion/github-install-dialog";
import { usePluginBusyGuard } from "@/app/components/settings/pages/companion/plugin-busy";
import { PluginSettingsForm } from "@/app/components/settings/pages/companion/plugin-settings-form";
import {
  PluginUpdateDialog,
  PluginVersionsDialog,
} from "@/app/components/settings/pages/companion/plugin-versions";
import { Badge } from "@/app/components/ui/badge";
import { Button } from "@/app/components/ui/button";
import {
  Collapsible,
  CollapsibleContent,
  CollapsibleTrigger,
} from "@/app/components/ui/collapsible";
import { ConfirmationDialog } from "@/app/components/ui/confirmation-dialog";
import {
  DropdownMenu,
  DropdownMenuContent,
  DropdownMenuItem,
  DropdownMenuSeparator,
  DropdownMenuTrigger,
} from "@/app/components/ui/dropdown-menu";
import { Skeleton } from "@/app/components/ui/skeleton";
import { Switch } from "@/app/components/ui/switch";
import { companionErrorMessage } from "@/companion/errors";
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

function checkedTime(iso: string | null) {
  if (!iso) return null;
  const date = new Date(iso);
  return Number.isNaN(date.getTime())
    ? null
    : date.toLocaleString(undefined, {
        month: "short",
        day: "numeric",
        hour: "2-digit",
        minute: "2-digit",
      });
}

/**
 * Plugins on the Companion Server: bundled ones (yt-dlp), ones installed
 * from GitHub or an uploaded archive, and folders placed by hand. GitHub
 * plugins can be updated, rolled back and pinned.
 */
export function CompanionPlugins() {
  const { t } = useTranslation();
  const list = useCompanionPlugins();
  const { installPlugin, rescanPlugins, checkPluginUpdates, updateAllPlugins } =
    useCompanionAdminMutations();
  const { guard, dialog: busyDialog } = usePluginBusyGuard();
  const input = useRef<HTMLInputElement>(null);
  const [github, setGithub] = useState(false);
  const [replace, setReplace] = useState<{ file: File; id: string } | null>(
    null,
  );

  async function install(file: File, replacing: boolean) {
    await guard(
      async (force) => {
        const plugin = await installPlugin.mutateAsync({
          file,
          replace: replacing,
          force,
        });
        toast.success(t("companion.plugins.installed", { name: plugin.name }));
        for (const warning of plugin.warnings) toast.warn(warning);
      },
      (error) => {
        const id = conflictingPlugin(error);
        if (replacing || !id) return false;
        setReplace({ file, id });
        return true;
      },
    );
  }

  async function rescan() {
    try {
      const result = await rescanPlugins.mutateAsync();
      toast.success(
        result.changed.length > 0
          ? t("companion.plugins.rescanChanged", {
              count: result.changed.length,
            })
          : t("companion.plugins.rescanNothing"),
      );
    } catch (error) {
      toast.error(companionErrorMessage(error, t));
    }
  }

  async function checkUpdates() {
    try {
      const result = await checkPluginUpdates.mutateAsync();
      for (const failure of result.errors) {
        toast.error(`${failure.id}: ${failure.message}`);
      }
      toast.info(
        result.updates.length > 0
          ? t("companion.plugins.updatesFound", {
              count: result.updates.length,
            })
          : t("companion.plugins.upToDate"),
      );
    } catch (error) {
      toast.error(companionErrorMessage(error, t));
    }
  }

  async function updateAll() {
    await guard(async (force) => {
      const result = await updateAllPlugins.mutateAsync(force);
      const updated = result.results.filter((item) => item.ok).length;
      if (updated > 0) {
        toast.success(t("companion.plugins.updatedAll", { count: updated }));
      }
      for (const item of result.results) {
        if (item.error) toast.error(`${item.id}: ${item.error.message}`);
      }
    });
  }

  if (list.isPending) {
    return (
      <div className="flex flex-col gap-2">
        {[0, 1].map((index) => (
          <Skeleton key={index} className="h-24 w-full rounded-lg" />
        ))}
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
  const { plugins, errors, installAllowed, updatesCheckedAt, githubToken } =
    list.data;
  const updatable = pluginsToUpdateAll(plugins);
  const linked = plugins.some((plugin) => plugin.repository !== null);
  const checked = checkedTime(updatesCheckedAt);

  return (
    <div className="flex flex-col gap-3">
      <div className="flex flex-wrap items-center gap-2">
        <DropdownMenu>
          <DropdownMenuTrigger asChild>
            <Button size="sm" variant="outline">
              {installPlugin.isPending || rescanPlugins.isPending ? (
                <Loader2 className="mr-2 size-4 animate-spin" />
              ) : (
                <PackagePlus className="mr-2 size-4" />
              )}
              {t("companion.plugins.add")}
              <ChevronDown className="ml-1 size-4" />
            </Button>
          </DropdownMenuTrigger>
          <DropdownMenuContent align="start">
            <DropdownMenuItem
              disabled={!installAllowed}
              onSelect={() => setGithub(true)}
            >
              <Github className="mr-2 size-4" />
              {t("companion.plugins.fromGitHub")}
            </DropdownMenuItem>
            <DropdownMenuItem
              disabled={!installAllowed}
              onSelect={() => input.current?.click()}
            >
              <Upload className="mr-2 size-4" />
              {t("companion.plugins.uploadArchive")}
            </DropdownMenuItem>
            <DropdownMenuSeparator />
            <DropdownMenuItem onSelect={rescan}>
              <FolderSync className="mr-2 size-4" />
              {t("companion.plugins.rescan")}
            </DropdownMenuItem>
          </DropdownMenuContent>
        </DropdownMenu>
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
        {linked && (
          <Button
            size="sm"
            variant="ghost"
            disabled={checkPluginUpdates.isPending}
            onClick={checkUpdates}
          >
            <RefreshCw
              className={cn(
                "mr-2 size-4",
                checkPluginUpdates.isPending && "animate-spin",
              )}
            />
            {t("companion.plugins.checkUpdates")}
          </Button>
        )}
        {updatable.length > 0 && (
          <Button
            size="sm"
            disabled={updateAllPlugins.isPending}
            onClick={updateAll}
          >
            {updateAllPlugins.isPending && (
              <Loader2 className="mr-2 size-4 animate-spin" />
            )}
            {t("companion.plugins.updateAll", { count: updatable.length })}
          </Button>
        )}
      </div>
      <p className="text-xs text-muted-foreground">
        {installAllowed
          ? t("companion.plugins.installHint")
          : t("companion.plugins.installOff")}
        {linked && checked && (
          <> {t("companion.plugins.checkedAt", { time: checked })}</>
        )}
        {linked && !githubToken && <> {t("companion.plugins.noGitHubToken")}</>}
      </p>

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
        <p key={error.dir} className="break-words text-xs text-destructive">
          {t("companion.plugins.loadError", {
            dir: error.dir,
            error: error.error,
          })}
        </p>
      ))}

      <p className="text-xs text-muted-foreground">
        {t("companion.plugins.warning")}
      </p>

      <GitHubInstallDialog open={github} onOpenChange={setGithub} />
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
      {busyDialog}
    </div>
  );
}

function SourceBadge({ plugin }: { plugin: CompanionPlugin }) {
  const { t } = useTranslation();
  const badge = (label: string) => (
    <Badge
      variant="outline"
      className="max-w-full truncate px-1.5 py-0 text-[10px]"
      title={plugin.repository ?? undefined}
    >
      {label}
    </Badge>
  );
  if (plugin.source === "github" && plugin.repository) {
    return (
      <a
        href={`https://github.com/${plugin.repository}`}
        target="_blank"
        rel="noreferrer"
        className="min-w-0"
      >
        {badge(`GitHub · ${plugin.repository}`)}
      </a>
    );
  }
  return badge(t(`companion.plugins.source.${plugin.source}`));
}

function PluginCard({ plugin }: { plugin: CompanionPlugin }) {
  const { t } = useTranslation();
  const {
    setPluginEnabled,
    setPluginPinned,
    restartPlugin,
    runPluginAction,
    removePlugin,
  } = useCompanionAdminMutations();
  const [open, setOpen] = useState(false);
  const [confirmRemove, setConfirmRemove] = useState(false);
  const [updating, setUpdating] = useState(false);
  const [versions, setVersions] = useState(false);
  const [running, setRunning] = useState<string | null>(null);
  const configurable = plugin.settings.length > 0 || plugin.actions.length > 0;
  const busyRuns = plugin.busy.runs.length;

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
              <span className="truncate text-sm font-medium" title={plugin.id}>
                {plugin.name}
              </span>
              {plugin.version && (
                <span className="text-xs text-muted-foreground">
                  {plugin.version}
                </span>
              )}
              <SourceBadge plugin={plugin} />
              {plugin.overridesBundled && (
                <Badge variant="outline" className="px-1.5 py-0 text-[10px]">
                  {t("companion.plugins.source.override")}
                </Badge>
              )}
              {plugin.pinned && (
                <Badge
                  variant="secondary"
                  className="gap-0.5 px-1.5 py-0 text-[10px]"
                >
                  <Pin className="size-2.5" />
                  {t("companion.plugins.pinned")}
                </Badge>
              )}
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
              <p
                className="mt-0.5 truncate text-[11px] text-muted-foreground"
                title={plugin.message}
              >
                {plugin.message}
              </p>
            )}
            {busyRuns > 0 && (
              <p className="mt-0.5 text-[11px] text-muted-foreground">
                {t("companion.plugins.inUse", { count: busyRuns })}
              </p>
            )}
            {plugin.updateError && (
              <p
                className="mt-0.5 truncate text-[11px] text-destructive"
                title={plugin.updateError}
              >
                {t("companion.plugins.updateCheckFailed", {
                  error: plugin.updateError,
                })}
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
          {plugin.update && canUpdatePlugin(plugin) && (
            <Button size="sm" className="h-8" onClick={() => setUpdating(true)}>
              {t("companion.plugins.updateTo", {
                version: plugin.update.latest,
              })}
            </Button>
          )}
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
          <DropdownMenu>
            <DropdownMenuTrigger asChild>
              <Button
                size="sm"
                variant="ghost"
                className="ml-auto h-8 w-8 p-0"
                aria-label={t("companion.plugins.more")}
              >
                <MoreHorizontal className="size-4" />
              </Button>
            </DropdownMenuTrigger>
            <DropdownMenuContent align="end">
              {(plugin.repository || plugin.previousVersions.length > 0) && (
                <DropdownMenuItem onSelect={() => setVersions(true)}>
                  <History className="mr-2 size-4" />
                  {t("companion.plugins.versions.open")}
                </DropdownMenuItem>
              )}
              {canPinPlugin(plugin) && (
                <DropdownMenuItem
                  onSelect={() =>
                    run(
                      () =>
                        setPluginPinned.mutateAsync({
                          id: plugin.id,
                          pinned: !plugin.pinned,
                        }),
                      plugin.pinned
                        ? t("companion.plugins.unpinned")
                        : t("companion.plugins.pinnedToast"),
                    )
                  }
                >
                  {plugin.pinned ? (
                    <PinOff className="mr-2 size-4" />
                  ) : (
                    <Pin className="mr-2 size-4" />
                  )}
                  {plugin.pinned
                    ? t("companion.plugins.unpin")
                    : t("companion.plugins.pin")}
                </DropdownMenuItem>
              )}
              {plugin.homepage && (
                <DropdownMenuItem asChild>
                  <a href={plugin.homepage} target="_blank" rel="noreferrer">
                    <ExternalLink className="mr-2 size-4" />
                    {t("companion.plugins.homepage")}
                  </a>
                </DropdownMenuItem>
              )}
              {plugin.removable && (
                <>
                  <DropdownMenuSeparator />
                  <DropdownMenuItem
                    className="text-destructive focus:text-destructive"
                    onSelect={() => setConfirmRemove(true)}
                  >
                    <Trash2 className="mr-2 size-4" />
                    {t("companion.plugins.remove")}
                  </DropdownMenuItem>
                </>
              )}
            </DropdownMenuContent>
          </DropdownMenu>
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

      <PluginUpdateDialog
        plugin={plugin}
        open={updating}
        onOpenChange={setUpdating}
      />
      <PluginVersionsDialog
        plugin={plugin}
        open={versions}
        onOpenChange={setVersions}
      />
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
