import type { CompanionPluginRelease } from "@aonsoku/core/companion-shared";
import { Github, Loader2 } from "lucide-react";
import { type FormEvent, useEffect, useMemo, useState } from "react";
import { useTranslation } from "react-i18next";
import { toast } from "react-toastify";
import { usePluginBusyGuard } from "@/app/components/settings/pages/companion/plugin-busy";
import {
  ReleaseNotes,
  releaseDate,
} from "@/app/components/settings/pages/companion/release-notes";
import { Badge } from "@/app/components/ui/badge";
import { Button } from "@/app/components/ui/button";
import { ConfirmationDialog } from "@/app/components/ui/confirmation-dialog";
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
import { Skeleton } from "@/app/components/ui/skeleton";
import { Switch } from "@/app/components/ui/switch";
import { CompanionError } from "@/companion/client";
import { companionErrorMessage } from "@/companion/errors";
import { cn } from "@/lib/utils";
import {
  useCompanionAdminMutations,
  useCompanionGitHubReleases,
} from "@/queries/companion";

/**
 * Installs a plugin from a GitHub repository: look up its releases, pick
 * one (the newest stable by default) and read its notes, then install.
 */
export function GitHubInstallDialog({
  open,
  onOpenChange,
}: {
  open: boolean;
  onOpenChange: (open: boolean) => void;
}) {
  const { t } = useTranslation();
  const { installFromGitHub } = useCompanionAdminMutations();
  const { guard, dialog: busyDialog } = usePluginBusyGuard();
  const [draft, setDraft] = useState("");
  const [repo, setRepo] = useState<string | null>(null);
  const [subdir, setSubdir] = useState("");
  const [prerelease, setPrerelease] = useState(false);
  const [selected, setSelected] = useState<string | null>(null);
  const [replaceId, setReplaceId] = useState<string | null>(null);
  const releases = useCompanionGitHubReleases(repo);

  useEffect(() => {
    if (!open) return;
    setDraft("");
    setRepo(null);
    setSubdir("");
    setPrerelease(false);
    setSelected(null);
  }, [open]);

  const shown = useMemo(
    () =>
      (releases.data?.releases ?? []).filter(
        (release) => prerelease || !release.prerelease,
      ),
    [releases.data, prerelease],
  );

  // A release URL names its tag; otherwise the newest one shown.
  useEffect(() => {
    if (!releases.data) return;
    const named = releases.data.tag;
    const current = shown.find((release) => release.tag === selected);
    if (current) return;
    const fromUrl = named
      ? shown.find((release) => release.tag === named)
      : undefined;
    setSelected((fromUrl ?? shown[0])?.tag ?? null);
  }, [releases.data, shown, selected]);

  const release = shown.find((item) => item.tag === selected) ?? null;
  const linkedId = releases.data?.pluginId ?? null;

  function lookUp(event: FormEvent<HTMLFormElement>) {
    event.preventDefault();
    const value = draft.trim();
    if (!value) return;
    setSelected(null);
    setRepo(value);
  }

  async function install(replace: boolean) {
    if (!repo || !release) return;
    // A forced retry after the busy question also ends here.
    await guard(
      async (force) => {
        const plugin = await installFromGitHub.mutateAsync({
          repo,
          version: release.tag,
          prerelease: release.prerelease,
          subdir: subdir.trim() || null,
          replace,
          force,
        });
        toast.success(
          t("companion.plugins.installedVersion", {
            name: plugin.name,
            version: plugin.version ?? release.version,
          }),
        );
        for (const warning of plugin.warnings) toast.warn(warning);
        onOpenChange(false);
      },
      (error) => {
        // Another plugin with this id is installed: ask before replacing.
        const id = conflictingPlugin(error);
        if (replace || !id) return false;
        setReplaceId(id);
        return true;
      },
    );
  }

  return (
    <>
      <Dialog open={open} onOpenChange={onOpenChange}>
        <DialogContent className="flex max-h-[90dvh] flex-col sm:max-w-lg">
          <DialogHeader>
            <DialogTitle>{t("companion.plugins.github.title")}</DialogTitle>
            <DialogDescription>
              {t("companion.plugins.github.description")}
            </DialogDescription>
          </DialogHeader>

          <form onSubmit={lookUp} className="flex gap-2">
            <Input
              autoFocus
              value={draft}
              onChange={(event) => setDraft(event.target.value)}
              placeholder="owner/name"
              aria-label={t("companion.plugins.github.repo")}
              autoComplete="off"
              autoCapitalize="off"
              autoCorrect="off"
              spellCheck={false}
            />
            <Button
              type="submit"
              variant="secondary"
              disabled={!draft.trim() || releases.isFetching}
            >
              {releases.isFetching ? (
                <Loader2 className="mr-2 size-4 animate-spin" />
              ) : (
                <Github className="mr-2 size-4" />
              )}
              {t("companion.plugins.github.lookUp")}
            </Button>
          </form>

          {repo && (
            <div className="flex min-h-0 flex-1 flex-col gap-3">
              {releases.isPending ? (
                <div className="flex flex-col gap-2">
                  {[0, 1, 2].map((index) => (
                    <Skeleton key={index} className="h-12 w-full" />
                  ))}
                </div>
              ) : releases.error || !releases.data ? (
                <p className="text-sm text-destructive">
                  {companionErrorMessage(releases.error, t)}
                </p>
              ) : (
                <>
                  <div className="flex items-center justify-between gap-3">
                    <Label htmlFor="companion-prerelease" className="text-xs">
                      {t("companion.plugins.github.prerelease")}
                    </Label>
                    <Switch
                      id="companion-prerelease"
                      checked={prerelease}
                      onCheckedChange={setPrerelease}
                    />
                  </div>
                  {shown.length === 0 ? (
                    <p className="rounded-lg border p-4 text-center text-sm text-muted-foreground">
                      {t("companion.plugins.github.noReleases")}
                    </p>
                  ) : (
                    <ReleaseList
                      releases={shown}
                      selected={selected}
                      onSelect={setSelected}
                    />
                  )}
                  {release && (
                    <div className="max-h-48 overflow-y-auto rounded-lg border p-3">
                      <ReleaseNotes notes={release.notes} />
                    </div>
                  )}
                  <div className="flex flex-col gap-1">
                    <Label htmlFor="companion-subdir" className="text-xs">
                      {t("companion.plugins.github.subdir")}
                    </Label>
                    <Input
                      id="companion-subdir"
                      value={subdir}
                      onChange={(event) => setSubdir(event.target.value)}
                      placeholder="plugins/my-plugin"
                      className="h-8 text-xs"
                      autoComplete="off"
                      spellCheck={false}
                    />
                  </div>
                  {linkedId && (
                    <p className="text-xs text-muted-foreground">
                      {t("companion.plugins.github.linked", { id: linkedId })}
                    </p>
                  )}
                </>
              )}
            </div>
          )}

          <p className="text-xs text-muted-foreground">
            {t("companion.plugins.warning")}
          </p>
          <DialogFooter>
            <Button
              disabled={
                !release ||
                installFromGitHub.isPending ||
                releases.data?.installAllowed === false
              }
              onClick={() => install(linkedId !== null)}
            >
              {installFromGitHub.isPending && (
                <Loader2 className="mr-2 size-4 animate-spin" />
              )}
              {release
                ? t("companion.plugins.github.installVersion", {
                    version: release.version,
                  })
                : t("companion.plugins.install")}
            </Button>
          </DialogFooter>
        </DialogContent>
      </Dialog>

      <ConfirmationDialog
        open={replaceId !== null}
        onOpenChange={(value) => !value && setReplaceId(null)}
        title={t("companion.plugins.replaceTitle")}
        description={t("companion.plugins.replaceGitHubDescription", {
          id: replaceId ?? "",
        })}
        confirmLabel={t("companion.plugins.replace")}
        onConfirm={() => {
          setReplaceId(null);
          install(true);
        }}
      />
      {busyDialog}
    </>
  );
}

