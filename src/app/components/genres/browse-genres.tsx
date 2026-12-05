import { type CSSProperties, useMemo } from "react";
import { useTranslation } from "react-i18next";
import { offlineData, useOfflineQuery } from "@/lib/offlineQueryClient";
import { cn } from "@/lib/utils";
import { subsonic } from "@/service/subsonic";
import { Genre } from "@/types/responses/genre";
import { queryKeys } from "@/utils/queryKeys";
import { GenreTile } from "./genre-tile";

/** How many genres the search page offers, as on the native apps. */
const BROWSE_GENRE_COUNT = 12;

/** The genres with the most albums first, then by name. */
function topGenres(genres: Genre[]) {
  return [...genres]
    .sort((a, b) =>
      a.albumCount !== b.albumCount
        ? b.albumCount - a.albumCount
        : a.value.localeCompare(b.value, undefined, { numeric: true }),
    )
    .slice(0, BROWSE_GENRE_COUNT);
}

interface BrowseGenresProps {
  className?: string;
  style?: CSSProperties;
}

/**
 * What the search page shows before anything is searched: the genres with
 * the most albums as colored cards, as on the native apps.
 */
export function BrowseGenres({ className, style }: BrowseGenresProps) {
  const { t } = useTranslation();

  const { data } = useOfflineQuery([...queryKeys.genre], subsonic.genres.get, {
    offlineFn: offlineData.genres,
  });

  const genres = useMemo(() => topGenres(data ?? []), [data]);

  if (genres.length === 0) return null;

  return (
    <section
      className={cn("flex flex-col gap-3 pt-2 pb-6", className)}
      style={style}
      data-testid="browse-genres"
    >
      <h3 className="scroll-m-20 text-lg sm:text-2xl font-semibold tracking-tight">
        {t("table.columns.genres")}
      </h3>
      <div className="grid grid-cols-[repeat(auto-fill,minmax(160px,1fr))] gap-x-4 gap-y-6">
        {genres.map((genre) => (
          <GenreTile key={genre.value} genre={genre} />
        ))}
      </div>
    </section>
  );
}
