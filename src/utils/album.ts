import { Albums, ReleaseDate } from "@/types/responses/album";

export function sortRecentAlbums(list: Albums[]) {
  return list.sort((a, b) => {
    // if the album does not have a year, send to the end of list
    const yearA = a.year ?? -Infinity;
    const yearB = b.year ?? -Infinity;

    return yearB - yearA;
  });
}

type DatedAlbum = Pick<Albums, "releaseDate" | "originalReleaseDate" | "year">;

function hasYear(date?: ReleaseDate): date is ReleaseDate & { year: number } {
  return date?.year !== undefined && date.year > 0;
}

/**
 * The album's release date as far as the server knows it, "March 3, 2021",
 * "March 2021" or "2021", like the native apps. Null without a year.
 */
export function formatReleaseDate(album: DatedAlbum, locale?: string) {
  const date: ReleaseDate = [album.releaseDate, album.originalReleaseDate].find(
    hasYear,
  ) ?? { year: album.year };
  const { year, month } = date;

  if (!year || year <= 0) return null;
  if (!month || month < 1 || month > 12) return String(year);

  const day =
    date.day !== undefined && date.day >= 1 && date.day <= 31
      ? date.day
      : undefined;
  const value = new Date(Date.UTC(year, month - 1, day ?? 1));
  const options: Intl.DateTimeFormatOptions = {
    year: "numeric",
    month: "long",
    day: day === undefined ? undefined : "numeric",
    timeZone: "UTC",
  };

  try {
    return new Intl.DateTimeFormat(locale, options).format(value);
  } catch {
    return new Intl.DateTimeFormat(undefined, options).format(value);
  }
}