/** The id of the installed plugin an install would replace. */
export function conflictingPlugin(error: unknown): string | null {
  return error instanceof CompanionError &&
    error.status === 409 &&
    error.code !== "PLUGIN_BUSY" &&
    typeof error.details.id === "string"
    ? error.details.id
    : null;
}

function ReleaseList({
  releases,
  selected,
  onSelect,
}: {
  releases: readonly CompanionPluginRelease[];
  selected: string | null;
  onSelect: (tag: string) => void;
}) {
  const { t } = useTranslation();
  return (
    <div
      role="radiogroup"
      aria-label={t("companion.plugins.github.releases")}
      className="flex max-h-48 flex-col gap-1 overflow-y-auto"
    >
      {releases.map((release) => (
        <button
          key={release.tag}
          type="button"
          role="radio"
          aria-checked={release.tag === selected}
          onClick={() => onSelect(release.tag)}
          className={cn(
            "flex items-center gap-2 rounded-md border px-3 py-2 text-left text-sm transition-colors",
            release.tag === selected
              ? "border-primary bg-primary/5"
              : "hover:bg-accent",
          )}
        >
          <span className="font-medium">{release.version}</span>
          {release.name && release.name !== release.tag && (
            <span
              className="min-w-0 truncate text-xs text-muted-foreground"
              title={release.name}
            >
              {release.name}
            </span>
          )}
          <span className="ml-auto flex shrink-0 items-center gap-1">
            {release.prerelease && (
              <Badge variant="secondary" className="px-1.5 py-0 text-[10px]">
                {t("companion.plugins.prerelease")}
              </Badge>
            )}
            {release.installed && (
              <Badge variant="outline" className="px-1.5 py-0 text-[10px]">
                {t("companion.plugins.current")}
              </Badge>
            )}
            <span className="text-xs text-muted-foreground">
              {releaseDate(release.publishedAt)}
            </span>
          </span>
        </button>
      ))}
    </div>
  );
}
