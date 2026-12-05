import { PlayIcon, ShuffleIcon } from "lucide-react";
import { type ReactNode, useState } from "react";
import { useTranslation } from "react-i18next";
import { toast } from "react-toastify";
import { cn } from "@/lib/utils";
import { usePlayerActions } from "@/store/player.store";
import { ISong } from "@/types/responses/song";
import { LIST_QUEUE_LIMIT, listShuffleSample } from "@/utils/list-playback";

type LibraryPlaybackRowProps = {
  /**
   * Everything the page lists, with what it has yet to load: the first songs
   * to play, or the songs (or a random sample of them) to shuffle.
   */
  loadSongs: (shuffled: boolean) => ISong[] | Promise<ISong[]>;
  /** The queue's name, the page's title. */
  sourceName: string;
  disabled?: boolean;
  className?: string;
};

/**
 * Play and Shuffle for a whole list, two capsules of the same width above its
 * items that scroll away with them, as on the native phone apps. The queue
 * gets at most 500 songs.
 */
export function LibraryPlaybackRow({
  loadSongs,
  sourceName,
  disabled = false,
  className,
}: LibraryPlaybackRowProps) {
  const { t } = useTranslation();
  const { setSongList } = usePlayerActions();
  const [isLoading, setIsLoading] = useState(false);

  async function play(shuffled: boolean) {
    setIsLoading(true);

    try {
      const songs = await loadSongs(shuffled);
      if (songs.length === 0) return;

      if (shuffled) {
        setSongList(
          listShuffleSample(songs),
          null,
          true,
          undefined,
          sourceName,
        );
      } else {
        setSongList(
          songs.slice(0, LIST_QUEUE_LIMIT),
          0,
          false,
          undefined,
          sourceName,
        );
      }
    } catch (error) {
      console.warn("[library] unable to play the list:", error);
      toast.error(t("toast.server.error"));
    } finally {
      setIsLoading(false);
    }
  }

  const isDisabled = disabled || isLoading;

  return (
    <div
      className={cn("flex gap-2.5", className)}
      data-testid="library-playback-row"
    >
      <PlaybackCapsule
        label={t("options.play")}
        icon={<PlayIcon className="size-4 fill-current" />}
        disabled={isDisabled}
        onClick={() => play(false)}
      />
      <PlaybackCapsule
        label={t("shortcuts.playback.shuffle")}
        icon={<ShuffleIcon className="size-4" />}
        disabled={isDisabled}
        onClick={() => play(true)}
      />
    </div>
  );
}

type PlaybackCapsuleProps = {
  label: string;
  icon: ReactNode;
  disabled: boolean;
  onClick: () => void;
};

function PlaybackCapsule({
  label,
  icon,
  disabled,
  onClick,
}: PlaybackCapsuleProps) {
  return (
    <button
      type="button"
      className="pressable flex min-h-11 min-w-0 flex-1 items-center justify-center gap-1.5 rounded-full bg-primary/[0.14] px-2 text-sm font-semibold text-primary disabled:opacity-50"
      disabled={disabled}
      onClick={onClick}
    >
      {icon}
      <span className="truncate">{label}</span>
    </button>
  );
}
