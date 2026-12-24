import {
  AlertTriangle,
  ArrowLeft,
  CheckCircle2,
  Loader2,
  Pause,
  Pencil,
  Play,
  RotateCcw,
  Square,
  Trash2,
} from "lucide-react";
import { useEffect, useMemo, useRef, useState } from "react";
import { useTranslation } from "react-i18next";
import { Link, useNavigate, useParams } from "react-router-dom";
import { toast } from "react-toastify";
import { CompanionListSkeleton } from "@/app/components/companion/list-skeleton";
import { MetadataDialog } from "@/app/components/companion/metadata-dialog";
import {
  RunStatusBadge,
  StepStatusIcon,
} from "@/app/components/companion/run-status";
import { Button } from "@/app/components/ui/button";
import { Checkbox } from "@/app/components/ui/checkbox";
import { ConfirmationDialog } from "@/app/components/ui/confirmation-dialog";
import { Progress } from "@/app/components/ui/progress";
import {
  Select,
  SelectContent,
  SelectItem,
  SelectTrigger,
  SelectValue,
} from "@/app/components/ui/select";
import { Skeleton } from "@/app/components/ui/skeleton";
import { useCompanionRunEvents } from "@/app/hooks/use-companion-run-events";
import { CompanionSectionPage } from "@/app/pages/companion/shell";
import { companionMediaUrl } from "@/companion/client";
import { companionErrorMessage } from "@/companion/errors";
import {
  playCompanionPreviews,
  useCompanionPreviewPlaying,
} from "@/companion/preview-playback";
import { companionPreviewSong } from "@/companion/preview-song";
import {
  ACTIVE_RUN_STATUSES,
  type DuplicatePolicy,
  type RunArtifact,
  type WorkflowRun,
} from "@/companion/types";
import { cn } from "@/lib/utils";
import { useCompanionMutations, useRun } from "@/queries/companion";
import { ROUTES } from "@/routes/routesList";
import type { ISong } from "@/types/responses/song";
import { convertSecondsToTime } from "@/utils/convertSecondsToTime";
import dateTime from "@/utils/dateTime";

export default function CompanionRunPage() {
  const { runId } = useParams<{ runId: string }>();
  return (
    <CompanionSectionPage section="runs">
      {() => <RunDetail runId={runId ?? ""} />}
    </CompanionSectionPage>
  );
}

