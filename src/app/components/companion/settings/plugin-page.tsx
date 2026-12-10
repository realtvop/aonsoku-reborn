import { canPinPlugin, canUpdatePlugin } from "@aonsoku/core/companion-shared";
import {
  CircleArrowUp,
  ExternalLink,
  History,
  Loader2,
  Pin,
  PinOff,
  RotateCw,
  Trash2,
} from "lucide-react";
import { useState } from "react";
import { useTranslation } from "react-i18next";
import { toast } from "react-toastify";
import {
  announceAction,
  firstStep,
  nextStep,
  PluginActionDialog,
  type PluginActionStep,
} from "@/app/components/companion/settings/plugin-action-dialog";
import { usePluginBusyGuard } from "@/app/components/companion/settings/plugin-busy";
import { PluginSettingsForm } from "@/app/components/companion/settings/plugin-settings-form";
import {
  PluginSourceBadge,
  pluginStatusVariant,
} from "@/app/components/companion/settings/plugin-status";
import {
  PluginUpdateDialog,
  PluginVersionsDialog,
} from "@/app/components/companion/settings/plugin-versions";
import {
  ReleaseNotes,
  releaseDate,
} from "@/app/components/companion/settings/release-notes";
import {
  SectionGroupTitle,
  SectionHeader,
} from "@/app/components/companion/settings/section-header";
import { Badge } from "@/app/components/ui/badge";
import { Button } from "@/app/components/ui/button";
import { ConfirmationDialog } from "@/app/components/ui/confirmation-dialog";
import { Switch } from "@/app/components/ui/switch";
import { companionErrorMessage } from "@/companion/errors";
import type { CompanionPlugin } from "@/companion/types";
import { useCompanionAdminMutations } from "@/queries/companion";

/**
 * One plugin's page: whether it is on, where it came from, its update with
 * the release notes, its versions, pin, actions and settings, restart and
 * removal.
 */
