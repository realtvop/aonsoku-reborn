import { companionPaths } from "@aonsoku/core/companion-shared";
import {
  AlertTriangle,
  CheckCircle2,
  Download,
  Loader2,
  Pause,
  Play,
  SearchIcon,
} from "lucide-react";
import { FormEvent, useMemo, useState } from "react";
import { useTranslation } from "react-i18next";
import { CompanionListSkeleton } from "@/app/components/companion/list-skeleton";
import { RunTriggerDialog } from "@/app/components/companion/run-trigger-dialog";
import { Badge } from "@/app/components/ui/badge";
import { Button } from "@/app/components/ui/button";
import { Input } from "@/app/components/ui/input";
import { CompanionShell } from "@/app/pages/companion/shell";
import { companionMediaUrl } from "@/companion/client";
import { companionErrorMessage } from "@/companion/errors";
import {
  playCompanionPreviews,
  useCompanionPreviewPlaying,
} from "@/companion/preview-playback";
import { companionPreviewSong } from "@/companion/preview-song";
import type {
  CompanionCapabilities,
  DiscoveryResult,
  DiscoveryType,
} from "@/companion/types";
import { cn } from "@/lib/utils";
import { useDiscoverySearch } from "@/queries/companion";
import type { ISong } from "@/types/responses/song";
import { convertSecondsToTime } from "@/utils/convertSecondsToTime";

const TYPES: DiscoveryType[] = ["track", "album", "playlist"];

export default function CompanionDiscoverPage() {
  return (
    <CompanionShell tab="discover">
      {(capabilities) => <Discover capabilities={capabilities} />}
    </CompanionShell>
  );
}

function Discover({ capabilities }: { capabilities: CompanionCapabilities }) {
  const { t } = useTranslation();
  const [draft, setDraft] = useState("");
  const [query, setQuery] = useState("");
  const [type, setType] = useState<DiscoveryType>("track");
  const [providers, setProviders] = useState<string[]>([]);
  const [download, setDownload] = useState<{
    workflowId: string | null;
    inputs: Record<string, string>;
  } | null>(null);
  const searchable = capabilities.providers.filter((p) => p.supportsSearch);
  const params = useMemo(
    () => ({ query, providers, type }),
    [query, providers, type],
  );
  const search = useDiscoverySearch(params);
  const results = search.data?.results;
  // The results that play, by result: Play queues all of them.
  const previews = useMemo(
    () =>
      new Map(
        (results ?? [])
          .filter((result) => result.supportsInstantPreview)
          .map((result) => [
            resultKey(result),
            companionPreviewSong({
              mediaPath: companionPaths.preview(
                result.provider,
                result.externalId,
              ),
              title: result.title,
              artist: result.artist,
              album: result.album,
              artworkPath: result.artworkUrl,
              duration: result.durationSec,
            }),
          ]),
      ),
    [results],
  );

  function playPreview(song: ISong) {
    const songs = [...previews.values()];
    playCompanionPreviews(songs, songs.indexOf(song), query);
  }

  function submit(event: FormEvent<HTMLFormElement>) {
    event.preventDefault();
    setQuery(draft.trim());
  }

  function toggleProvider(id: string) {
    setProviders((current) =>
      current.includes(id)
        ? current.filter((item) => item !== id)
        : [...current, id],
    );
  }

  return (
    <div className="flex flex-col gap-4">
      <form onSubmit={submit} className="flex gap-2">
        <div className="relative flex-1">
          <SearchIcon className="pointer-events-none absolute left-3 top-1/2 size-4 -translate-y-1/2 text-muted-foreground" />
          <Input
            value={draft}
            onChange={(event) => setDraft(event.target.value)}
            placeholder={t("companion.discover.placeholder")}
            className="pl-9"
            autoCorrect="off"
            autoCapitalize="off"
            spellCheck={false}
          />
        </div>
        <Button type="submit" disabled={!draft.trim()}>
          {search.isFetching ? (
            <Loader2 className="size-4 animate-spin" />
          ) : (
            t("companion.discover.search")
          )}
        </Button>
      </form>

      <div className="flex flex-wrap items-center gap-2">
        {TYPES.map((item) => (
          <Chip key={item} active={type === item} onClick={() => setType(item)}>
            {t(`companion.discover.type.${item}`)}
          </Chip>
        ))}
        {searchable.length > 1 && (
          <>
            <span className="mx-1 h-5 w-px bg-border" />
            <Chip
              active={providers.length === 0}
              onClick={() => setProviders([])}
            >
              {t("companion.discover.allProviders")}
            </Chip>
            {searchable.map((provider) => (
              <Chip
                key={provider.id}
                active={providers.includes(provider.id)}
                disabled={provider.status === "unavailable"}
                onClick={() => toggleProvider(provider.id)}
              >
                {provider.name}
              </Chip>
            ))}
          </>
        )}
      </div>

      {search.data?.providerErrors.map((error) => (
        <p
          key={error.provider}
          className="flex items-center gap-2 text-xs text-muted-foreground"
        >
          <AlertTriangle className="size-3.5 text-amber-500" />
          {t("companion.discover.providerError", {
            provider:
              capabilities.providers.find((p) => p.id === error.provider)
                ?.name ?? error.provider,
            message: error.message,
          })}
        </p>
      ))}

      {!query ? (
        <p className="py-16 text-center text-sm text-muted-foreground">
          {t("companion.discover.empty")}
        </p>
      ) : search.error ? (
        <p className="py-16 text-center text-sm text-destructive">
          {companionErrorMessage(search.error, t)}
        </p>
      ) : search.isPending ? (
        <CompanionListSkeleton thumbnail="artwork" />
      ) : search.data && search.data.results.length === 0 ? (
        <p className="py-16 text-center text-sm text-muted-foreground">
          {t("companion.discover.noResults")}
        </p>
      ) : (
        <ul
          className={cn(
            "flex flex-col divide-y rounded-lg border",
            search.isPlaceholderData && "opacity-60",
          )}
        >
          {search.data?.results.map((result) => (
            <ResultRow
              key={resultKey(result)}
              result={result}
              preview={previews.get(resultKey(result))}
              onPreview={playPreview}
              providerName={
                capabilities.providers.find((p) => p.id === result.provider)
                  ?.name ?? result.provider
              }
              canDownload={capabilities.modules.workflow.enabled}
              onDownload={() =>
                setDownload({
                  workflowId: result.recommendedWorkflowId,
                  inputs: result.sourceUrl ? { url: result.sourceUrl } : {},
                })
              }
            />
          ))}
        </ul>
      )}

      <RunTriggerDialog
        open={download !== null}
        onOpenChange={(open) => !open && setDownload(null)}
        workflowId={download?.workflowId}
        presetInputs={download?.inputs}
      />
    </div>
  );
}

