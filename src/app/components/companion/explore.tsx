import {
  type CompanionLookupKind,
  companionPaths,
} from "@aonsoku/core/companion-shared";
import type { TFunction } from "i18next";
import {
  AlertTriangle,
  CheckCircle2,
  ChevronRight,
  Download,
  Loader2,
  Pause,
  Play,
  RadioTower,
} from "lucide-react";
import { useMemo } from "react";
import { useTranslation } from "react-i18next";
import { Link } from "react-router-dom";
import { toast } from "react-toastify";
import { CompanionListSkeleton } from "@/app/components/companion/list-skeleton";
import { Badge } from "@/app/components/ui/badge";
import { Button } from "@/app/components/ui/button";
import { companionMediaUrl } from "@/companion/client";
import { companionErrorMessage } from "@/companion/errors";
import {
  playCompanionPreviews,
  useCompanionPreviewPlaying,
} from "@/companion/preview-playback";
import { companionPreviewSong } from "@/companion/preview-song";
import {
  librarySeeds,
  startCompanionStation,
  useCompanionStation,
} from "@/companion/station-playback";
import type { CompanionCapabilities, DiscoveryResult } from "@/companion/types";
import { cn } from "@/lib/utils";
import { useCompanionExplore, useCompanionStations } from "@/queries/companion";
import { ROUTES } from "@/routes/routesList";
import type { ISong } from "@/types/responses/song";
import { convertSecondsToTime } from "@/utils/convertSecondsToTime";

type Section = {
  provider: string;
  feed: string | null;
  id: string;
  title: string;
  subtitle: string | null;
  layout: "shelf" | "grid" | "list" | "chart";
  items: readonly DiscoveryResult[];
  more: { provider: string; feed: string; cursor: string } | null;
};

export function resultKey(result: DiscoveryResult) {
  return `${result.provider}:${result.externalId}`;
}

const LOOKUP_KINDS: readonly string[] = ["album", "artist", "playlist"];

/** The page a result opens, when its provider has one for its kind. */
export function itemRoute(
  result: { provider: string; type: string; externalId: string },
  capabilities: CompanionCapabilities,
): string | null {
  if (!LOOKUP_KINDS.includes(result.type)) return null;
  const provider = capabilities.providers.find((p) => p.id === result.provider);
  if (!provider?.lookup?.includes(result.type)) return null;
  return ROUTES.COMPANION.ITEM.PAGE(
    result.provider,
    result.type as CompanionLookupKind,
    result.externalId,
  );
}

/** The artist page of a result, when there is one. */
export function artistRoute(
  result: DiscoveryResult,
  capabilities: CompanionCapabilities,
): string | null {
  return result.artistId
    ? itemRoute(
        {
          provider: result.provider,
          type: "artist",
          externalId: result.artistId,
        },
        capabilities,
      )
    : null;
}

export function canDownload(
  result: DiscoveryResult,
  capabilities: CompanionCapabilities,
) {
  return (
    result.type !== "artist" &&
    capabilities.modules.workflow.enabled &&
    (result.downloadWorkflowIds
      ? result.downloadWorkflowIds.length > 0
      : Boolean(result.sourceUrl))
  );
}

/**
 * The queue songs of the results that preview at once, by result key, and
 * a player that queues all of them under `name`.
 */
export function usePreviews(
  results: readonly DiscoveryResult[] | undefined,
  name: string,
) {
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
  const play = (song: ISong) => {
    const songs = [...previews.values()];
    playCompanionPreviews(songs, Math.max(0, songs.indexOf(song)), name);
  };
  return { previews, play };
}

function Artwork({
  result,
  className,
}: {
  result: DiscoveryResult;
  className?: string;
}) {
  const artwork = result.artworkUrl
    ? companionMediaUrl(result.artworkUrl)
    : null;
  return (
    <div
      className={cn(
        "shrink-0 overflow-hidden bg-muted",
        result.type === "artist" ? "rounded-full" : "rounded-md",
        className,
      )}
    >
      {artwork && (
        <img
          src={artwork}
          alt=""
          loading="lazy"
          className="size-full object-cover"
        />
      )}
    </div>
  );
}

