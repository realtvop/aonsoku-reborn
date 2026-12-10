import { CompassIcon } from "lucide-react";
import { useTranslation } from "react-i18next";
import { isCompanionPreviewId } from "@/companion/preview-song";
import { cn } from "@/lib/utils";

/**
 * Marks the cover of a Companion preview: a small circle at its bottom-right
 * corner holding the Discovery section's icon. It is a fifth of the cover's
 * width, kept between 14 and 36px, so it looks the same on a queue row and
 * on the full player. Render it inside the cover's positioned box; it shows
 * nothing for any other song.
 */
export function CompanionPreviewBadge({
  songId,
  className,
}: {
  songId: string | null | undefined;
  className?: string;
}) {
  const { t } = useTranslation();
  if (!isCompanionPreviewId(songId)) return null;
  const label = t("companion.preview.label");

  return (
    <span
      role="img"
      aria-label={label}
      title={label}
      data-testid="companion-preview-badge"
      className={cn(
        "pointer-events-none absolute bottom-[5%] right-[5%] z-10",
        "flex aspect-square w-[20%] min-w-[14px] max-w-[36px] items-center justify-center",
        "rounded-full bg-black/60 text-white shadow-sm ring-1 ring-white/30 backdrop-blur-sm",
        className,
      )}
    >
      <CompassIcon
        aria-hidden="true"
        className="size-[64%]"
        strokeWidth={2.25}
      />
    </span>
  );
}
