import clsx from "clsx";
import { Heart } from "lucide-react";
import { useTranslation } from "react-i18next";
import { PreviewHeartSlot } from "@/app/components/companion/preview-heart-slot";
import { Button } from "@/app/components/ui/button";
import { SimpleTooltip } from "@/app/components/ui/simple-tooltip";
import { isCompanionPreviewId } from "@/companion/preview-song";
import {
  usePlayerActions,
  usePlayerSongStarred,
  usePlayerStore,
} from "@/store/player.store";

interface PlayerLikeButtonProps {
  disabled: boolean;
}

export function PlayerLikeButton({ disabled }: PlayerLikeButtonProps) {
  const { t } = useTranslation();
  const isSongStarred = usePlayerSongStarred();
  const currentSong = usePlayerStore((state) => state.songlist.currentSong);
  const { title: song, artist } = currentSong || {};
  const { starCurrentSong } = usePlayerActions();

  const translationLabel = `player.tooltips.${isSongStarred ? "dislike" : "like"}`;
  const likeTooltip = t(translationLabel, { song, artist });

  if (currentSong && isCompanionPreviewId(currentSong.id)) {
    return (
      <PreviewHeartSlot
        song={currentSong}
        className="size-10 text-secondary-foreground"
        iconClassName="size-5"
      />
    );
  }

  return (
    <SimpleTooltip text={likeTooltip}>
      <Button
        variant="ghost"
        className="rounded-full w-10 h-10 p-3 text-secondary-foreground"
        disabled={disabled}
        onClick={starCurrentSong}
        data-testid="player-like-button"
        unfocusable
      >
        <Heart
          className={clsx(
            "w-5 h-5",
            isSongStarred && "text-red-500 fill-red-500",
          )}
          data-testid="player-like-icon"
        />
      </Button>
    </SimpleTooltip>
  );
}
