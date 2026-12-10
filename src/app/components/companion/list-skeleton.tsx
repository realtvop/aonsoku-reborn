import { Skeleton } from "@/app/components/ui/skeleton";
import { cn } from "@/lib/utils";

const WIDTHS = ["w-3/5", "w-2/5", "w-1/2"];

/** Placeholder rows shaped like the Companion lists while they load. */
export function CompanionListSkeleton({
  rows = 6,
  thumbnail,
}: {
  rows?: number;
  thumbnail?: "artwork" | "icon";
}) {
  return (
    <ul className="flex flex-col divide-y rounded-lg border" aria-busy="true">
      {WIDTHS.flatMap(() => WIDTHS)
        .slice(0, rows)
        .map((width, index) => (
          <li key={index} className="flex items-center gap-3 px-3 py-3">
            {thumbnail && (
              <Skeleton
                className={cn(
                  "shrink-0 rounded-md",
                  thumbnail === "artwork" ? "size-12" : "size-5",
                )}
              />
            )}
            <div className="flex min-w-0 flex-1 flex-col gap-1.5">
              <Skeleton className={cn("h-4", width)} />
              <Skeleton className="h-3 w-1/3" />
            </div>
          </li>
        ))}
    </ul>
  );
}
