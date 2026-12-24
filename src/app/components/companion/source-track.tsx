import {
  companionPreviewProvider,
  companionPreviewWebPage,
} from "@aonsoku/core/companion-shared";
import { ExternalLink } from "lucide-react";
import { createContext, Fragment, type ReactNode, useContext } from "react";
import { useTranslation } from "react-i18next";
import { useNavigate } from "react-router-dom";
import {
  AddOptionsMenuItem,
  AddToLibraryButton,
  AddToLibraryMenuItem,
} from "@/app/components/companion/add-button";
import { OptionsButtons } from "@/app/components/options/buttons";
import { MenuItemFactory } from "@/app/components/options/menu-item-factory";
import { TableActionButton } from "@/app/components/table/action-button";
import { ContextMenuSeparator } from "@/app/components/ui/context-menu";
import { useHasHover } from "@/app/hooks/use-input-mode";
import { previewAddItem } from "@/companion/acquisitions";
import { queueCompanionPreview } from "@/companion/preview-playback";
import { canDownload } from "@/companion/results";
import type { CompanionCapabilities, DiscoveryResult } from "@/companion/types";
import { useCompanionCapabilities } from "@/queries/companion";
import { ROUTES } from "@/routes/routesList";
import { usePlayerStore } from "@/store/player.store";
import type { ISong } from "@/types/responses/song";

/**
 * What the library's song rows show for a song that is not in the library:
 * its menu, and Add to library in the place of the heart. A list of a
 * source's songs says through `SourceTracksContext` which results its rows
 * are, which adds what the song alone does not know (its download form).
 */
interface SourceTracks {
  find: (songId: string) => DiscoveryResult | undefined;
  capabilities: CompanionCapabilities;
  onDownload: (result: DiscoveryResult) => void;
}

export const SourceTracksContext = createContext<SourceTracks | null>(null);

function useSourceTrack(song: ISong) {
  const list = useContext(SourceTracksContext);
  const result = list?.find(song.id);
  const downloads = !list || !result || canDownload(result, list.capabilities);
  return {
    result,
    /** What Add to library adds; null when nothing can add it. */
    addItem: downloads ? (result ?? previewAddItem(song)) : null,
    /** Opens the download form; null when there is none. */
    download:
      list && result && downloads ? () => list.onDownload(result) : null,
  };
}

/** A source's web page, when the result gives a real one. */
export function sourcePage(result: DiscoveryResult | undefined) {
  return result?.sourceUrl && /^https?:\/\//i.test(result.sourceUrl)
    ? result.sourceUrl
    : null;
}

export function useProviderName(provider: string | undefined) {
  const { data } = useCompanionCapabilities();
  return (
    data?.providers.find(({ id }) => id === provider)?.name ?? provider ?? ""
  );
}

/** "Open in <source>", for a page or song of a source. */
export function OpenSourceMenuItem({
  url,
  name,
  variant = "dropdown",
}: {
  url: string;
  name: string;
  variant?: "context" | "dropdown";
}) {
  const { t } = useTranslation();
  return (
    <MenuItemFactory
      variant={variant}
      icon={<ExternalLink className="mr-2 size-4" />}
      label={t("companion.explore.openIn", { name })}
      onClick={(event) => {
        event.stopPropagation();
        window.open(url, "_blank", "noopener,noreferrer");
      }}
    />
  );
}

/** Whether a song that is not in the library has any `SourceLinkMenuItems`. */
export const hasSourceLinks = (song: ISong) =>
  Boolean(song.albumId || song.artistId || companionPreviewWebPage(song.id));

/** To the source's pages of a song: its artist, its album and the web page. */
export function SourceLinkMenuItems({
  song,
  variant = "dropdown",
}: {
  song: ISong;
  variant?: "context" | "dropdown";
}) {
  const navigate = useNavigate();
  const name = useProviderName(companionPreviewProvider(song.id) ?? undefined);
  const { artistId, albumId } = song;
  const url = companionPreviewWebPage(song.id);
  return (
    <>
      {artistId && (
        <OptionsButtons.GotoArtist
          variant={variant}
          onClick={(event) => {
            event.stopPropagation();
            navigate(ROUTES.ARTIST.PAGE(artistId));
          }}
        />
      )}
      {albumId && (
        <OptionsButtons.GotoAlbum
          variant={variant}
          onClick={(event) => {
            event.stopPropagation();
            navigate(ROUTES.ALBUM.PAGE(albumId));
          }}
        />
      )}
      {url && <OpenSourceMenuItem variant={variant} url={url} name={name} />}
    </>
  );
}

/** The menu of a song that is not in the library. */
export function SourceSongMenuOptions({
  variant,
  song,
}: {
  variant: "context" | "dropdown";
  song: ISong;
}) {
  const { result, addItem, download } = useSourceTrack(song);
  const isUserQueueEmpty = usePlayerStore(
    (state) => state.songlist.userQueue.songs.length === 0,
  );

  const groups: ReactNode[] = [];
  if (!result || result.supportsInstantPreview) {
    groups.push(
      <>
        <OptionsButtons.PlayNext
          variant={variant}
          onClick={(event) => {
            event.stopPropagation();
            queueCompanionPreview(song, "next");
          }}
        />
        <OptionsButtons.PlayLast
          variant={variant}
          disabled={isUserQueueEmpty}
          onClick={(event) => {
            event.stopPropagation();
            queueCompanionPreview(song, "last");
          }}
        />
      </>,
    );
  }
  if (addItem) {
    groups.push(
      <>
        <AddToLibraryMenuItem item={addItem} variant={variant} />
        {download && (
          <AddOptionsMenuItem variant={variant} onSelect={download} />
        )}
      </>,
    );
  }
  if (hasSourceLinks(song)) {
    groups.push(<SourceLinkMenuItems song={song} variant={variant} />);
  }

  return groups.map((group, index) => (
    <Fragment key={index}>
      {index > 0 && <ContextMenuSeparator />}
      {group}
    </Fragment>
  ));
}

/** Add to library in a song row, in the place of its heart. */
export function SourceSongAddButton({
  song,
  className,
}: {
  song: ISong;
  className?: string;
}) {
  const { addItem } = useSourceTrack(song);
  if (!addItem) return null;
  return <AddToLibraryButton item={addItem} className={className} />;
}

/** The last cell of the song table, for a song that is not in the library. */
export function SourceSongTableActions({ song }: { song: ISong }) {
  const hasHover = useHasHover();
  return (
    <>
      <TableActionButton
        optionsMenuItems={
          <SourceSongMenuOptions variant="dropdown" song={song} />
        }
      />
      {hasHover && <SourceSongAddButton song={song} className="size-8" />}
    </>
  );
}