function RunDetail({ runId }: { runId: string }) {
  const { t } = useTranslation();
  const navigate = useNavigate();
  const run = useRun(runId);
  const { logs, connected } = useCompanionRunEvents(runId);
  const { runAction } = useCompanionMutations();
  const [confirmDelete, setConfirmDelete] = useState(false);

  if (run.isPending) {
    return (
      <div className="flex flex-col gap-4" aria-busy="true">
        <Skeleton className="h-7 w-2/3" />
        <Skeleton className="h-4 w-1/3" />
        <CompanionListSkeleton rows={4} />
      </div>
    );
  }
  if (run.error || !run.data) {
    return (
      <p className="py-16 text-center text-sm text-destructive">
        {companionErrorMessage(run.error, t)}
      </p>
    );
  }
  const data = run.data;
  const active = ACTIVE_RUN_STATUSES.includes(data.status);

  const act = (action: "cancel" | "retry" | "delete") =>
    runAction.mutate(
      { runId, action },
      {
        onSuccess: () => {
          if (action === "delete") navigate(ROUTES.COMPANION.RUNS);
        },
        onError: (error) => toast.error(companionErrorMessage(error, t)),
      },
    );

  return (
    <div className="flex flex-col gap-6">
      <div className="flex flex-wrap items-start gap-3">
        <Link
          to={ROUTES.COMPANION.RUNS}
          className="hidden items-center gap-1 text-sm text-muted-foreground hover-supported:text-foreground md:flex"
        >
          <ArrowLeft className="size-4" />
          {t("companion.runs.back")}
        </Link>
        <div className="ml-auto flex flex-wrap gap-2">
          {active && (
            <Button size="sm" variant="outline" onClick={() => act("cancel")}>
              <Square className="mr-1.5 size-3.5" />
              {t("companion.runs.cancel")}
            </Button>
          )}
          {(data.status === "failed" || data.status === "cancelled") && (
            <Button size="sm" variant="outline" onClick={() => act("retry")}>
              <RotateCcw className="mr-1.5 size-3.5" />
              {t("companion.runs.retry")}
            </Button>
          )}
          <Button
            size="sm"
            variant="ghost"
            className="text-destructive"
            onClick={() => setConfirmDelete(true)}
          >
            <Trash2 className="mr-1.5 size-3.5" />
            {t("companion.runs.delete")}
          </Button>
        </div>
      </div>

      <div>
        <div className="flex flex-wrap items-center gap-2">
          <h2 className="text-xl font-semibold">{data.workflowName}</h2>
          <RunStatusBadge status={data.status} />
          {active && !connected && (
            <Loader2 className="size-4 animate-spin text-muted-foreground" />
          )}
        </div>
        <p className="mt-1 text-xs text-muted-foreground">
          {dateTime(data.createdAt).format("LLL")}
          {data.expiresAt &&
            data.status !== "expired" &&
            ` · ${t("companion.runs.expires", { time: dateTime(data.expiresAt).fromNow() })}`}
        </p>
        {data.error && (
          <p className="mt-2 flex items-start gap-2 rounded-md bg-destructive/10 p-2 text-sm text-destructive">
            <AlertTriangle className="mt-0.5 size-4 shrink-0" />
            {data.error.message}
          </p>
        )}
      </div>

      <section className="flex flex-col gap-2">
        <h3 className="text-sm font-semibold">{t("companion.runs.steps")}</h3>
        <ol className="flex flex-col gap-2 rounded-lg border p-3">
          {data.steps.map((step) => (
            <li key={step.id} className="flex flex-col gap-1">
              <div className="flex items-center gap-2 text-sm">
                <StepStatusIcon status={step.status} />
                <span className="flex-1 truncate" title={step.name}>
                  {step.name}
                </span>
                <span className="text-xs text-muted-foreground">
                  {t(`companion.runs.stepStatus.${step.status}`)}
                </span>
              </div>
              {step.status === "running" && step.progress !== null && (
                <Progress value={step.progress} className="ml-6 h-1" />
              )}
              {step.status === "failed" && step.error && (
                <p className="ml-6 text-xs text-destructive">{step.error}</p>
              )}
            </li>
          ))}
        </ol>
      </section>

      <Artifacts run={data} />

      <LogPanel logs={logs} />

      <ConfirmationDialog
        open={confirmDelete}
        onOpenChange={setConfirmDelete}
        title={t("companion.runs.deleteTitle")}
        description={t("companion.runs.deleteDescription")}
        confirmLabel={t("companion.runs.delete")}
        onConfirm={() => {
          setConfirmDelete(false);
          act("delete");
        }}
      />
    </div>
  );
}

function LogPanel({
  logs,
}: {
  logs: { stepId: string; stream: string; line: string }[];
}) {
  const { t } = useTranslation();
  const ref = useRef<HTMLPreElement>(null);
  const stick = useRef(true);

  useEffect(() => {
    const element = ref.current;
    if (element && stick.current && logs.length > 0) {
      element.scrollTop = element.scrollHeight;
    }
  }, [logs]);

  return (
    <section className="flex flex-col gap-2">
      <h3 className="text-sm font-semibold">{t("companion.runs.logs")}</h3>
      <pre
        ref={ref}
        onScroll={(event) => {
          const element = event.currentTarget;
          stick.current =
            element.scrollHeight - element.scrollTop - element.clientHeight <
            24;
        }}
        className="max-h-72 overflow-auto rounded-lg border bg-muted/40 p-3 font-mono text-[11px] leading-relaxed"
      >
        {logs.length === 0
          ? t("companion.runs.noLogs")
          : logs.map((entry, index) => (
              <div
                // Lines can repeat; their position is their identity.
                key={`${index}-${entry.stepId}`}
                className={cn(
                  "whitespace-pre-wrap break-all",
                  entry.stream === "stderr" &&
                    "text-amber-600 dark:text-amber-400",
                )}
              >
                <span className="text-muted-foreground">[{entry.stepId}] </span>
                {entry.line}
              </div>
            ))}
      </pre>
    </section>
  );
}

/** An artifact's queue song: its title falls back to the file name. */
function artifactPreviewSong(artifact: RunArtifact): ISong {
  return companionPreviewSong({
    mediaPath: artifact.streamUrl,
    title: artifact.metadata.title || artifact.filename,
    artist: artifact.metadata.artist,
    album: artifact.metadata.album,
    artworkPath: artifact.artworkUrl,
    duration: artifact.durationSec,
  });
}

