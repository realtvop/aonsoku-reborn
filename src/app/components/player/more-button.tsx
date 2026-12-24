import { EllipsisIcon } from "lucide-react";
import { useTranslation } from "react-i18next";
import { CurrentSongMenuOptions } from "@/app/components/fullscreen/current-song-menu-options";
import { SleepTimerMenuOptions } from "@/app/components/player/sleep-timer-menu-options";
import { Button } from "@/app/components/ui/button";
import {
  DropdownMenu,
  DropdownMenuContent,
  DropdownMenuTrigger,
} from "@/app/components/ui/dropdown-menu";
import { useTouchMenuGuard } from "@/app/hooks/use-touch-menu-guard";
import { cn } from "@/lib/utils";
import type { ISong } from "@/types/responses/song";

/**
 * The player bar's "…": the full player's menu for the current song, and the
 * sleep timer alone for a station, as on the Mac.
 */
export function PlayerMoreButton({
  song,
  disabled,
}: {
  song: ISong | null | undefined;
  disabled: boolean;
}) {
  const { t } = useTranslation();
  const { open, setOpen, triggerProps } = useTouchMenuGuard();
  const label = t("companion.add.more");
  return (
    <DropdownMenu open={open} onOpenChange={setOpen}>
      <DropdownMenuTrigger asChild>
        <Button
          variant="ghost"
          size="icon"
          disabled={disabled}
          aria-label={label}
          title={label}
          data-testid="player-more-button"
          unfocusable
          {...triggerProps}
          className={cn(
            "rounded-full w-10 h-10 p-2 text-secondary-foreground",
            triggerProps.className,
          )}
        >
          <EllipsisIcon className="w-5 h-5" />
        </Button>
      </DropdownMenuTrigger>
      <DropdownMenuContent align="end" side="top">
        {song ? (
          <CurrentSongMenuOptions song={song} />
        ) : (
          <SleepTimerMenuOptions />
        )}
      </DropdownMenuContent>
    </DropdownMenu>
  );
}
