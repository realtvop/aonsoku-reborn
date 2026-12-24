import type { CompanionDiscoveryResult, CompanionItemPage } from "./models.ts";

/**
 * An artist's or album's page of the library, completed with a source's
 * (`companionApi.libraryPage`). The library's own entries keep their names;
 * the source adds what the library lacks.
 */

/** An album of the page: the library's, the source's, or both as one. */
export interface CompanionMergedAlbum<A> {
  readonly album: A | null;
  readonly result: CompanionDiscoveryResult | null;
}

export interface CompanionMergedAlbums<A> {
  albums: CompanionMergedAlbum<A>[];
  singles: CompanionMergedAlbum<A>[];
  live: CompanionMergedAlbum<A>[];
}

const ROLES = ["albums", "singles", "live"] as const;

const yearOf = <A extends { readonly year?: number | null }>({
  album,
  result,
}: CompanionMergedAlbum<A>) =>
  album?.year || Number(result?.releaseDate?.slice(0, 4)) || 0;

/**
 * An artist's albums, each once and newest first. An album of the library is
 * where the source lists it, or among the albums when it does not.
 */
export function mergeArtistAlbums<
  A extends { readonly id: string; readonly year?: number | null },
>(page: CompanionItemPage, own: readonly A[]): CompanionMergedAlbums<A> {
  const merged: CompanionMergedAlbums<A> = {
    albums: [],
    singles: [],
    live: [],
  };
  const left = new Map(own.map((album) => [album.id, album]));
  const seen = new Set<string>();
  for (const role of ROLES) {
    for (const section of page.sections) {
      if (section.role !== role) continue;
      for (const result of section.items) {
        if (result.type !== "album" || seen.has(result.externalId)) continue;
        seen.add(result.externalId);
        const id = result.libraryId;
        // Another edition of an album that has its place already.
        if (id && seen.has(`library:${id}`)) continue;
        const album = id ? left.get(id) : undefined;
        if (id && album) {
          seen.add(`library:${id}`);
          left.delete(id);
        }
        merged[role].push({ album: album ?? null, result });
      }
    }
  }
  for (const album of left.values()) {
    merged.albums.push({ album, result: null });
  }
  for (const role of ROLES) {
    merged[role].sort((a, b) => yearOf(b) - yearOf(a));
  }
  return merged;
}

/** The top songs on a source's artist page. */
export const pageTopSongs = (
  page: CompanionItemPage,
): readonly CompanionDiscoveryResult[] =>
  (page.sections.find(({ role }) => role === "top-songs")?.items ?? []).filter(
    ({ type }) => type === "track",
  );

/** The tracks on a source's album page. */
export const pageTracks = (
  page: CompanionItemPage,
): readonly CompanionDiscoveryResult[] =>
  (
    page.sections.find(({ items }) => items[0]?.type === "track")?.items ?? []
  ).filter(({ type }) => type === "track");

/** A song of the page: the library's, the source's, or both as one. */
export interface CompanionMergedSong<S> {
  readonly song: S | null;
  readonly result: CompanionDiscoveryResult | null;
}

/** Whether the page lists a song the library does not have. */
export const isMissingSong = ({ song, result }: CompanionMergedSong<unknown>) =>
  !song && result !== null && !result.inLibrary && !result.librarySongId;

/**
 * An album's songs in the source's order. Songs of the library the source
 * does not list stay at their own number.
 */
export function mergeAlbumSongs<
  S extends {
    readonly id: string;
    readonly track?: number | null;
    readonly discNumber?: number | null;
  },
>(
  tracks: readonly CompanionDiscoveryResult[],
  own: readonly S[],
): CompanionMergedSong<S>[] {
  const left = new Map(own.map((song) => [song.id, song]));
  const merged = tracks.map((result, index) => {
    const id = result.librarySongId;
    const song = id ? left.get(id) : undefined;
    if (song) left.delete(song.id);
    return {
      song: song ?? null,
      result: result as CompanionDiscoveryResult | null,
      disc: result.discNumber || 1,
      track: result.trackNumber || index + 1,
    };
  });
  for (const song of left.values()) {
    const disc = song.discNumber || 1;
    const track = song.track || Number.POSITIVE_INFINITY;
    const next = merged.findIndex(
      (entry) =>
        entry.disc > disc || (entry.disc === disc && entry.track > track),
    );
    merged.splice(next < 0 ? merged.length : next, 0, {
      song,
      result: null,
      disc,
      track,
    });
  }
  return merged.map(({ song, result }) => ({ song, result }));
}