function Artifacts({ run }: { run: WorkflowRun }) {
  const { t } = useTranslation();
  const { commitRun } = useCompanionMutations();
  const staged = useMemo(
    () => run.artifacts.filter((artifact) => !artifact.committedPath),
    [run.artifacts],
  );
  // The run's playable tracks, imported ones too (the server follows them to
  // their new path): Play queues all of them, named after the workflow.
  const previews = useMemo(
    () =>
      new Map(
        run.artifacts
          .filter((artifact) => artifact.streamUrl)
          .map((artifact) => [artifact.id, artifactPreviewSong(artifact)]),
      ),
    [run.artifacts],
  );
  const sourceName = run.workflowName || t("companion.title");

  function playPreview(song: ISong) {
    const songs = [...previews.values()];
    playCompanionPreviews(songs, songs.indexOf(song), sourceName);
  }
  const [selected, setSelected] = useState<string[]>([]);
  const [onDuplicate, setOnDuplicate] = useState<DuplicatePolicy>("skip");
  const reviewable = run.status === "awaiting_review";
  const seen = useRef(new Set<string>());

  // New staged tracks start selected; tracks already seen keep the choice.
  useEffect(() => {
    const ids = staged.map((artifact) => artifact.id);
    const fresh = ids.filter((id) => !seen.current.has(id));
    for (const id of fresh) seen.current.add(id);
    setSelected((current) => [
      ...current.filter((id) => ids.includes(id)),
      ...fresh,
    ]);
  }, [staged]);

  async function commit() {
    try {
      const result = await commitRun.mutateAsync({
        runId: run.id,
        artifactIds: selected,
        onDuplicate,
      });
      const skipped = result.skipped?.length ?? 0;
      toast.success(
        [
          t("companion.runs.imported", { count: result.imported.length }),
          skipped > 0 ? t("companion.runs.skipped", { count: skipped }) : null,
          result.scanTriggered ? t("companion.runs.scanScheduled") : null,
        ]
          .filter(Boolean)
          .join(" · "),
      );
    } catch (error) {
      toast.error(companionErrorMessage(error, t));
    }
  }

  return (
    <section className="flex flex-col gap-2">
      <div className="flex flex-wrap items-center gap-2">
        <h3 className="text-sm font-semibold">{t("companion.runs.staged")}</h3>
        {reviewable && staged.length > 1 && (
          <label className="ml-2 flex items-center gap-1.5 text-xs text-muted-foreground">
            <Checkbox
              checked={selected.length === staged.length}
              onCheckedChange={(checked) =>
                setSelected(checked ? staged.map((a) => a.id) : [])
              }
            />
            {t("companion.runs.selectAll")}
          </label>
        )}
      </div>
      {run.artifacts.length === 0 ? (
        <p className="rounded-lg border p-4 text-center text-sm text-muted-foreground">
          {t("companion.runs.noArtifacts")}
        </p>
      ) : (
        <ul className="flex flex-col divide-y rounded-lg border">
          {run.artifacts.map((artifact) => (
            <ArtifactRow
              key={artifact.id}
              runId={run.id}
              artifact={artifact}
              preview={previews.get(artifact.id)}
              onPreview={playPreview}
              reviewable={reviewable}
              checked={selected.includes(artifact.id)}
              onCheckedChange={(checked) =>
                setSelected((current) =>
                  checked
                    ? [...current, artifact.id]
                    : current.filter((id) => id !== artifact.id),
                )
              }
            />
          ))}
        </ul>
      )}
      {reviewable && staged.length > 0 && (
        <div className="flex flex-wrap items-center justify-end gap-2 pt-1">
          <span className="text-xs text-muted-foreground">
            {t("companion.runs.onDuplicate")}
          </span>
          <Select
            value={onDuplicate}
            onValueChange={(value) => setOnDuplicate(value as DuplicatePolicy)}
          >
            <SelectTrigger className="h-8 w-36">
              <SelectValue />
            </SelectTrigger>
            <SelectContent>
              {(["skip", "rename", "overwrite"] as const).map((policy) => (
                <SelectItem key={policy} value={policy}>
                  {t(`companion.runs.duplicate.${policy}`)}
                </SelectItem>
              ))}
            </SelectContent>
          </Select>
          <Button
            size="sm"
            disabled={selected.length === 0 || commitRun.isPending}
            onClick={commit}
          >
            {commitRun.isPending && (
              <Loader2 className="mr-2 size-4 animate-spin" />
            )}
            {t("companion.runs.importSelected", { count: selected.length })}
          </Button>
        </div>
      )}
    </section>
  );
}

