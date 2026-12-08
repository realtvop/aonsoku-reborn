import { ChevronDown, ExternalLink, Loader2 } from "lucide-react";
import { useState } from "react";
import { useTranslation } from "react-i18next";
import { toast } from "react-toastify";
import { usePluginBusyGuard } from "@/app/components/settings/pages/companion/plugin-busy";
import {
  ReleaseNotes,
  releaseDate,
} from "@/app/components/settings/pages/companion/release-notes";
import { Badge } from "@/app/components/ui/badge";
import { Button } from "@/app/components/ui/button";
import {
  Dialog,
  DialogContent,
  DialogDescription,
  DialogFooter,
  DialogHeader,
  DialogTitle,
} from "@/app/components/ui/dialog";
import { Skeleton } from "@/app/components/ui/skeleton";
import { companionErrorMessage } from "@/companion/errors";
import type { CompanionPlugin } from "@/companion/types";
import { cn } from "@/lib/utils";
import {
  useCompanionAdminMutations,
  useCompanionPluginVersions,
} from "@/queries/companion";

type Installed = {
  name: string;
  version: string | null;
  warnings: readonly string[];
};

function useInstalledToast() {
  const { t } = useTranslation();
  return (plugin: Installed) => {
    toast.success(
      t("companion.plugins.installedVersion", {
        name: plugin.name,
        version: plugin.version ?? "",
      }),
    );
    for (const warning of plugin.warnings) toast.warn(warning);
  };
}

/** "Update to x.y.z", with the release notes, for a plugin with an update. */
export function PluginUpdateDialog({
  plugin,
  open,
  onOpenChange,
}: {
  plugin: CompanionPlugin;
  open: boolean;
  onOpenChange: (open: boolean) => void;
}) {
  const { t } = useTranslation();
  const { updatePlugin } = useCompanionAdminMutations();
  const { guard, dialog } = usePluginBusyGuard();
  const installed = useInstalledToast();
  const update = plugin.update;
  if (!update) return null;

  const run = () =>
    guard(async (force) => {
      installed(
        await updatePlugin.mutateAsync({
          id: plugin.id,
          version: update.tag,
          force,
        }),
      );
      onOpenChange(false);
    });

  return (
    <>
      <Dialog open={open} onOpenChange={onOpenChange}>
        <DialogContent className="flex max-h-[90dvh] flex-col sm:max-w-lg">
          <DialogHeader>
            <DialogTitle>
              {t("companion.plugins.updateTitle", {
                name: plugin.name,
                version: update.latest,
              })}
            </DialogTitle>
            <DialogDescription>
              {t("companion.plugins.updateFrom", {
                current: plugin.version ?? "?",
                date: releaseDate(update.publishedAt) ?? "",
              })}
            </DialogDescription>
          </DialogHeader>
          <div className="flex flex-wrap gap-1">
            {update.kind && (
              <Badge
                variant={update.kind === "major" ? "destructive" : "secondary"}
                className="px-1.5 py-0 text-[10px]"
              >
                {t(`companion.plugins.kind.${update.kind}`)}
              </Badge>
            )}
            {update.prerelease && (
              <Badge variant="secondary" className="px-1.5 py-0 text-[10px]">
                {t("companion.plugins.prerelease")}
              </Badge>
            )}
          </div>
          <div className="min-h-0 flex-1 overflow-y-auto rounded-lg border p-3">
            <ReleaseNotes notes={update.notes} />
          </div>
          {update.kind === "major" && (
            <p className="text-xs text-muted-foreground">
              {t("companion.plugins.majorWarning")}
            </p>
          )}
          {plugin.pinned && (
            <p className="text-xs text-muted-foreground">
              {t("companion.plugins.pinnedUpdate")}
            </p>
          )}
          <DialogFooter className="gap-2">
            <Button variant="ghost" asChild>
              <a href={update.url} target="_blank" rel="noreferrer">
                <ExternalLink className="mr-2 size-4" />
                {t("companion.plugins.onGitHub")}
              </a>
            </Button>
            <Button disabled={updatePlugin.isPending} onClick={run}>
              {updatePlugin.isPending && (
                <Loader2 className="mr-2 size-4 animate-spin" />
              )}
              {t("companion.plugins.updateTo", { version: update.latest })}
            </Button>
          </DialogFooter>
        </DialogContent>
      </Dialog>
      {dialog}
    </>
  );
}

/**
 * Every release of a GitHub plugin, to install a chosen one, and the
 * versions the server kept, to roll back to.
 */
