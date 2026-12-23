import type { CompanionLookupKind } from "@aonsoku/core/companion-shared";
import { Download, Play } from "lucide-react";
import { useState } from "react";
import { useTranslation } from "react-i18next";
import { Link, useParams } from "react-router-dom";
import { AddToLibraryButton } from "@/app/components/companion/add-button";
import {
  artistRoute,
  canDownload,
  DownloadOptions,
  SectionView,
  usePreviews,
} from "@/app/components/companion/explore";
import { CompanionListSkeleton } from "@/app/components/companion/list-skeleton";
import { RunTriggerDialog } from "@/app/components/companion/run-trigger-dialog";
import { Badge } from "@/app/components/ui/badge";
import { Button } from "@/app/components/ui/button";
import { BackButton } from "@/app/pages/companion/feed";
import { CompanionShell } from "@/app/pages/companion/shell";
import { companionMediaUrl } from "@/companion/client";
import { companionErrorMessage } from "@/companion/errors";
import type { CompanionCapabilities, DiscoveryResult } from "@/companion/types";
import { cn } from "@/lib/utils";
import { useCanAcquire, useCompanionItem } from "@/queries/companion";

const KINDS: readonly string[] = ["album", "artist", "playlist"];

/** A provider's album, artist or playlist page. */
export default function CompanionItemPage() {
  return (
    <CompanionShell tab="discover">
      {(capabilities) => <Item capabilities={capabilities} />}
    </CompanionShell>
  );
}

function Item({ capabilities }: { capabilities: CompanionCapabilities }) {
  const { t } = useTranslation();
  const { provider = "", kind = "", externalId = "" } = useParams();
  const valid = KINDS.includes(kind);
  const page = useCompanionItem(
    provider,
    (valid ? kind : "album") as CompanionLookupKind,
    externalId,
  );
  const [download, setDownload] = useState<DiscoveryResult | null>(null);
  const canAcquire = useCanAcquire();
  const item = page.data?.item;
  // Play queues the first track list: an album's or playlist's tracks, an
  // artist's top songs.
  const tracks = page.data?.sections.find(
    (section) => section.layout === "list" || section.layout === "chart",
  );
  const { previews, play } = usePreviews(tracks?.items, item?.title ?? "");

  if (!valid || page.error) {
    return (
      <div className="flex flex-col gap-4">
        <BackButton />
        <p className="py-16 text-center text-sm text-destructive">
          {valid
            ? companionErrorMessage(page.error, t)
            : t("companion.explore.notFound")}
        </p>
      </div>
    );
  }
  if (!item || !page.data) {
    return (
      <div className="flex flex-col gap-4">
        <BackButton />
        <CompanionListSkeleton thumbnail="artwork" />
      </div>
    );
  }

  const artwork = item.artworkUrl ? companionMediaUrl(item.artworkUrl) : null;
  const artistPage = artistRoute(item, capabilities);
  const first = [...previews.values()][0];
  const meta = [
    item.releaseDate?.slice(0, 4),
    item.trackCount
      ? t("companion.explore.songs", { count: item.trackCount })
      : null,
  ].filter(Boolean);
  const singleList = page.data.sections.length === 1 && tracks !== undefined;

  return (
    <div className="flex flex-col gap-6">
      <BackButton />
      <header className="flex flex-col gap-4 sm:flex-row sm:items-end">
        <div
          className={cn(
            "size-40 shrink-0 overflow-hidden bg-muted shadow md:size-52",
            item.type === "artist" ? "rounded-full" : "rounded-lg",
          )}
        >
          {artwork && (
            <img src={artwork} alt="" className="size-full object-cover" />
          )}
        </div>
        <div className="flex min-w-0 flex-col gap-1.5">
          <p className="text-xs font-medium uppercase text-muted-foreground">
            {t(`companion.discover.type.${item.type}`)}
          </p>
          <h1 className="text-2xl font-bold md:text-3xl">{item.title}</h1>
          {item.artist &&
            (artistPage ? (
              <Link
                to={artistPage}
                className="w-fit text-primary hover-supported:underline"
              >
                {item.artist}
              </Link>
            ) : (
              <p className="text-muted-foreground">{item.artist}</p>
            ))}
          <div className="flex flex-wrap items-center gap-1.5 text-sm text-muted-foreground">
            {meta.join(" · ")}
            {item.qualityHint && (
              <Badge variant="secondary" className="px-1.5 py-0 text-[10px]">
                {item.qualityHint}
              </Badge>
            )}
          </div>
          {item.description && (
            <p className="line-clamp-3 max-w-2xl text-sm text-muted-foreground">
              {item.description}
            </p>
          )}
          <div className="mt-2 flex gap-2">
            {first && (
              <Button onClick={() => play(first)}>
                <Play className="mr-2 size-4 fill-current" />
                {t("companion.explore.play")}
              </Button>
            )}
            {canDownload(item, capabilities) && canAcquire && (
              <>
                <AddToLibraryButton item={item} labeled />
                <DownloadOptions onSelect={() => setDownload(item)} />
              </>
            )}
            {canDownload(item, capabilities) && !canAcquire && (
              <Button variant="outline" onClick={() => setDownload(item)}>
                <Download className="mr-2 size-4" />
                {t("companion.discover.download")}
              </Button>
            )}
          </div>
        </div>
      </header>
      {page.data.sections.map((section) => (
        <SectionView
          key={section.id}
          section={section}
          capabilities={capabilities}
          onDownload={setDownload}
          name={section === tracks ? item.title : section.title}
          showTitle={!singleList}
          showArtwork={item.type !== "album"}
        />
      ))}
      <RunTriggerDialog
        open={download !== null}
        onOpenChange={(open) => !open && setDownload(null)}
        discoveryResult={download}
      />
    </div>
  );
}
