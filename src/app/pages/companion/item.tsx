import type { CompanionLookupKind } from "@aonsoku/core/companion-shared";
import { companionPreviewCoverArtId } from "@aonsoku/core/companion-shared";

import { useEffect, useState } from "react";
import { useTranslation } from "react-i18next";
import { useNavigate, useParams } from "react-router-dom";
import { Actions } from "@/app/components/actions";
import ImageHeader from "@/app/components/album/image-header";
import {
  AddOptionsMenuItem,
  AddToLibraryButton,
} from "@/app/components/companion/add-button";
import {
  SectionHeading,
  SectionView,
  SeeAllLink,
} from "@/app/components/companion/explore";
import { SourceBadge } from "@/app/components/companion/preview-badge";
import { RunTriggerDialog } from "@/app/components/companion/run-trigger-dialog";
import { SourceSongList } from "@/app/components/companion/source-song-list";
import {
  OpenSourceMenuItem,
  sourcePage,
} from "@/app/components/companion/source-track";
import { AlbumFallback } from "@/app/components/fallbacks/album-fallbacks";
import { PlaylistFallback } from "@/app/components/fallbacks/playlist-fallbacks";
import { MobilePageHeader } from "@/app/components/header/mobile-page-header";
import type { BadgesData } from "@/app/components/header-info";
import ListWrapper from "@/app/components/list-wrapper";
import {
  Collapsible,
  CollapsibleContent,
} from "@/app/components/ui/collapsible";
import { useGetAlbum } from "@/app/hooks/use-album";
import { useGetArtist } from "@/app/hooks/use-artist";
import { type SourceSongs, useSourceSongs } from "@/app/hooks/use-source-songs";
import { useKeepAliveActive } from "@/app/layout/keep-alive-outlet";
import { useCompanionGate } from "@/app/pages/companion/gate";
import { CompanionSubPage } from "@/app/pages/companion/shell";
import { companionErrorMessage } from "@/companion/errors";
import { artistRoute, canDownload } from "@/companion/results";
import type { CompanionCapabilities, DiscoveryResult } from "@/companion/types";
import { useCompanionItem } from "@/queries/companion";
import { ROUTES } from "@/routes/routesList";
import { useAppPages } from "@/store/app.store";
import { useCompanionStore } from "@/store/companion.store";
import { convertSecondsToHumanRead } from "@/utils/convertSecondsToTime";

const KINDS: readonly string[] = ["album", "artist", "playlist"];

const HEADLINES: Record<string, string> = {
  album: "album.headline",
  artist: "artist.headline",
  playlist: "playlist.headline",
};

/**
 * A source's album, artist or playlist: the library's detail page, with the
 * source's icon on the cover and Add to library beside Play.
 */
export default function CompanionItemPage() {
  const { t } = useTranslation();
  const { capabilities, notice } = useCompanionGate("discover");
  const { provider = "", kind = "", externalId = "" } = useParams();
  if (!capabilities || !KINDS.includes(kind)) {
    return (
      <CompanionSubPage title="">
        {capabilities ? (
          <Message text={t("companion.explore.notFound")} />
        ) : (
          notice
        )}
      </CompanionSubPage>
    );
  }
  return (
    // The outlet keeps one page for the route; each item starts afresh.
    <Item
      key={JSON.stringify([provider, kind, externalId])}
      provider={provider}
      kind={kind as CompanionLookupKind}
      externalId={externalId}
      capabilities={capabilities}
    />
  );
}

function Message({ text }: { text: string }) {
  return (
    <p className="py-16 text-center text-sm text-muted-foreground">{text}</p>
  );
}

/**
 * Leaves for the library's own page of an artist or album it has, which
 * shows all of this one. True until it is known whether this device's
 * library has it, as the server's Navidrome may be another one.
 */
