import {
  companionPaths,
  companionPreviewCoverArtId,
} from "@aonsoku/core/companion-shared";
import type { TFunction } from "i18next";
import {
  AlertTriangle,
  CheckCircle2,
  ChevronRight,
  Download,
  EllipsisVertical,
  Pause,
  Play,
} from "lucide-react";
import { type ReactNode, useMemo } from "react";
import { useTranslation } from "react-i18next";
import { Link } from "react-router-dom";
import { toast } from "react-toastify";
import { AddToLibraryButton } from "@/app/components/companion/add-button";
import { CompanionListSkeleton } from "@/app/components/companion/list-skeleton";
import { SourceBadge } from "@/app/components/companion/preview-badge";
import { SourceSongList } from "@/app/components/companion/source-song-list";
import {
  shelfScrollerClassName,
  shelfTileClassName,
} from "@/app/components/home/shelf";
import { PreviewCard } from "@/app/components/preview-card/card";
import { Badge } from "@/app/components/ui/badge";
import { Button } from "@/app/components/ui/button";
import { CarouselButton } from "@/app/components/ui/carousel-button";
import {
  DropdownMenu,
  DropdownMenuContent,
  DropdownMenuItem,
  DropdownMenuTrigger,
} from "@/app/components/ui/dropdown-menu";
import { useHasHover } from "@/app/hooks/use-input-mode";
import { useScrollCarousel } from "@/app/hooks/use-scroll-carousel";
import { type SourceSong, useSourceSongs } from "@/app/hooks/use-source-songs";
import { companionMediaUrl } from "@/companion/client";
import { companionErrorMessage } from "@/companion/errors";
import {
  playCompanionPreviews,
  useCompanionPreviewPlaying,
} from "@/companion/preview-playback";
import {
  companionPreviewSong,
  isCompanionPreviewId,
} from "@/companion/preview-song";
import {
  artistRoute,
  canDownload,
  itemRoute,
  resultKey,
} from "@/companion/results";
import {
  startCompanionStation,
  useCompanionStation,
} from "@/companion/station-playback";
import type { CompanionCapabilities, DiscoveryResult } from "@/companion/types";
import { cn } from "@/lib/utils";
import {
  useCanAcquire,
  useCompanionExplore,
  useCompanionStations,
} from "@/queries/companion";
import { ROUTES } from "@/routes/routesList";
import type { ISong } from "@/types/responses/song";
import { convertSecondsToTime } from "@/utils/convertSecondsToTime";

/** A section of Explore, a feed or an item's page. */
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
    <div className={cn("relative shrink-0", className)}>
      <div className="size-full overflow-hidden rounded bg-muted shadow">
        {artwork && (
          <img
            src={artwork}
            alt=""
            loading="lazy"
            className="size-full object-cover"
          />
        )}
      </div>
      <SourceBadge provider={result.provider} />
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

/** The form behind Add to library, for another workflow or format. */
function DownloadOptions({ onSelect }: { onSelect: () => void }) {
  const { t } = useTranslation();
  return (
    <DropdownMenu>
      <DropdownMenuTrigger asChild>
        <Button
          size="icon"
          variant="ghost"
          className="-ml-2 size-9 shrink-0 rounded-full"
          aria-label={t("companion.add.more")}
          title={t("companion.add.more")}
        >
          <EllipsisVertical className="size-4" />
        </Button>
      </DropdownMenuTrigger>
      <DropdownMenuContent align="end">
        <DropdownMenuItem onSelect={onSelect}>
          <Download className="mr-2 size-4" />
          {t("companion.add.options")}
        </DropdownMenuItem>
      </DropdownMenuContent>
    </DropdownMenu>
  );
}

/** One result as a row, in lists that do not hold songs only. */
export function ResultRow({
  result,
  capabilities,
  preview,
  onPreview,
  onDownload,
  rank,
  showProvider = true,
}: {
  result: DiscoveryResult;
  capabilities: CompanionCapabilities;
  /** The queue song when the result previews at once. */
  preview: ISong | undefined;
  onPreview: (song: ISong) => void;
  onDownload: (result: DiscoveryResult) => void;
  /** A chart position in front of the row. */
  rank?: number;
  showProvider?: boolean;
}) {
  const { t } = useTranslation();
  const page = itemRoute(result, capabilities);
  const canAdd = useCanAcquire() && canDownload(result, capabilities);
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
          {rank}
        </span>
      )}
      <Artwork result={result} className="size-12" />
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
          {result.inLibrary && !canAdd && (
            <span className="flex items-center gap-1 text-[11px] text-emerald-600 dark:text-emerald-400">
              <CheckCircle2 className="size-3" />
              {t("companion.discover.inLibrary")}
            </span>
          )}
        </div>
      </div>
      {preview && <PreviewButton song={preview} onPlay={onPreview} />}
      {canAdd ? (
        <>
          <AddToLibraryButton item={result} />
          <DownloadOptions onSelect={() => onDownload(result)} />
        </>
      ) : (
        canDownload(result, capabilities) && (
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
        )
      )}
      {page && !preview && (
        <ChevronRight className="size-4 shrink-0 text-muted-foreground" />
      )}
    </li>
  );
}

