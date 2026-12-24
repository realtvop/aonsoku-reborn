import {
  type CompanionMergedAlbum,
  companionPreviewCoverArtId,
} from "@aonsoku/core/companion-shared";
import { useTranslation } from "react-i18next";
import { AddToLibraryButton } from "@/app/components/companion/add-button";
import { Shelf } from "@/app/components/companion/explore";
import { SourceBadge } from "@/app/components/companion/preview-badge";
import { shelfTileClassName } from "@/app/components/home/shelf";
import { PreviewCard } from "@/app/components/preview-card/card";
import { useHasHover } from "@/app/hooks/use-input-mode";
import { canDownload, itemRoute } from "@/companion/results";
import type { CompanionCapabilities, DiscoveryResult } from "@/companion/types";
import { useCompanionCapabilities } from "@/queries/companion";
import { ROUTES } from "@/routes/routesList";
import { subsonic } from "@/service/subsonic";
import { usePlayerActions } from "@/store/player.store";
import type { Albums } from "@/types/responses/album";

/**
 * An artist's albums from the library and a source, each once. The
 * library's keep their own look; the source's carry its icon and a plus.
 */
export function LibraryAlbumShelf({
  title,
  albums,
}: {
  title: string;
  albums: readonly CompanionMergedAlbum<Albums>[];
}) {
  const { data: capabilities } = useCompanionCapabilities();
  if (!capabilities || albums.length === 0) return null;
  return (
    <div className="mt-8">
      <Shelf title={title}>
        {albums.map(({ album, result }) => (
          <div
            key={album?.id ?? result?.externalId}
            className={shelfTileClassName}
          >
            {album ? (
              <OwnAlbum album={album} result={result} />
            ) : (
              result && (
                <SourceAlbum result={result} capabilities={capabilities} />
              )
            )}
          </div>
        ))}
      </Shelf>
    </div>
  );
}

function OwnAlbum({
  album,
  result,
}: {
  album: Albums;
  result: DiscoveryResult | null;
}) {
  const { t } = useTranslation();
  const hasHover = useHasHover();
  const { setSongList } = usePlayerActions();
  const page = ROUTES.ALBUM.PAGE(album.id);
  const total = result?.trackCount ?? 0;
  const isPart = album.songCount < total;

  async function play() {
    const full = await subsonic.albums.getOne(album.id);
    if (full) {
      setSongList(full.song, 0, false, { albumId: album.id }, album.name);
    }
  }

  return (
    <PreviewCard.Root>
      <PreviewCard.ImageWrapper link={page}>
        <PreviewCard.Image
          coverArtId={album.coverArt}
          coverArtType="album"
          alt={album.name}
        />
        {hasHover && <PreviewCard.PlayButton onClick={play} />}
      </PreviewCard.ImageWrapper>
      <PreviewCard.InfoWrapper>
        <PreviewCard.Title link={page}>{album.name}</PreviewCard.Title>
        <PreviewCard.Subtitle enableLink={false}>
          {[
            album.year || null,
            isPart &&
              t("companion.library.owned", { owned: album.songCount, total }),
          ]
            .filter(Boolean)
            .join(" · ") || album.artist}
        </PreviewCard.Subtitle>
      </PreviewCard.InfoWrapper>
    </PreviewCard.Root>
  );
}

function SourceAlbum({
  result,
  capabilities,
}: {
  result: DiscoveryResult;
  capabilities: CompanionCapabilities;
}) {
  const page = itemRoute(result, capabilities) ?? undefined;
  return (
    <PreviewCard.Root>
      <div className="relative">
        <PreviewCard.ImageWrapper link={page}>
          <PreviewCard.Image
            coverArtId={
              companionPreviewCoverArtId(result.artworkUrl) ?? undefined
            }
            coverArtType="album"
            alt={result.title}
          />
        </PreviewCard.ImageWrapper>
        <SourceBadge provider={result.provider} />
      </div>
      <div className="flex items-start gap-1">
        <div className="min-w-0 flex-1">
          <PreviewCard.InfoWrapper>
            <PreviewCard.Title link={page}>{result.title}</PreviewCard.Title>
            <PreviewCard.Subtitle enableLink={false}>
              {result.releaseDate?.slice(0, 4) ?? result.artist}
            </PreviewCard.Subtitle>
          </PreviewCard.InfoWrapper>
        </div>
        {canDownload(result, capabilities) && (
          <AddToLibraryButton item={result} className="-mr-2 mt-0.5" />
        )}
      </div>
    </PreviewCard.Root>
  );
}