function useLibraryPage(item: DiscoveryResult | undefined) {
  const navigate = useNavigate();
  const isActive = useKeepAliveActive();
  const completes = useCompanionStore((state) => state.completesLibrary);
  const id = completes ? (item?.libraryId ?? "") : "";
  const artist = useGetArtist(item?.type === "artist" ? id : "");
  const album = useGetAlbum(item?.type === "album" ? id : "");
  const route = artist.data
    ? ROUTES.ARTIST.PAGE(id)
    : album.data
      ? ROUTES.ALBUM.PAGE(id)
      : null;

  // Each time it is opened: the outlet keeps the page that left.
  useEffect(() => {
    if (isActive && route) navigate(route, { replace: true });
  }, [isActive, route, navigate]);

  return route !== null || artist.isLoading || album.isLoading;
}

function Item({
  provider,
  kind,
  externalId,
  capabilities,
}: {
  provider: string;
  kind: CompanionLookupKind;
  externalId: string;
  capabilities: CompanionCapabilities;
}) {
  const { t } = useTranslation();
  const page = useCompanionItem(provider, kind, externalId);
  const [download, setDownload] = useState<DiscoveryResult | null>(null);
  const [accentColor, setAccentColor] = useState("");
  const item = page.data?.item;
  const sections = page.data?.sections ?? [];
  // The page's own songs: an album's or playlist's tracks, an artist's top
  // songs. Play and Shuffle play them.
  const tracks = sections.find(
    ({ layout, items }) =>
      (layout === "list" || layout === "chart") &&
      items.every(({ type }) => type === "track"),
  );
  const list = useSourceSongs(
    tracks?.items,
    item?.title ?? "",
    kind === "album" ? item : undefined,
  );

  const isLeaving = useLibraryPage(item);

  if (page.error) {
    return (
      <CompanionSubPage title="">
        <Message text={companionErrorMessage(page.error, t)} />
      </CompanionSubPage>
    );
  }
  if (!item || isLeaving) {
    return kind === "playlist" ? <PlaylistFallback /> : <AlbumFallback />;
  }

  const isArtist = kind === "artist";
  const songCount =
    item.trackCount ?? (tracks && !tracks.more ? tracks.items.length : null);
  const durations = tracks?.items.map(({ durationSec }) => durationSec) ?? [];
  // Only a whole list with every length known has a length of its own.
  const duration =
    tracks && !tracks.more && durations.every((seconds) => seconds)
      ? durations.reduce<number>((sum, seconds) => sum + (seconds ?? 0), 0)
      : 0;
  const badges: BadgesData = isArtist
    ? []
    : [{ content: item.releaseDate?.slice(0, 4) ?? null, type: "text" }];
  const secondaryBadges: BadgesData = isArtist
    ? []
    : [
        {
          content: songCount
            ? t("playlist.songCount", { count: songCount })
            : null,
          type: "text",
        },
        {
          content: duration
            ? t("playlist.duration", {
                duration: convertSecondsToHumanRead(duration),
              })
            : null,
          type: "text",
        },
        { content: item.qualityHint, type: "text" },
      ];

  return (
    <div className="w-full">
      <MobilePageHeader
        variant="sub"
        title={item.title}
        accentColor={accentColor}
        showSpacer={false}
      />
      <ImageHeader
        type={t(HEADLINES[kind])}
        title={item.title}
        subtitle={isArtist ? undefined : (item.artist ?? undefined)}
        artistLink={artistRoute(item, capabilities)}
        coverArtId={companionPreviewCoverArtId(item.artworkUrl) ?? undefined}
        coverArtType={isArtist ? "artist" : "album"}
        coverArtSize="700"
        coverArtAlt={item.title}
        coverBadge={<SourceBadge provider={provider} />}
        badges={badges}
        secondaryBadges={secondaryBadges}
        onColorExtracted={setAccentColor}
      />

      <ListWrapper>
        <ItemActions
          item={item}
          list={list}
          capabilities={capabilities}
          onDownload={setDownload}
        />
        {!isArtist && <About item={item} />}

        <div className="flex flex-col gap-8">
          {sections.map((section) =>
            section === tracks ? (
              <section key={section.id}>
                {isArtist && (
                  <SectionHeading
                    title={section.title}
                    subtitle={section.subtitle}
                    more={section.more}
                  />
                )}
                <SourceSongList
                  list={list}
                  capabilities={capabilities}
                  onDownload={setDownload}
                  numbers={
                    kind === "album"
                      ? "track"
                      : isArtist || section.layout === "chart"
                        ? "rank"
                        : "none"
                  }
                  showAlbum={kind !== "album"}
                />
                {!isArtist && section.more && (
                  <SeeAllLink
                    more={section.more}
                    className="mt-4 flex justify-center"
                  />
                )}
              </section>
            ) : (
              <SectionView
                key={section.id}
                section={section}
                capabilities={capabilities}
                onDownload={setDownload}
              />
            ),
          )}
          {isArtist && <About item={item} />}
        </div>
      </ListWrapper>

      <RunTriggerDialog
        open={download !== null}
        onOpenChange={(open) => !open && setDownload(null)}
        discoveryResult={download}
      />
    </div>
  );
}