export function CompanionPluginPage({ plugin }: { plugin: CompanionPlugin }) {
  const { t } = useTranslation();
  const {
    setPluginEnabled,
    setPluginPinned,
    restartPlugin,
    runPluginAction,
    removePlugin,
  } = useCompanionAdminMutations();
  const { guard, dialog: busyDialog } = usePluginBusyGuard();
  const [confirmRemove, setConfirmRemove] = useState(false);
  const [updating, setUpdating] = useState(false);
  const [versions, setVersions] = useState(false);
  const [running, setRunning] = useState<string | null>(null);
  const [asking, setAsking] = useState<PluginActionStep | null>(null);
  const busyRuns = plugin.busy.runs.length;
  const update =
    plugin.update && canUpdatePlugin(plugin) ? plugin.update : null;
  const hasVersions =
    plugin.repository !== null || plugin.previousVersions.length > 0;
  const configurable = plugin.settings.length > 0 || plugin.actions.length > 0;

  const run = async (task: () => Promise<unknown>, success?: string) => {
    try {
      await task();
      if (success) toast.success(success);
    } catch (error) {
      toast.error(companionErrorMessage(error, t));
    }
  };

  async function action(item: CompanionPlugin["actions"][number]) {
    // An action with fields asks for them first.
    if (item.inputs.length > 0) {
      setAsking(firstStep(item));
      return;
    }
    setRunning(item.id);
    try {
      const result = await runPluginAction.mutateAsync({
        id: plugin.id,
        action: item.id,
      });
      const next = nextStep(item, result);
      if (next) setAsking(next);
      else announceAction(result, t("companion.plugins.actionDone"));
    } catch (error) {
      toast.error(companionErrorMessage(error, t));
    } finally {
      setRunning(null);
    }
  }

  return (
    <div className="w-full">
      <SectionHeader
        className="mb-4"
        title={
          <span className="flex flex-wrap items-baseline gap-x-2">
            <span className="break-words" title={plugin.id}>
              {plugin.name}
            </span>
            {plugin.version && (
              <span className="text-sm font-normal text-muted-foreground">
                {plugin.version}
              </span>
            )}
          </span>
        }
        description={
          <div className="flex flex-col gap-1.5">
            <div className="flex flex-wrap items-center gap-1.5">
              <PluginSourceBadge plugin={plugin} />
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
                  variant={pluginStatusVariant(plugin.status)}
                  className="px-1.5 py-0 text-[10px]"
                >
                  {t(`companion.status.${plugin.status}`)}
                </Badge>
              )}
            </div>
            {plugin.description && <p>{plugin.description}</p>}
            {plugin.enabled && plugin.message && (
              <p className="break-words text-xs">{plugin.message}</p>
            )}
            {busyRuns > 0 && (
              <p className="text-xs">
                {t("companion.plugins.inUse", { count: busyRuns })}
              </p>
            )}
            {plugin.updateError && (
              <p className="break-words text-xs text-destructive">
                {t("companion.plugins.updateCheckFailed", {
                  error: plugin.updateError,
                })}
              </p>
            )}
          </div>
        }
      >
        <Switch
          className="mt-1"
          checked={plugin.enabled}
          disabled={setPluginEnabled.isPending}
          aria-label={t("companion.plugins.enabled")}
          onCheckedChange={(enabled) =>
            guard((force) =>
              setPluginEnabled
                .mutateAsync({ id: plugin.id, enabled, force })
                .then(() => {}),
            )
          }
        />
      </SectionHeader>

      <div className="flex flex-wrap items-center gap-2">
        {plugin.enabled && (
          <Button
            size="sm"
            variant="outline"
            disabled={restartPlugin.isPending}
            onClick={() =>
              guard(async (force) => {
                await restartPlugin.mutateAsync({ id: plugin.id, force });
                toast.success(t("companion.plugins.restarted"));
              })
            }
          >
            <RotateCw className="mr-2 size-4" />
            {t("companion.plugins.restart")}
          </Button>
        )}
        {hasVersions && (
          <Button size="sm" variant="outline" onClick={() => setVersions(true)}>
            <History className="mr-2 size-4" />
            {t("companion.plugins.versions.open")}
          </Button>
        )}
        {canPinPlugin(plugin) && (
          <Button
            size="sm"
            variant="outline"
            disabled={setPluginPinned.isPending}
            onClick={() =>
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
          </Button>
        )}
        {plugin.homepage && (
          <Button size="sm" variant="outline" asChild>
            <a href={plugin.homepage} target="_blank" rel="noreferrer">
              <ExternalLink className="mr-2 size-4" />
              {t("companion.plugins.homepage")}
            </a>
          </Button>
        )}
        {plugin.removable && (
          <Button
            size="sm"
            variant="outline"
            className="text-destructive hover-supported:text-destructive sm:ml-auto"
            disabled={removePlugin.isPending}
            onClick={() => setConfirmRemove(true)}
          >
            <Trash2 className="mr-2 size-4" />
            {t("companion.plugins.remove")}
          </Button>
        )}
      </div>

      {update && (
        <section className="mt-6 flex flex-col gap-3 rounded-lg border p-4">
          <div className="flex flex-wrap items-center gap-3">
            <CircleArrowUp className="size-5 shrink-0 text-primary" />
            <div className="flex min-w-0 flex-1 flex-col gap-1">
              <p className="text-sm text-muted-foreground">
                {t("companion.plugins.updateFrom", {
                  current: plugin.version ?? "?",
                  date: releaseDate(update.publishedAt) ?? "",
                })}
              </p>
              {(update.kind || update.prerelease) && (
                <div className="flex flex-wrap gap-1">
                  {update.kind && (
                    <Badge
                      variant={
                        update.kind === "major" ? "destructive" : "secondary"
                      }
                      className="px-1.5 py-0 text-[10px]"
                    >
                      {t(`companion.plugins.kind.${update.kind}`)}
                    </Badge>
                  )}
                  {update.prerelease && (
                    <Badge
                      variant="secondary"
                      className="px-1.5 py-0 text-[10px]"
                    >
                      {t("companion.plugins.prerelease")}
                    </Badge>
                  )}
                </div>
              )}
            </div>
            <Button size="sm" onClick={() => setUpdating(true)}>
              {t("companion.plugins.updateTo", { version: update.latest })}
            </Button>
          </div>
          <div className="max-h-72 overflow-y-auto rounded-md bg-muted/40 p-3">
            <ReleaseNotes notes={update.notes} />
          </div>
        </section>
      )}

      {configurable && (
        <section className="mt-6 flex flex-col gap-3">
          <SectionGroupTitle>
            {t("companion.plugins.settings")}
          </SectionGroupTitle>
          {plugin.actions.length > 0 && (
            <div className="flex flex-wrap gap-2">
              {plugin.actions.map((item) => (
                <Button
                  key={item.id}
                  size="sm"
                  variant="secondary"
                  title={item.description ?? undefined}
                  disabled={!plugin.enabled || running !== null}
                  onClick={() => action(item)}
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
            // The fields span their column; keep them a readable width.
            <div className="max-w-3xl">
              <PluginSettingsForm plugin={plugin} />
            </div>
          )}
        </section>
      )}

      <PluginActionDialog
        plugin={plugin}
        current={asking}
        onChange={setAsking}
      />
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
          guard(async (force) => {
            await removePlugin.mutateAsync({ id: plugin.id, force });
            toast.success(
              t("companion.plugins.removed", { name: plugin.name }),
            );
          });
        }}
      />
      {busyDialog}
    </div>
  );
}
