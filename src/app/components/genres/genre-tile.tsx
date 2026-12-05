import { Music } from "lucide-react";
import { memo } from "react";
import { useTranslation } from "react-i18next";
import { Link } from "react-router-dom";
import { ROUTES } from "@/routes/routesList";
import { Genre } from "@/types/responses/genre";

const encoder = new TextEncoder();

/**
 * The hue of a genre's card, 0 to 359, from its name: FNV-1a over the
 * lowercased UTF-8 bytes, as the native apps compute it, so a genre has the
 * same color on every device and every launch.
 */
export function genreHue(name: string) {
  let hash = 2166136261;
  for (const byte of encoder.encode(name.toLowerCase())) {
    hash ^= byte;
    hash = Math.imul(hash, 16777619) >>> 0;
  }
  return hash % 360;
}

/**
 * The card's gradient, from the top trailing corner to the bottom leading
 * one: the native HSB colors (h, 58%, 80%) and (h + 6%, 72%, 46%) in HSL.
 */
function genreGradient(name: string) {
  const hue = genreHue(name);
  const darkHue = (hue + 21.6) % 360;
  return `linear-gradient(to bottom left, hsl(${hue} 53.7% 56.8%), hsl(${darkHue} 56.3% 29.4%))`;
}

interface GenreTileProps {
  genre: Genre;
}

/** A genre as a colored card that opens its albums. */
function GenreCard({ genre }: GenreTileProps) {
  const { t } = useTranslation();

  return (
    <Link
      to={ROUTES.ALBUMS.GENRE(genre.value)}
      className="pressable relative block aspect-[16/10] overflow-hidden rounded-[14px] text-white"
      style={{ backgroundImage: genreGradient(genre.value) }}
      data-testid="genre-tile"
    >
      <Music
        aria-hidden="true"
        strokeWidth={2.75}
        className="absolute -right-2 -top-1.5 size-14 rotate-[16deg] text-white/[0.16]"
      />
      <div className="absolute inset-x-0 bottom-0 flex flex-col gap-px p-3 text-left">
        <span className="line-clamp-2 text-[17px] font-semibold leading-tight">
          {genre.value}
        </span>
        {genre.albumCount > 0 && (
          <span className="truncate text-xs">
            {t("artist.info.albumsCount", { count: genre.albumCount })}
          </span>
        )}
      </div>
    </Link>
  );
}

export const GenreTile = memo(GenreCard);