function PreviewButton({
  song,
  onPlay,
  className,
}: {
  song: ISong;
  onPlay: (song: ISong) => void;
  className?: string;
}) {
  const { t } = useTranslation();
  const playing = useCompanionPreviewPlaying(song.id);
  return (
    <Button
      size="icon"
      variant="ghost"
      className={cn("size-9 shrink-0 rounded-full", className)}
      onClick={(event) => {
        event.preventDefault();
        event.stopPropagation();
        onPlay(song);
      }}
      aria-label={t("companion.discover.preview")}
      title={t("companion.discover.preview")}
    >
      {playing ? (
        <Pause className="size-4 fill-current" />
      ) : (
        <Play className="size-4 fill-current" />
      )}
    </Button>
  );
}

/** One result as a row: search results, track lists and charts. */
export function ResultRow({
  result,
  capabilities,
  preview,
  onPreview,
  onDownload,
  rank,
  showArtwork = true,
  showProvider = true,
}: {
  result: DiscoveryResult;
  capabilities: CompanionCapabilities;
  /** The queue song when the result previews at once. */
  preview: ISong | undefined;
  onPreview: (song: ISong) => void;
  onDownload: (result: DiscoveryResult) => void;
  /** A chart position or track number in front of the row. */
  rank?: number | null;
  showArtwork?: boolean;
  showProvider?: boolean;
}) {
  const { t } = useTranslation();
  const page = itemRoute(result, capabilities);
  const artistPage = artistRoute(result, capabilities);
  const providerName =
    capabilities.providers.find((p) => p.id === result.provider)?.name ??
    result.provider;
  const parts = [result.artist, result.album].filter(Boolean);
  const title = page ? (
    <Link to={page} className="hover-supported:underline">
      {result.title}
    </Link>
  ) : (
    result.title
  );

  return (
    <li className="flex items-center gap-3 px-3 py-2">
      {rank !== undefined && (
        <span className="w-6 shrink-0 text-center text-sm tabular-nums text-muted-foreground">
          {rank ?? ""}
        </span>
      )}
      {showArtwork && <Artwork result={result} className="size-12" />}
      <div className="min-w-0 flex-1">
        <p className="truncate text-sm font-medium" title={result.title}>
          {title}
        </p>
        <p
          className="truncate text-xs text-muted-foreground"
          title={parts.join(" · ") || result.sourceUrl || undefined}
        >
          {artistPage && result.artist ? (
            <>
              <Link to={artistPage} className="hover-supported:underline">
                {result.artist}
              </Link>
              {result.album ? ` · ${result.album}` : ""}
            </>
          ) : (
            parts.join(" · ") || result.sourceUrl
          )}
        </p>
        <div className="mt-1 flex flex-wrap items-center gap-1.5">
          {showProvider && (
            <Badge variant="outline" className="px-1.5 py-0 text-[10px]">
              {providerName}
            </Badge>
          )}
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
      {preview && <PreviewButton song={preview} onPlay={onPreview} />}
      {canDownload(result, capabilities) && (
        <Button
          size="icon"
          variant="ghost"
          className="size-9 shrink-0 rounded-full"
          onClick={() => onDownload(result)}
          aria-label={t("companion.discover.download")}
          title={t("companion.discover.download")}
        >
          <Download className="size-4" />
        </Button>
      )}
      {page && !preview && (
        <ChevronRight className="size-4 shrink-0 text-muted-foreground" />
      )}
    </li>
  );
}

/** One result as a tile: shelves and grids. */
function ResultTile({
  result,
  capabilities,
  preview,
  onPreview,
  className,
}: {
  result: DiscoveryResult;
  capabilities: CompanionCapabilities;
  preview: ISong | undefined;
  onPreview: (song: ISong) => void;
  className?: string;
}) {
  const page = itemRoute(result, capabilities);
  const body = (
    <>
      <div className="relative">
        <Artwork result={result} className="aspect-square w-full" />
        {preview && (
          <PreviewButton
            song={preview}
            onPlay={onPreview}
            className="absolute bottom-2 right-2 bg-background/80 shadow backdrop-blur hover-supported:bg-background"
          />
        )}
      </div>
      <p
        className={cn(
          "mt-2 truncate text-sm font-medium",
          result.type === "artist" && "text-center",
        )}
        title={result.title}
      >
        {result.title}
      </p>
      {result.type !== "artist" && (
        <p className="truncate text-xs text-muted-foreground">
          {[result.artist, result.releaseDate?.slice(0, 4)]
            .filter(Boolean)
            .join(" · ")}
        </p>
      )}
    </>
  );
  return page ? (
    <Link
      to={page}
      className={cn(
        "block transition-transform active:scale-[0.97]",
        className,
      )}
    >
      {body}
    </Link>
  ) : (
    <div className={className}>{body}</div>
  );
}