/** One result as a library card: shelves and grids. */
function ResultTile({
  entry,
  capabilities,
  onPlay,
}: {
  entry: SourceSong;
  capabilities: CompanionCapabilities;
  onPlay: (entry: SourceSong) => void;
}) {
  const { t } = useTranslation();
  const { result, song, playable } = entry;
  const hasHover = useHasHover();
  const page = itemRoute(result, capabilities) ?? undefined;
  const artistPage = artistRoute(result, capabilities) ?? undefined;
  const play = playable ? () => onPlay(entry) : undefined;
  const year = result.releaseDate?.slice(0, 4);
  return (
    // A song has no page of its own, so its card plays it.
    <PreviewCard.Root onClick={page ? undefined : play}>
      <div className="relative">
        <PreviewCard.ImageWrapper link={page}>
          <PreviewCard.Image
            coverArtId={song.coverArt || undefined}
            coverArtType={
              result.type === "artist"
                ? "artist"
                : result.type === "track"
                  ? "song"
                  : "album"
            }
            alt={result.title}
          />
          {play && hasHover && <PreviewCard.PlayButton onClick={play} />}
        </PreviewCard.ImageWrapper>
        {isCompanionPreviewId(song.id) && (
          <SourceBadge provider={result.provider} />
        )}
      </div>
      <PreviewCard.InfoWrapper>
        <PreviewCard.Title link={page}>{result.title}</PreviewCard.Title>
        {result.type !== "artist" && (
          <div className="flex items-center gap-1">
            {(result.artist || year) && (
              <div className="min-w-0">
                <PreviewCard.Subtitle
                  link={result.artist ? artistPage : undefined}
                >
                  {result.artist ?? year}
                </PreviewCard.Subtitle>
              </div>
            )}
            {result.inLibrary && (
              <CheckCircle2
                role="img"
                aria-label={t("companion.discover.inLibrary")}
                className="-mt-1 size-3 shrink-0 text-emerald-600 dark:text-emerald-400"
              />
            )}
          </div>
        )}
      </PreviewCard.InfoWrapper>
    </PreviewCard.Root>
  );
}

const headingClassName =
  "scroll-m-20 text-lg sm:text-2xl font-semibold tracking-tight";

export function SeeAllLink({
  more,
  className,
}: {
  more: NonNullable<Section["more"]>;
  className?: string;
}) {
  const { t } = useTranslation();
  return (
    <Link to={ROUTES.COMPANION.FEED.PAGE(more)} className={className}>
      <p className="leading-7 text-sm truncate hover-supported:underline text-muted-foreground hover-supported:text-primary">
        {t("companion.explore.seeAll")}
      </p>
    </Link>
  );
}

export function SectionHeading({
  title,
  subtitle,
  more,
  children,
}: {
  title: string;
  subtitle?: string | null;
  more?: Section["more"];
  children?: ReactNode;
}) {
  return (
    <div className="mb-4 flex justify-between items-center gap-4">
      <div className="min-w-0">
        <h3 className={cn(headingClassName, "truncate")}>{title}</h3>
        {subtitle && (
          <p className="truncate text-xs text-muted-foreground">{subtitle}</p>
        )}
      </div>
      <div className="flex shrink-0 items-center gap-4">
        {more && <SeeAllLink more={more} />}
        {children}
      </div>
    </div>
  );
}

/** A sideways row of cards, as on Home and the library's pages. */
function Shelf({
  title,
  subtitle,
  more,
  children,
}: {
  title: string;
  subtitle?: string | null;
  more?: Section["more"];
  children: ReactNode;
}) {
  const { canScrollPrev, canScrollNext, handleScroll, scrollCarouselProps } =
    useScrollCarousel(title);
  return (
    <section className="w-full">
      <SectionHeading title={title} subtitle={subtitle} more={more}>
        <div className="hidden sm:flex gap-2">
          <CarouselButton
            direction="prev"
            disabled={!canScrollPrev}
            onClick={() => handleScroll("prev")}
          />
          <CarouselButton
            direction="next"
            disabled={!canScrollNext}
            onClick={() => handleScroll("next")}
          />
        </div>
      </SectionHeading>
      <div {...scrollCarouselProps} className={shelfScrollerClassName}>
        {children}
      </div>
    </section>
  );
}

const onlySongs = (items: readonly DiscoveryResult[]) =>
  items.length > 0 && items.every((item) => item.type === "track");

/**
 * Results as rows: songs in the library's song table, anything else as
 * `ResultRow`s.
 */