function resultKey(result: DiscoveryResult) {
  return `${result.provider}:${result.externalId}`;
}

function Chip({
  active,
  disabled,
  onClick,
  children,
}: {
  active: boolean;
  disabled?: boolean;
  onClick: () => void;
  children: React.ReactNode;
}) {
  return (
    <button
      type="button"
      disabled={disabled}
      onClick={onClick}
      className={cn(
        "rounded-full border px-3 py-1 text-xs font-medium transition-colors disabled:opacity-40",
        active
          ? "border-primary bg-primary text-primary-foreground"
          : "bg-background hover-supported:bg-accent",
      )}
    >
      {children}
    </button>
  );
}

function ResultRow({
  result,
  preview,
  onPreview,
  providerName,
  canDownload,
  onDownload,
}: {
  result: DiscoveryResult;
  /** The queue song when the result supports instant preview. */
  preview: ISong | undefined;
  onPreview: (song: ISong) => void;
  providerName: string;
  canDownload: boolean;
  onDownload: () => void;
}) {
  const { t } = useTranslation();
  const playing = useCompanionPreviewPlaying(preview?.id ?? "");
  const artwork = result.artworkUrl
    ? companionMediaUrl(result.artworkUrl)
    : null;
  const subtitle = [result.artist, result.album].filter(Boolean).join(" · ");

  return (
    <li className="flex items-center gap-3 px-3 py-2">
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
        <p className="truncate text-sm font-medium" title={result.title}>
          {result.title}
        </p>
        <p
          className="truncate text-xs text-muted-foreground"
          title={subtitle || result.sourceUrl || undefined}
        >
          {subtitle || result.sourceUrl}
        </p>
        <div className="mt-1 flex flex-wrap items-center gap-1.5">
          <Badge variant="outline" className="px-1.5 py-0 text-[10px]">
            {providerName}
          </Badge>
          {result.qualityHint && (
            <Badge variant="secondary" className="px-1.5 py-0 text-[10px]">
              {result.qualityHint}
            </Badge>
          )}
          {result.durationSec !== null && (
            <span className="text-[11px] tabular-nums text-muted-foreground">
              {convertSecondsToTime(result.durationSec)}
            </span>
          )}
          {result.inLibrary && (
            <span className="flex items-center gap-1 text-[11px] text-emerald-600 dark:text-emerald-400">
              <CheckCircle2 className="size-3" />
              {t("companion.discover.inLibrary")}
            </span>
          )}
        </div>
      </div>
      {preview && (
        <Button
          size="icon"
          variant="ghost"
          className="size-9 shrink-0 rounded-full"
          onClick={() => onPreview(preview)}
          aria-label={t("companion.discover.preview")}
          title={t("companion.discover.preview")}
        >
          {playing ? (
            <Pause className="size-4 fill-current" />
          ) : (
            <Play className="size-4 fill-current" />
          )}
        </Button>
      )}
      {canDownload && (
        <Button
          size="icon"
          variant="ghost"
          className="size-9 shrink-0 rounded-full"
          onClick={onDownload}
          aria-label={t("companion.discover.download")}
          title={t("companion.discover.download")}
        >
          <Download className="size-4" />
        </Button>
      )}
    </li>
  );
}