/** A section in its layout, with its See all. */
export function SectionView({
  section,
  capabilities,
  onDownload,
  name,
  showTitle = true,
  showArtwork = true,
}: {
  section: Section;
  capabilities: CompanionCapabilities;
  onDownload: (result: DiscoveryResult) => void;
  /** The queue name of its previews; the section's title by default. */
  name?: string;
  showTitle?: boolean;
  /** Track lists of one album leave their covers out. */
  showArtwork?: boolean;
}) {
  const { t } = useTranslation();
  const { previews, play } = usePreviews(section.items, name ?? section.title);
  const tile = (result: DiscoveryResult, className?: string) => (
    <ResultTile
      key={resultKey(result)}
      result={result}
      capabilities={capabilities}
      preview={previews.get(resultKey(result))}
      onPreview={play}
      className={className}
    />
  );

  return (
    <section className="flex flex-col gap-2">
      {showTitle && (
        <div className="flex items-end justify-between gap-2">
          <div className="min-w-0">
            <h2 className="truncate text-lg font-semibold">{section.title}</h2>
            {section.subtitle && (
              <p className="truncate text-xs text-muted-foreground">
                {section.subtitle}
              </p>
            )}
          </div>
          {section.more && (
            <Link
              to={ROUTES.COMPANION.FEED.PAGE(section.more)}
              className="shrink-0 text-sm text-primary hover-supported:underline"
            >
              {t("companion.explore.seeAll")}
            </Link>
          )}
        </div>
      )}
      {section.layout === "shelf" ? (
        <div className="-mx-1 flex gap-3 overflow-x-auto px-1 pb-2">
          {section.items.map((result) => tile(result, "w-36 shrink-0"))}
        </div>
      ) : section.layout === "grid" ? (
        <div className="grid grid-cols-[repeat(auto-fill,minmax(9rem,1fr))] gap-3">
          {section.items.map((result) => tile(result))}
        </div>
      ) : (
        <ul className="flex flex-col divide-y rounded-lg border">
          {section.items.map((result, index) => (
            <ResultRow
              key={`${index}:${resultKey(result)}`}
              result={result}
              capabilities={capabilities}
              preview={previews.get(resultKey(result))}
              onPreview={play}
              onDownload={onDownload}
              rank={
                section.layout === "chart"
                  ? index + 1
                  : showArtwork
                    ? undefined
                    : result.trackNumber
              }
              showArtwork={showArtwork}
              showProvider={false}
            />
          ))}
        </ul>
      )}
    </section>
  );
}

export function ProviderErrors({
  errors,
  capabilities,
}: {
  errors: readonly { provider: string; message: string }[];
  capabilities: CompanionCapabilities;
}) {
  const { t } = useTranslation();
  return errors.map((error) => (
    <p
      key={error.provider}
      className="flex items-center gap-2 text-xs text-muted-foreground"
    >
      <AlertTriangle className="size-3.5 text-amber-500" />
      {t("companion.discover.providerError", {
        provider:
          capabilities.providers.find((p) => p.id === error.provider)?.name ??
          error.provider,
        message: error.message,
      })}
    </p>
  ));
}

/**
 * Explore with no search: Discovery Station, every provider's feeds as
 * sections, then their stations. Without any of them, the search hint.
 * Discovery Station (mixed here from the library) is offered only when no
 * provider lists stations of its own, which may include its own Discovery
 * Station.
 */
