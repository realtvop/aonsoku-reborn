import { Download, ExternalLink, Heart } from "lucide-react";
import { createContext, Fragment, type ReactNode, useContext } from "react";
import { useTranslation } from "react-i18next";
import { useNavigate } from "react-router-dom";
import {
  AddPreviewMenuItems,
  AddToLibraryButton,
  AddToLibraryMenuItem,
  previewAddItem,
} from "@/app/components/companion/add-button";
import { OptionsButtons } from "@/app/components/options/buttons";
import { MenuItemFactory } from "@/app/components/options/menu-item-factory";
import { TableActionButton } from "@/app/components/table/action-button";
import { Button } from "@/app/components/ui/button";
import { ContextMenuSeparator } from "@/app/components/ui/context-menu";
import { useCanHeart } from "@/app/hooks/use-can-heart";
import { useHasHover } from "@/app/hooks/use-input-mode";
import { toggleCompanionHeart, useCompanionHeart } from "@/companion/hearts";
import { queueCompanionPreview } from "@/companion/preview-playback";
import { artistRoute, canDownload } from "@/companion/results";
import type { CompanionCapabilities, DiscoveryResult } from "@/companion/types";
import { cn } from "@/lib/utils";
import { useCanAcquire } from "@/queries/companion";
import { usePlayerStore } from "@/store/player.store";
import type { ISong } from "@/types/responses/song";

/**
 * What the library's song rows show for a song that is not in the library:
 * its menu, Add to library and its heart. A list of a source's songs says
 * through `SourceTracksContext` which results its rows are, which adds what
 * the song alone does not know (its artist page and download form).
 */
interface SourceTracks {
  find: (songId: string) => DiscoveryResult | undefined;
  capabilities: CompanionCapabilities;
  onDownload: (result: DiscoveryResult) => void;
}

export const SourceTracksContext = createContext<SourceTracks | null>(null);

function useSourceTrack(song: ISong) {
  const list = useContext(SourceTracksContext);
  const canAcquire = useCanAcquire();
  const result = list?.find(song.id);
  const downloads = !list || !result || canDownload(result, list.capabilities);
  return {
    result,
    artistPage: list && result ? artistRoute(result, list.capabilities) : null,
    /** What Add to library adds; null when it cannot. */
    addItem: canAcquire && downloads ? (result ?? previewAddItem(song)) : null,
    /** Opens the download form; null when there is none. */
    download:
      list && result && downloads ? () => list.onDownload(result) : null,
    canAcquire,
  };
}

/** A source's web page, when the result gives a real one. */
export function sourcePage(result: DiscoveryResult | undefined) {
  return result?.sourceUrl && /^https?:\/\//i.test(result.sourceUrl)
    ? result.sourceUrl
    : null;
}

export function useProviderName(provider: string | undefined) {
  const list = useContext(SourceTracksContext);
  return (
    list?.capabilities.providers.find(({ id }) => id === provider)?.name ??
    provider ??
    ""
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

export function DownloadOptionsMenuItem({
  onSelect,
  variant = "dropdown",
}: {
  onSelect: () => void;
  variant?: "context" | "dropdown";
}) {
  const { t } = useTranslation();
  const canAcquire = useCanAcquire();
  return (
    <MenuItemFactory
      variant={variant}
      icon={<Download className="mr-2 size-4" />}
      label={t(
        canAcquire ? "companion.add.options" : "companion.discover.download",
      )}
      onClick={(event) => {
        event.stopPropagation();
        onSelect();
      }}
    />
  );
}

/** The menu of a song that is not in the library. */
export function SourceSongMenuOptions({
  variant,
  song,
  showLikeOption,
}: {
  variant: "context" | "dropdown";
  song: ISong;
  showLikeOption: boolean;
}) {
  const navigate = useNavigate();
  const { result, artistPage, addItem, download, canAcquire } =
    useSourceTrack(song);
  const provider = useProviderName(result?.provider);
  const canHeart = useCanHeart(song.id);
  const isHearted = useCompanionHeart(song.id);
  const isUserQueueEmpty = usePlayerStore(
    (state) => state.songlist.userQueue.songs.length === 0,
  );
  const page = sourcePage(result);

  const groups: ReactNode[] = [];
  if (showLikeOption && canHeart) {
    groups.push(
      <OptionsButtons.Like
        variant={variant}
        isStarred={isHearted}
        onClick={(event) => {
          event.stopPropagation();
          toggleCompanionHeart(song);
        }}
      />,
    );
  }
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
  if (addItem || download) {
    groups.push(
      <>
        {addItem && <AddToLibraryMenuItem item={addItem} variant={variant} />}
        {download && (
          <DownloadOptionsMenuItem variant={variant} onSelect={download} />
        )}
      </>,
    );
  }
  if (!canAcquire && !result && previewAddItem(song)) {
    groups.push(<AddPreviewMenuItems song={song} variant={variant} />);
  }
  if (artistPage || page) {
    groups.push(
      <>
        {artistPage && (
          <OptionsButtons.GotoArtist
            variant={variant}
            onClick={(event) => {
              event.stopPropagation();
              navigate(artistPage);
            }}
          />
        )}
        {page && (
          <OpenSourceMenuItem variant={variant} url={page} name={provider} />
        )}
      </>,
    );
  }

  return groups.map((group, index) => (
    <Fragment key={index}>
      {index > 0 && <ContextMenuSeparator />}
      {group}
    </Fragment>
  ));
}

/** Add to library in a song row; nothing where the server cannot add. */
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

function SourceSongHeart({ song }: { song: ISong }) {
  const canHeart = useCanHeart(song.id);
  const isHearted = useCompanionHeart(song.id);
  if (!canHeart) return null;
  return (
    <Button
      variant="ghost"
      className={cn(
        "w-8 h-8 p-1 rounded-full transition-opacity",
        !isHearted && "opacity-0 group-hover-supported/tablerow:opacity-100",
      )}
      onClick={(event) => {
        event.stopPropagation();
        toggleCompanionHeart(song);
      }}
      unfocusable
    >
      <Heart
        className={cn("w-4 h-4", isHearted && "text-red-500 fill-red-500")}
        strokeWidth={2}
      />
    </Button>
  );
}

/** The last cell of the song table, for a song that is not in the library. */
export function SourceSongTableActions({ song }: { song: ISong }) {
  const hasHover = useHasHover();
  return (
    <>
      <TableActionButton
        optionsMenuItems={
          <SourceSongMenuOptions
            variant="dropdown"
            song={song}
            showLikeOption={!hasHover}
          />
        }
      />
      {hasHover && (
        <>
          <SourceSongAddButton song={song} className="size-8" />
          <SourceSongHeart song={song} />
        </>
      )}
    </>
  );
}