export function PluginVersionsDialog({
  plugin,
  open,
  onOpenChange,
}: {
  plugin: CompanionPlugin;
  open: boolean;
  onOpenChange: (open: boolean) => void;
}) {
  const { t } = useTranslation();
  const versions = useCompanionPluginVersions(open ? plugin.id : null);
  const { updatePlugin, rollbackPlugin } = useCompanionAdminMutations();
  const { guard, dialog } = usePluginBusyGuard();
  const installed = useInstalledToast();
  const [expanded, setExpanded] = useState<string | null>(null);
  const [working, setWorking] = useState<string | null>(null);

  async function change(
    key: string,
    task: (force: boolean) => Promise<Installed>,
  ) {
    setWorking(key);
    try {
      await guard(async (force) => {
        installed(await task(force));
        onOpenChange(false);
      });
    } finally {
      setWorking(null);
    }
  }

  const data = versions.data;
  return (
    <>
      <Dialog open={open} onOpenChange={onOpenChange}>
        <DialogContent className="flex max-h-[90dvh] flex-col sm:max-w-lg">
          <DialogHeader>
            <DialogTitle>
              {t("companion.plugins.versions.title", { name: plugin.name })}
            </DialogTitle>
            <DialogDescription>
              {plugin.repository
                ? t("companion.plugins.versions.description", {
                    repository: plugin.repository,
                    version: plugin.version ?? "?",
                  })
                : t("companion.plugins.versions.notLinked")}
            </DialogDescription>
          </DialogHeader>

          <div className="flex min-h-0 flex-1 flex-col gap-4 overflow-y-auto">
            {versions.isPending ? (
              <div className="flex flex-col gap-2">
                {[0, 1, 2].map((index) => (
                  <Skeleton key={index} className="h-12 w-full" />
                ))}
              </div>
            ) : versions.error || !data ? (
              <p className="text-sm text-destructive">
                {companionErrorMessage(versions.error, t)}
              </p>
            ) : (
              <>
                {data.releases.length > 0 && (
                  <section className="flex flex-col gap-1">
                    <h3 className="text-xs font-medium text-muted-foreground">
                      {t("companion.plugins.versions.releases")}
                    </h3>
                    {data.releases.map((release) => (
                      <div key={release.tag} className="rounded-md border">
                        <div className="flex items-center gap-2 px-3 py-2 text-sm">
                          <button
                            type="button"
                            className="flex min-w-0 flex-1 items-center gap-2 text-left"
                            aria-expanded={expanded === release.tag}
                            onClick={() =>
                              setExpanded((current) =>
                                current === release.tag ? null : release.tag,
                              )
                            }
                          >
                            <ChevronDown
                              className={cn(
                                "size-4 shrink-0 transition-transform",
                                expanded === release.tag && "rotate-180",
                              )}
                            />
                            <span className="font-medium">
                              {release.version}
                            </span>
                            {release.prerelease && (
                              <Badge
                                variant="secondary"
                                className="px-1.5 py-0 text-[10px]"
                              >
                                {t("companion.plugins.prerelease")}
                              </Badge>
                            )}
                            <span className="truncate text-xs text-muted-foreground">
                              {releaseDate(release.publishedAt)}
                            </span>
                          </button>
                          {release.installed ? (
                            <Badge
                              variant="outline"
                              className="px-1.5 py-0 text-[10px]"
                            >
                              {t("companion.plugins.current")}
                            </Badge>
                          ) : (
                            <Button
                              size="sm"
                              variant="secondary"
                              className="h-7"
                              disabled={
                                working !== null || !data.installAllowed
                              }
                              onClick={() =>
                                change(release.tag, (force) =>
                                  updatePlugin.mutateAsync({
                                    id: plugin.id,
                                    version: release.tag,
                                    force,
                                  }),
                                )
                              }
                            >
                              {working === release.tag && (
                                <Loader2 className="mr-1 size-3 animate-spin" />
                              )}
                              {t("companion.plugins.versions.install")}
                            </Button>
                          )}
                        </div>
                        {expanded === release.tag && (
                          <div className="border-t px-3 py-2">
                            <ReleaseNotes notes={release.notes} />
                          </div>
                        )}
                      </div>
                    ))}
                  </section>
                )}

                <section className="flex flex-col gap-1">
                  <h3 className="text-xs font-medium text-muted-foreground">
                    {t("companion.plugins.versions.saved")}
                  </h3>
                  {data.previous.length === 0 ? (
                    <p className="text-xs text-muted-foreground">
                      {t("companion.plugins.versions.noSaved")}
                    </p>
                  ) : (
                    data.previous.map((saved) => (
                      <div
                        key={saved.version}
                        className="flex items-center gap-2 rounded-md border px-3 py-2 text-sm"
                      >
                        <span className="font-medium">{saved.version}</span>
                        <span className="truncate text-xs text-muted-foreground">
                          {t("companion.plugins.versions.savedAt", {
                            date: releaseDate(saved.savedAt) ?? "",
                          })}
                        </span>
                        <Button
                          size="sm"
                          variant="secondary"
                          className="ml-auto h-7"
                          disabled={working !== null}
                          onClick={() =>
                            change(`saved:${saved.version}`, (force) =>
                              rollbackPlugin.mutateAsync({
                                id: plugin.id,
                                version: saved.version,
                                force,
                              }),
                            )
                          }
                        >
                          {working === `saved:${saved.version}` && (
                            <Loader2 className="mr-1 size-3 animate-spin" />
                          )}
                          {t("companion.plugins.versions.rollback")}
                        </Button>
                      </div>
                    ))
                  )}
                  {data.previous.length > 0 && (
                    <p className="text-xs text-muted-foreground">
                      {t("companion.plugins.versions.rollbackPins")}
                    </p>
                  )}
                </section>
              </>
            )}
          </div>
        </DialogContent>
      </Dialog>
      {dialog}
    </>
  );
}
