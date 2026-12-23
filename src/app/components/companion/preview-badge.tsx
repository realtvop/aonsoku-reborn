import {
  companionPreviewProvider,
  companionProviderIconId,
} from "@aonsoku/core/companion-shared";
import { CompassIcon } from "lucide-react";
import { useState } from "react";
import { useTranslation } from "react-i18next";
import { getCoverArtUrl } from "@/api/httpClient";
import { isCompanionPreviewId } from "@/companion/preview-song";
import { cn } from "@/lib/utils";
import { useCompanionCapabilities } from "@/queries/companion";

interface BadgeProps {
  songId: string | null | undefined;
  className?: string;
}

/**
 * Marks the cover of a Companion preview: a small circle at its bottom-right
 * corner holding the icon of the source the song comes from. It is a fifth
 * of the cover's width, kept between 14 and 36px, so it looks the same on a
 * queue row and on the full player. Render it inside the cover's positioned
 * box; it shows nothing for any other song.
 */
export function CompanionPreviewBadge({ songId, className }: BadgeProps) {
  if (!isCompanionPreviewId(songId)) return null;
  const provider = companionPreviewProvider(songId);
  return (
    <SourceBadge
      key={provider ?? ""}
      provider={provider}
      className={className}
    />
  );
}

/**
 * The source's icon in its own colors, or the Discovery icon while it loads
 * and when the source is unknown or has none.
 */
export function SourceBadge({
  provider,
  className,
}: {
  provider: string | null;
  className?: string;
}) {
  const { t } = useTranslation();
  const { data: capabilities } = useCompanionCapabilities();
  const [state, setState] = useState<"loading" | "loaded" | "failed">(
    "loading",
  );
  const icon = provider
    ? getCoverArtUrl(companionProviderIconId(provider), "song")
    : undefined;
  const name = capabilities?.providers.find(({ id }) => id === provider)?.name;
  const label = provider
    ? t("companion.preview.from", { name: name ?? provider })
    : t("companion.preview.label");

  return (
    <span
      role="img"
      aria-label={label}
      title={label}
      data-testid="companion-preview-badge"
      className={cn(
        "pointer-events-none absolute bottom-[5%] right-[5%] z-10",
        "flex aspect-square w-[20%] min-w-[14px] max-w-[36px] items-center justify-center",
        "overflow-hidden rounded-full text-white shadow-sm ring-1",
        state === "loaded"
          ? "bg-white ring-white/70"
          : "bg-black/60 ring-white/30 backdrop-blur-sm",
        className,
      )}
    >
      {state !== "loaded" && (
        <CompassIcon
          aria-hidden="true"
          className="size-[64%]"
          strokeWidth={2.25}
        />
      )}
      {icon && state !== "failed" && (
        <img
          src={icon}
          alt=""
          draggable={false}
          // The cover's opening animation must not take it for the cover.
          data-source-icon=""
          className={cn(
            "absolute inset-0 size-full object-cover",
            state !== "loaded" && "opacity-0",
          )}
          onLoad={() => setState("loaded")}
          onError={() => setState("failed")}
        />
      )}
    </span>
  );
}
