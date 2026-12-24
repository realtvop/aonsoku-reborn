import {
  type CompanionItemPage,
  isMissingSong,
  isSameTitle,
  mergeAlbumSongs,
  pageTracks,
} from "@aonsoku/core/companion-shared";
import { useQuery } from "@tanstack/react-query";
import { useMemo } from "react";
import { useTranslation } from "react-i18next";
import { toast } from "react-toastify";
import {
  playCompanionPreviews,
  shuffleCompanionPreviews,
} from "@/companion/preview-playback";
import { companionResultSong } from "@/companion/preview-song";
import type { DiscoveryResult } from "@/companion/types";
import { songs as songsService } from "@/service/songs";
import { libraryDb } from "@/store/library-db";
import type { SingleAlbum } from "@/types/responses/album";
import type { ISong } from "@/types/responses/song";
import { queryKeys } from "@/utils/queryKeys";

/** A song of a list that a source has a part in. */
export interface ListedSong {
  /** What the source has of it; null for a song only the library has. */
  result: DiscoveryResult | null;
  song: ISong;
  /** False for a song the source cannot play before it is added. */
  playable: boolean;
}

/** A source's result as a song: the library's own copy, or its preview. */
export interface SourceSong extends ListedSong {
  result: DiscoveryResult;
}

const PARALLEL_LOOKUPS = 6;

type Wanted = readonly (readonly [id: string, title: string])[];

/**
 * The library songs of these IDs. The Companion Server gives them, and its
 * Navidrome may be another than this device's, so the titles must agree. On a
 * page of the library itself it is known to be the same one (`sameLibrary`),
 * and a source may write the title in another language.
 */
async function loadLibrarySongs(wanted: Wanted, sameLibrary: boolean) {
  const found: Record<string, ISong> = {};
  const keep = (song: ISong | undefined, id: string, title: string) => {
    if (song && (sameLibrary || isSameTitle(title, song.title))) {
      found[id] = song;
    }
    return Boolean(song);
  };
  const saved = await libraryDb.songs
    .bulkGet(wanted.map(([id]) => id))
    .catch(() => []);
  const missing = wanted.filter(
    ([id, title], index) => !keep(saved[index], id, title),
  );
  // Not synced to this device yet: ask Navidrome, a few at a time.
  let next = 0;
  const work = async () => {
    while (next < missing.length) {
      const [id, title] = missing[next++];
      try {
        keep(await songsService.getSong(id), id, title);
      } catch {
        // Not there, or no answer: the source's copy plays.
      }
    }
  };
  await Promise.all(Array.from({ length: PARALLEL_LOOKUPS }, work));
  return found;
}

/** The library's copies of these songs by ID, once they are loaded. */
export function useLibrarySongs(
  results:
    | readonly Pick<DiscoveryResult, "librarySongId" | "title">[]
    | undefined,
  sameLibrary = false,
) {
  const wanted = useMemo(() => {
    const titles = new Map<string, string>();
    for (const { librarySongId, title } of results ?? []) {
      if (librarySongId) titles.set(librarySongId, title);
    }
    return [...titles];
  }, [results]);
  return useQuery({
    // Under the songs' key, so a favorite or a sync refreshes them too.
    queryKey: [...queryKeys.song.all, "source-matches", wanted, sameLibrary],
    queryFn: () => loadLibrarySongs(wanted, sameLibrary),
    enabled: wanted.length > 0,
    staleTime: 60_000,
  }).data;
}

/** Songs in order, and a player that queues all that can play as `name`. */
function useSongPlayer<Entry extends ListedSong>(
  entries: Entry[],
  name: string,
) {
  const { t } = useTranslation();
  const songs = useMemo(() => entries.map(({ song }) => song), [entries]);
  const playable = useMemo(
    () => entries.filter((entry) => entry.playable),
    [entries],
  );

  return {
    entries,
    songs,
    playableCount: playable.length,
    play(entry: ListedSong | undefined = playable[0]) {
      if (!entry) return;
      if (!entry.playable) {
        toast.info(t("companion.explore.notPlayable"));
        return;
      }
      playCompanionPreviews(
        playable.map(({ song }) => song),
        playable.findIndex(({ song }) => song === entry.song),
        name,
      );
    },
    shuffle: () =>
      shuffleCompanionPreviews(
        playable.map(({ song }) => song),
        name,
      ),
  };
}

export type SongPlayer = ReturnType<typeof useSongPlayer<ListedSong>>;

/**
 * A source's results as songs, and a player that queues all of them that can
 * play under `name`. A song the library has plays its own file; the others
 * play from their source. An album's tracks take what they leave out from
 * `album`, the item of their page. `sameLibrary` as in `loadLibrarySongs`.
 */
export function useSourceSongs(
  results: readonly DiscoveryResult[] | undefined,
  name: string,
  album?: DiscoveryResult,
  sameLibrary = false,
) {
  const library = useLibrarySongs(results, sameLibrary);
  const entries = useMemo<SourceSong[]>(
    () =>
      (results ?? []).map((result) => {
        const owned = result.librarySongId
          ? library?.[result.librarySongId]
          : undefined;
        return {
          result,
          song: owned ?? companionResultSong(result, album),
          playable: Boolean(owned) || result.supportsInstantPreview,
        };
      }),
    [results, library, album],
  );
  return useSongPlayer(entries, name);
}

export type SourceSongs = ReturnType<typeof useSourceSongs>;

const NO_SONGS: ISong[] = [];

/**
 * A library album with the songs it lacks filled in from its source's page.
 * Null for a complete one, and while no source is known to have it.
 */
export function useCompletedAlbum(
  page: CompanionItemPage | null | undefined,
  album: SingleAlbum | undefined,
) {
  const own = album?.song ?? NO_SONGS;
  const merged = useMemo(
    () =>
      page && own.length > 0 ? mergeAlbumSongs(pageTracks(page), own) : [],
    [page, own],
  );
  const missing = useMemo(
    () =>
      merged.flatMap((entry) =>
        entry.result && isMissingSong(entry) ? [entry.result] : [],
      ),
    [merged],
  );
  // Songs of it that the library has on another album.
  const elsewhere = useMemo(
    () =>
      merged.flatMap(({ song, result }) => (!song && result ? [result] : [])),
    [merged],
  );
  const library = useLibrarySongs(elsewhere, true);
  const entries = useMemo<ListedSong[]>(
    () =>
      merged.flatMap(({ song, result }): ListedSong[] => {
        const owned = song ?? library?.[result?.librarySongId ?? ""];
        if (owned) return [{ result, song: owned, playable: true }];
        if (!result) return [];
        const preview = {
          ...companionResultSong(result, page?.item),
          track: result.trackNumber ?? 0,
          discNumber: result.discNumber ?? 1,
        };
        return [
          { result, song: preview, playable: result.supportsInstantPreview },
        ];
      }),
    [merged, library, page],
  );
  const list = useSongPlayer(entries, album?.name ?? "");
  return missing.length > 0 ? { list, missing } : null;
}

export type CompletedAlbum = NonNullable<ReturnType<typeof useCompletedAlbum>>;
