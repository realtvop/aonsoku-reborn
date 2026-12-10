import { useTranslation } from "react-i18next";
import { ContextMenuCheckboxItem } from "@/app/components/ui/context-menu";
import { DropdownMenuCheckboxItem } from "@/app/components/ui/dropdown-menu";
import { isCompanionPreviewId } from "@/companion/preview-song";
import {
  useAlbumSkippedInShuffle,
  useShuffleExclusionsActions,
  useSongsSkippedInShuffle,
} from "@/store/shuffle-exclusions.store";
import { ISong } from "@/types/responses/song";

interface SkipInShuffleItemProps {
  variant: "context" | "dropdown";
  /** One song, or a multi-selection. Companion previews are left out. */
  songs: ISong[];
  /** Runs after the marks change. */
  onToggled?: () => void;
}

/**
 * "Skip when shuffling" for songs. One song whose album is marked shows
 * checked and disabled; a selection is checked when every song is marked
 * and selecting it unmarks them all, otherwise marks them all.
 */
export function SkipInShuffleItem({
  variant,
  songs,
  onToggled,
}: SkipInShuffleItemProps) {
  const { t } = useTranslation();
  const { setSongsSkipped } = useShuffleExclusionsActions();
  const ids = songs
    .map((song) => song.id)
    .filter((id) => id && !isCompanionPreviewId(id));
  const allSkipped = useSongsSkippedInShuffle(ids);
  const albumSkipped = useAlbumSkippedInShuffle(
    songs.length === 1 ? songs[0].albumId : undefined,
  );

  if (ids.length === 0) return null;

  const Item =
    variant === "context" ? ContextMenuCheckboxItem : DropdownMenuCheckboxItem;

  return (
    <Item
      checked={allSkipped || albumSkipped}
      disabled={albumSkipped}
      onClick={(e) => e.stopPropagation()}
      onCheckedChange={() => {
        setSongsSkipped(ids, !allSkipped);
        onToggled?.();
      }}
    >
      {t("options.skipInShuffle")}
    </Item>
  );
}