function formatBytes(bytes: number) {
  if (bytes < 1024 * 1024) return `${(bytes / 1024).toFixed(0)} KB`;
  return `${(bytes / 1024 / 1024).toFixed(1)} MB`;
}

function ArtifactRow({
  runId,
  artifact,
  preview,
  onPreview,
  reviewable,
  checked,
  onCheckedChange,
}: {
  runId: string;
  artifact: RunArtifact;
  preview: ISong | undefined;
  onPreview: (song: ISong) => void;
  reviewable: boolean;
  checked: boolean;
  onCheckedChange: (checked: boolean) => void;
}) {
  const { t } = useTranslation();
  const { updateArtifact } = useCompanionMutations();
  const [editing, setEditing] = useState(false);
  const playing = useCompanionPreviewPlaying(preview?.id ?? "");
  const metadata = artifact.metadata;
  const artwork = artifact.artworkUrl
    ? companionMediaUrl(artifact.artworkUrl)
    : null;
  const title = metadata.title || artifact.filename;
  const subtitle = [metadata.artist, metadata.album]
    .filter(Boolean)
    .join(" · ");
  const technical = [
    artifact.codec?.toUpperCase(),
    artifact.bitrateKbps ? `${artifact.bitrateKbps} kbps` : null,
    artifact.sampleRateHz
      ? `${(artifact.sampleRateHz / 1000).toFixed(1)} kHz`
      : null,
    artifact.durationSec !== null
      ? convertSecondsToTime(artifact.durationSec)
      : null,
    formatBytes(artifact.sizeBytes),
  ].filter(Boolean);
  const committed = Boolean(artifact.committedPath);

  return (
    <li className="flex items-center gap-3 px-3 py-2.5">
      {reviewable && !committed && (
        <Checkbox
          checked={checked}
          onCheckedChange={(v) => onCheckedChange(v === true)}
        />
      )}
      <div className="size-12 shrink-0 overflow-hidden rounded-md bg-muted">
        {artwork && (
          <img
            src={artwork}
            alt=""
            loading="lazy"
            className="size-full object-cover"
          />
        )}
      </div>
      <div className="min-w-0 flex-1">
        <p className="truncate text-sm font-medium" title={title}>
          {title}
        </p>
        {subtitle && (
          <p
            className="truncate text-xs text-muted-foreground"
            title={subtitle}
          >
            {subtitle}
          </p>
        )}
        <p className="truncate text-[11px] text-muted-foreground">
          {technical.join(" · ")}
        </p>
        {committed ? (
          <p
            className="mt-0.5 flex items-center gap-1 text-[11px] text-emerald-600 dark:text-emerald-400"
            title={artifact.committedPath ?? undefined}
          >
            <CheckCircle2 className="size-3 shrink-0" />
            <span className="truncate">
              {t("companion.runs.committedTo", {
                path: artifact.committedPath,
              })}
            </span>
          </p>
        ) : (
          artifact.inLibraryMatch && (
            <p
              className="mt-0.5 flex items-center gap-1 text-[11px] text-amber-600 dark:text-amber-400"
              title={artifact.inLibraryMatch.relativePath}
            >
              <AlertTriangle className="size-3 shrink-0" />
              <span className="truncate">
                {t("companion.runs.exists", {
                  path: artifact.inLibraryMatch.relativePath,
                })}
              </span>
            </p>
          )
        )}
      </div>
      {preview && (
        <Button
          size="icon"
          variant="ghost"
          className="size-9 shrink-0 rounded-full"
          aria-label={t("companion.discover.preview")}
          onClick={() => onPreview(preview)}
        >
          {playing ? (
            <Pause className="size-4 fill-current" />
          ) : (
            <Play className="size-4 fill-current" />
          )}
        </Button>
      )}
      {reviewable && !committed && (
        <Button
          size="icon"
          variant="ghost"
          className="size-9 shrink-0 rounded-full"
          aria-label={t("companion.runs.editMetadata")}
          title={t("companion.runs.editMetadata")}
          onClick={() => setEditing(true)}
        >
          <Pencil className="size-4" />
        </Button>
      )}
      <MetadataDialog
        open={editing}
        onOpenChange={setEditing}
        title={artifact.filename}
        initial={metadata}
        onSave={async ({ metadata: changes }) => {
          try {
            await updateArtifact.mutateAsync({
              runId,
              artifactId: artifact.id,
              metadata: changes,
            });
            toast.success(t("companion.metadata.saved"));
          } catch (error) {
            toast.error(companionErrorMessage(error, t));
            throw error;
          }
        }}
      />
    </li>
  );
}
