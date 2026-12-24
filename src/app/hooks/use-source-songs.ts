import { companionPaths, isSameTitle } from "@aonsoku/core/companion-shared";
import { useQuery } from "@tanstack/react-query";
import { useMemo } from "react";
import { useTranslation } from "react-i18next";
import { toast } from "react-toastify";
import {
  playCompanionPreviews,
  shuffleCompanionPreviews,
} from "@/companion/preview-playback";
import { companionPreviewSong } from "@/companion/preview-song";
import type { DiscoveryResult } from "@/companion/types";
import { songs as songsService } from "@/service/songs";
import { libraryDb } from "@/store/library-db";
import type { ISong } from "@/types/responses/song";
import { queryKeys } from "@/utils/queryKeys";

/** A source's result as a song: the library's own copy, or its preview. */
export interface SourceSong {
  result: DiscoveryResult;
  song: ISong;
  /** False for a song the source cannot play before it is added. */
  playable: boolean;
}

const PARALLEL_LOOKUPS = 6;

type Wanted = readonly (readonly [id: string, title: string])[];

/**
 * The library songs of these IDs. The Companion Server gives them, and its
 * Navidrome may be another than this device's, so the titles must agree.
 */
async function loadLibrarySongs(wanted: Wanted) {
  const found: Record<string, ISong> = {};
  const keep = (song: ISong | undefined, id: string, title: string) => {
    if (song && isSameTitle(title, song.title)) found[id] = song;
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
    queryKey: [...queryKeys.song.all, "source-matches", wanted],
    queryFn: () => loadLibrarySongs(wanted),
    enabled: wanted.length > 0,
    staleTime: 60_000,
  }).data;
}

/**
 * A source's results as songs, and a player that queues all of them that can
 * play under `name`. A song the library has plays its own file; the others
 * play from their source. An album's tracks take what they leave out from
 * `album`, the item of their page.
 */
export function useSourceSongs(
  results: readonly DiscoveryResult[] | undefined,
  name: string,
  album?: DiscoveryResult,
) {
  const { t } = useTranslation();
  const library = useLibrarySongs(results);
  const entries = useMemo<SourceSong[]>(
    () =>
      (results ?? []).map((result) => {
        const owned = result.librarySongId
          ? library?.[result.librarySongId]
          : undefined;
        return {
          result,
          song:
            owned ??
            companionPreviewSong({
              mediaPath: companionPaths.preview(
                result.provider,
                result.externalId,
              ),
              title: result.title,
              artist: result.artist ?? album?.artist,
              album: result.album ?? album?.title,
              artworkPath: result.artworkUrl ?? album?.artworkUrl,
              duration: result.durationSec,
            }),
          playable: Boolean(owned) || result.supportsInstantPreview,
        };
      }),
    [results, library, album],
  );
  const songs = useMemo(() => entries.map(({ song }) => song), [entries]);
  const playable = useMemo(
    () => entries.filter((entry) => entry.playable),
    [entries],
  );

  return {
    entries,
    songs,
    playableCount: playable.length,
    play: (entry: SourceSong | undefined = playable[0]) => {
      if (!entry) return;
      if (!entry.playable) {
        toast.info(t("companion.explore.notPlayable"));
        return;
      }
      playCompanionPreviews(
        playable.map(({ song }) => song),
        playable.indexOf(entry),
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

export type SourceSongs = ReturnType<typeof useSourceSongs>;
