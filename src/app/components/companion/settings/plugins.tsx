import { pluginsToUpdateAll } from "@aonsoku/core/companion-shared";
import {
  ChevronDown,
  ChevronRight,
  FolderSync,
  Github,
  Loader2,
  Package,
  PackagePlus,
  Pin,
  RefreshCw,
  Upload,
} from "lucide-react";
import { useRef, useState } from "react";
import { useTranslation } from "react-i18next";
import { toast } from "react-toastify";
import {
  conflictingPlugin,
  GitHubInstallDialog,
} from "@/app/components/companion/settings/github-install-dialog";
import { usePluginBusyGuard } from "@/app/components/companion/settings/plugin-busy";
import {
  PluginSourceBadge,
  PluginStatusDot,
  PluginUpdateMark,
} from "@/app/components/companion/settings/plugin-status";
import { Badge } from "@/app/components/ui/badge";
import { Button } from "@/app/components/ui/button";
import { ConfirmationDialog } from "@/app/components/ui/confirmation-dialog";
import {
  DropdownMenu,
  DropdownMenuContent,
  DropdownMenuItem,
  DropdownMenuSeparator,
  DropdownMenuTrigger,
} from "@/app/components/ui/dropdown-menu";
import { Skeleton } from "@/app/components/ui/skeleton";
import { companionErrorMessage } from "@/companion/errors";
import type { CompanionPlugin } from "@/companion/types";
import { cn } from "@/lib/utils";
import {
  useCompanionAdminMutations,
  useCompanionPlugins,
} from "@/queries/companion";
import { useCompanionSettingsStore } from "@/store/companion-settings.store";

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
 * from GitHub or an uploaded archive, and folders placed by hand. This page
 * adds them and updates them together; each opens its own page, where it
 * is set up, updated, rolled back, pinned or removed.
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
          <Skeleton key={index} className="h-14 w-full rounded-lg" />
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
        <ul className="divide-y rounded-lg border">
          {plugins.map((plugin) => (
            <PluginRow key={plugin.id} plugin={plugin} />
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

/** A plugin in the list; it opens the plugin's page. */
function PluginRow({ plugin }: { plugin: CompanionPlugin }) {
  const { t } = useTranslation();
  const openPlugin = useCompanionSettingsStore((state) => state.openPlugin);
  return (
    <li>
      <button
        type="button"
        className="flex w-full items-center gap-3 px-3 py-2.5 text-left transition-colors hover-supported:bg-accent/50 focus-visible:outline-none focus-visible:ring-2 focus-visible:ring-inset focus-visible:ring-ring"
        onClick={() => openPlugin(plugin.id)}
      >
        <Package className="size-5 shrink-0 text-muted-foreground" />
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
            <PluginSourceBadge plugin={plugin} linked={false} />
            {plugin.pinned && (
              <Badge
                variant="secondary"
                className="gap-0.5 px-1.5 py-0 text-[10px]"
              >
                <Pin className="size-2.5" />
                {t("companion.plugins.pinned")}
              </Badge>
            )}
          </div>
          {plugin.description && (
            <p className="truncate text-xs text-muted-foreground">
              {plugin.description}
            </p>
          )}
        </div>
        <PluginUpdateMark plugin={plugin} />
        <span className="flex shrink-0 items-center gap-1.5 text-xs text-muted-foreground">
          <PluginStatusDot plugin={plugin} />
          <span className="hidden sm:inline" aria-hidden="true">
            {plugin.enabled
              ? plugin.status
                ? t(`companion.status.${plugin.status}`)
                : t("companion.status.enabled")
              : t("companion.status.disabled")}
          </span>
        </span>
        <ChevronRight className="size-4 shrink-0 text-muted-foreground" />
      </button>
    </li>
  );
}