export function ExploreLanding({
  capabilities,
  onDownload,
}: {
  capabilities: CompanionCapabilities;
  onDownload: (result: DiscoveryResult) => void;
}) {
  const { t } = useTranslation();
  const has = (
    offers: (p: CompanionCapabilities["providers"][number]) => boolean,
  ) =>
    capabilities.providers.some(
      (provider) => provider.status !== "unavailable" && offers(provider),
    );
  const hasFeeds = has((p) => (p.feeds?.length ?? 0) > 0);
  const hasRecommend = has((p) => p.recommend === true);
  const hasStations = has((p) => p.stations === true);
  const explore = useCompanionExplore(hasFeeds);
  const stations = useCompanionStations(hasStations);
  const sections = explore.data?.sections ?? [];
  const stationItems = stations.data?.stations ?? [];
  const showDiscovery =
    hasRecommend &&
    (!hasStations ||
      ((stations.data !== undefined || stations.isError) &&
        stationItems.length === 0));
  const errors = [
    ...(explore.data?.providerErrors ?? []),
    ...(stations.data?.providerErrors ?? []),
  ];

  const nothing =
    !showDiscovery &&
    (!hasFeeds || (explore.data && sections.length === 0)) &&
    (!hasStations || (stations.data && stationItems.length === 0));
  if (nothing) {
    return (
      <>
        <ProviderErrors errors={errors} capabilities={capabilities} />
        <p className="py-16 text-center text-sm text-muted-foreground">
          {t("companion.discover.empty")}
        </p>
      </>
    );
  }
  return (
    <div className="flex flex-col gap-8">
      <ProviderErrors errors={errors} capabilities={capabilities} />
      {showDiscovery && <DiscoveryStationCard />}
      {explore.error ? (
        <p className="py-8 text-center text-sm text-destructive">
          {companionErrorMessage(explore.error, t)}
        </p>
      ) : hasFeeds && explore.isPending ? (
        <CompanionListSkeleton thumbnail="artwork" />
      ) : (
        sections.map((section) => (
          <SectionView
            key={`${section.provider}:${section.feed}:${section.id}`}
            section={section}
            capabilities={capabilities}
            onDownload={onDownload}
          />
        ))
      )}
      {stationItems.length > 0 && (
        <section className="flex flex-col gap-2">
          <h2 className="text-lg font-semibold">
            {t("companion.explore.stations")}
          </h2>
          <div className="-mx-1 flex gap-3 overflow-x-auto px-1 pb-2">
            {stationItems.map((station) => (
              <StationTile
                key={`${station.provider}:${station.externalId}`}
                station={station}
              />
            ))}
          </div>
        </section>
      )}
    </div>
  );
}

function stationError(error: unknown, t: TFunction) {
  if (error instanceof Error && error.message === "NOTHING_TO_PLAY") {
    toast.info(t("companion.explore.discoveryStation.nothing"));
    return;
  }
  toast.error(
    t("companion.explore.stationFailed", {
      message: companionErrorMessage(error, t),
    }),
  );
}

/** Starts Discovery Station from this device's library. */
function DiscoveryStationCard() {
  const { t } = useTranslation();
  const { name, starting } = useCompanionStation();
  const title = t("companion.explore.discoveryStation.title");
  const start = async () => {
    try {
      const { seeds, exclude } = await librarySeeds();
      if (seeds.artists.length === 0 && seeds.tracks.length === 0) {
        throw new Error("NOTHING_TO_PLAY");
      }
      await startCompanionStation({ seeds }, title, exclude);
    } catch (error) {
      stationError(error, t);
    }
  };
  return (
    <section className="flex flex-col gap-4 rounded-xl border bg-gradient-to-br from-primary/20 via-primary/5 to-transparent p-5 sm:flex-row sm:items-center">
      <div className="flex size-14 shrink-0 items-center justify-center rounded-full bg-primary text-primary-foreground">
        <RadioTower className="size-7" />
      </div>
      <div className="min-w-0 flex-1">
        <h2 className="text-lg font-semibold">{title}</h2>
        <p className="text-sm text-muted-foreground">
          {t("companion.explore.discoveryStation.description")}
        </p>
      </div>
      <Button onClick={start} disabled={starting} className="shrink-0">
        {starting ? (
          <Loader2 className="mr-2 size-4 animate-spin" />
        ) : (
          <Play className="mr-2 size-4 fill-current" />
        )}
        {name === title
          ? t("companion.explore.play")
          : t("companion.explore.discoveryStation.start")}
      </Button>
    </section>
  );
}

/** A provider station: plays when pressed. */
function StationTile({ station }: { station: DiscoveryResult }) {
  const { t } = useTranslation();
  const { starting } = useCompanionStation();
  const start = async () => {
    try {
      await startCompanionStation(
        {
          station: {
            provider: station.provider,
            externalId: station.externalId,
          },
        },
        station.title,
      );
    } catch (error) {
      stationError(error, t);
    }
  };
  return (
    <button
      type="button"
      disabled={starting}
      onClick={start}
      className="w-36 shrink-0 text-left transition-transform active:scale-[0.97] disabled:opacity-60"
    >
      <div className="relative">
        <Artwork result={station} className="aspect-square w-full" />
        <span className="absolute bottom-2 right-2 flex size-9 items-center justify-center rounded-full bg-background/80 shadow backdrop-blur">
          <Play className="size-4 fill-current" />
        </span>
      </div>
      <p className="mt-2 truncate text-sm font-medium" title={station.title}>
        {station.title}
      </p>
    </button>
  );
}
