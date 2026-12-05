import { ReactNode } from "react";
import { Button } from "@/app/components/ui/button";
import {
  Popover,
  PopoverContent,
  PopoverTrigger,
} from "@/app/components/ui/popover";
import { MuteButton, VolumeSlider } from "./volume";

interface PopoverVolumeProps {
  /** The volume icon, on the button and on the mute button inside. */
  children: ReactNode;
  disabled?: boolean;
}

export function PopoverVolume({ children, disabled }: PopoverVolumeProps) {
  return (
    <Popover>
      <PopoverTrigger asChild>
        <Button
          variant="ghost"
          className="rounded-full w-10 h-10 p-2 text-secondary-foreground data-[state=open]:bg-accent"
          data-testid="player-volume-button"
        >
          {children}
        </Button>
      </PopoverTrigger>
      <PopoverContent
        className="w-fit h-10 pl-2 pr-4 py-0 flex items-center gap-2 rounded-full"
        side="left"
        align="center"
      >
        <MuteButton disabled={disabled} className="text-secondary-foreground">
          {children}
        </MuteButton>
        <VolumeSlider className="w-24" />
      </PopoverContent>
    </Popover>
  );
}
