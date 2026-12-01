import { HeartIcon } from "lucide-react";
import { cn } from "@/lib/utils";

export const FAVORITES_HEADER_COLOR = "#843549";

export function FavoritesArtwork({ className }: { className?: string }) {
  return (
    <div
      aria-hidden="true"
      className={cn(
        "flex aspect-square size-full items-center justify-center bg-[linear-gradient(135deg,#ED4770,#BD244D)] text-white",
        className,
      )}
    >
      <HeartIcon className="size-[44%] fill-current" />
    </div>
  );
}
