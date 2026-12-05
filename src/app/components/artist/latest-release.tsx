import { useTranslation } from "react-i18next";
import { Link } from "react-router-dom";
import { CachedImage } from "@/app/components/cover-image/cached-image";
import { cn } from "@/lib/utils";
import { ROUTES } from "@/routes/routesList";
import { useThemeStore } from "@/store/theme.store";
import { Albums } from "@/types/responses/album";
import { isDarkTheme } from "@/types/themeContext";
import { formatReleaseDate } from "@/utils/album";

/**
 * The newest album, when the years say which one that is and the artist has
 * more than one. The list must already be sorted newest first.
 */
export function getLatestRelease(albums: Albums[]) {
  if (albums.length < 2) return null;

  const newest = albums[0];
  if (!newest.year || newest.year <= 0) return null;

  return newest;
}

interface LatestReleaseProps {
  album: Albums;
}

/** The artist's newest album, above the top songs, as on the native apps. */
export function LatestRelease({ album }: LatestReleaseProps) {
  const { t, i18n } = useTranslation();
  const isDark = isDarkTheme(useThemeStore((state) => state.theme));

  // "March 3, 2021 · 12 songs".
  const details = [
    formatReleaseDate(album, i18n.language),
    album.songCount > 0
      ? t("playlist.songCount", { count: album.songCount })
      : null,
  ]
    .filter(Boolean)
    .join(" · ");

  return (
    <Link
      to={ROUTES.ALBUM.PAGE(album.id)}
      className={cn(
        "pressable mb-6 flex w-full max-w-[560px] items-center gap-3.5 rounded-xl border p-3",
        isDark ? "bg-card/55" : "bg-card/90",
      )}
      data-testid="artist-latest-release"
    >
      <div className="relative h-[88px] w-[88px] shrink-0 overflow-hidden rounded-md bg-border">
        <CachedImage
          coverArtId={album.coverArt}
          coverArtType="album"
          coverArtSize="300"
          alt={album.name}
          effect="opacity"
          width="100%"
          height="100%"
          className="absolute inset-0 aspect-square h-full w-full object-cover"
        />
      </div>

      <div className="flex min-w-0 flex-col gap-[3px] text-left">
        <span className="text-xs font-bold uppercase tracking-[0.05em] text-primary">
          {t("artist.latestRelease")}
        </span>
        <span className="line-clamp-2 text-base font-semibold leading-snug text-foreground">
          {album.name}
        </span>
        {details && (
          <span className="truncate text-sm text-muted-foreground">
            {details}
          </span>
        )}
      </div>
    </Link>
  );
}