/** The library's button row, with Add to library where it can add. */
function ItemActions({
  item,
  list,
  capabilities,
  onDownload,
}: {
  item: DiscoveryResult;
  list: SourceSongs;
  capabilities: CompanionCapabilities;
  onDownload: (item: DiscoveryResult) => void;
}) {
  const { t } = useTranslation();
  const { showInfoPanel, toggleShowInfoPanel } = useAppPages();
  const downloads = canDownload(item, capabilities);
  const url = sourcePage(item);
  const providerName =
    capabilities.providers.find(({ id }) => id === item.provider)?.name ??
    item.provider;
  const name = item.title;

  return (
    <Actions.Container>
      {list.playableCount > 1 && (
        <Actions.Button
          tooltip={t("playlist.buttons.shuffle", { name })}
          onClick={list.shuffle}
        >
          <Actions.ShuffleIcon />
        </Actions.Button>
      )}
      {list.playableCount > 0 && (
        <Actions.Button
          tooltip={t("playlist.buttons.play", { name })}
          buttonStyle="primary"
          className="md:order-first"
          onClick={() => list.play()}
        >
          <Actions.PlayIcon />
        </Actions.Button>
      )}
      {downloads && (
        <AddToLibraryButton
          item={item}
          labeled
          className="mx-2 h-11 rounded-full px-5"
        />
      )}
      {item.description && (
        <Actions.Button
          tooltip={t(
            showInfoPanel ? "generic.hideDetails" : "generic.showDetails",
          )}
          className="hidden md:inline-flex"
          onClick={toggleShowInfoPanel}
        >
          <Actions.InfoIcon />
        </Actions.Button>
      )}
      {(downloads || url) && (
        <Actions.Dropdown
          tooltip={t("playlist.buttons.options", { name })}
          options={
            <>
              {downloads && (
                <AddOptionsMenuItem onSelect={() => onDownload(item)} />
              )}
              {url && <OpenSourceMenuItem url={url} name={providerName} />}
            </>
          }
        />
      )}
    </Actions.Container>
  );
}

/**
 * The source's own words about it, shown and hidden with the library's
 * details. Plain text: a plugin's text never becomes markup.
 */
function About({ item }: { item: DiscoveryResult }) {
  const { t } = useTranslation();
  const { showInfoPanel } = useAppPages();
  if (!item.description) return null;
  return (
    <Collapsible open={showInfoPanel}>
      <CollapsibleContent>
        <div className="mb-6 rounded-lg border bg-background-foreground p-5 text-sm">
          <h3 className="mb-2 text-2xl font-semibold tracking-tight">
            {t("album.info.about", { name: item.title })}
          </h3>
          <p className="whitespace-pre-line leading-6 text-muted-foreground">
            {item.description}
          </p>
        </div>
      </CollapsibleContent>
    </Collapsible>
  );
}