export function ResultList({
  results,
  capabilities,
  onDownload,
  name,
  ranked = false,
  showProvider = false,
}: {
  results: readonly DiscoveryResult[];
  capabilities: CompanionCapabilities;
  onDownload: (result: DiscoveryResult) => void;
  /** The queue name of what it plays. */
  name: string;
  ranked?: boolean;
  showProvider?: boolean;
}) {
  const list = useSourceSongs(results, name);
  if (onlySongs(results)) {
    return (
      <SourceSongList
        list={list}
        capabilities={capabilities}
        onDownload={onDownload}
        numbers={ranked ? "rank" : "none"}
      />
    );
  }
  return (
    <ul className="flex flex-col divide-y rounded-lg border">
      {list.entries.map((entry, index) => (
        <ResultRow
          key={`${index}:${resultKey(entry.result)}`}
          result={entry.result}
          capabilities={capabilities}
          preview={entry.playable ? entry.song : undefined}
          onPreview={() => list.play(entry)}
          onDownload={onDownload}
          rank={ranked ? index + 1 : undefined}
          showProvider={showProvider}
        />
      ))}
    </ul>
  );
}

/** A section in its layout, with its See all. */
export function SectionView({
  section,
  capabilities,
  onDownload,
  showTitle = true,
}: {
  section: Section;
  capabilities: CompanionCapabilities;
  onDownload: (result: DiscoveryResult) => void;
  showTitle?: boolean;
}) {
  const { title, subtitle, more } = section;
  if (section.layout === "shelf" || section.layout === "grid") {
    return <CardSection section={section} capabilities={capabilities} />;
  }
  return (
    <section className="w-full">
      {showTitle && (
        <SectionHeading title={title} subtitle={subtitle} more={more} />
      )}
      <ResultList
        results={section.items}
        capabilities={capabilities}
        onDownload={onDownload}
        name={title}
        ranked={section.layout === "chart"}
      />
    </section>
  );
}

function CardSection({
  section,
  capabilities,
}: {
  section: Section;
  capabilities: CompanionCapabilities;
}) {
  const { title, subtitle, more, layout, items } = section;
  const { entries, play } = useSourceSongs(items, title);
  const cards = entries.map((entry, index) => (
    <div
      key={`${index}:${resultKey(entry.result)}`}
      className={layout === "shelf" ? shelfTileClassName : undefined}
    >
      <ResultTile entry={entry} capabilities={capabilities} onPlay={play} />
    </div>
  ));
  if (layout === "shelf") {
    return (
      <Shelf title={title} subtitle={subtitle} more={more}>
        {cards}
      </Shelf>
    );
  }
  return (
    <section className="w-full">
      <SectionHeading title={title} subtitle={subtitle} more={more} />
      <div className="grid grid-cols-[repeat(auto-fill,minmax(10rem,1fr))] gap-3">
        {cards}
      </div>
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
 * Explore with no search: every provider's feeds as sections, then their
 * stations. Without any of them, the search hint.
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
  const hasStations = has((p) => p.stations === true);
  const explore = useCompanionExplore(hasFeeds);
  const stations = useCompanionStations(hasStations);
  const sections = explore.data?.sections ?? [];
  const stationItems = stations.data?.stations ?? [];
  const errors = [
    ...(explore.data?.providerErrors ?? []),
    ...(stations.data?.providerErrors ?? []),
  ];

  const nothing =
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
        <Shelf title={t("companion.explore.stations")}>
          {stationItems.map((station) => (
            <StationTile key={resultKey(station)} station={station} />
          ))}
        </Shelf>
      )}
    </div>
  );
}

function stationError(error: unknown, t: TFunction) {
  if (error instanceof Error && error.message === "NOTHING_TO_PLAY") {
    toast.info(t("companion.explore.stationEmpty"));
    return;
  }
  toast.error(
    t("companion.explore.stationFailed", {
      message: companionErrorMessage(error, t),
    }),
  );
}

/** A provider station: plays when pressed. */
function StationTile({ station }: { station: DiscoveryResult }) {
  const { t } = useTranslation();
  const { starting } = useCompanionStation();
  const start = async () => {
    try {
      await startCompanionStation(
        { provider: station.provider, externalId: station.externalId },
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
      className={cn(
        shelfTileClassName,
        "group/station text-left pressable disabled:opacity-60",
      )}
    >
      <div className="relative">
        <PreviewCard.ImageWrapper>
          <PreviewCard.Image
            coverArtId={
              companionPreviewCoverArtId(station.artworkUrl) ?? undefined
            }
            coverArtType="album"
            alt={station.title}
          />
        </PreviewCard.ImageWrapper>
        <span className="absolute inset-0 z-10 flex items-center justify-center rounded bg-black/50 opacity-0 transition-opacity group-hover-supported/station:opacity-100">
          <Play className="fill-white text-white" />
        </span>
        <SourceBadge provider={station.provider} />
      </div>
      <PreviewCard.Title>{station.title}</PreviewCard.Title>
    </button>
  );
}
