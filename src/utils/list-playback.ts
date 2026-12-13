import {
  getOfflineAlbumDetail,
  readLocalFirst,
} from "@/lib/offlineQueryClient";
import { subsonic } from "@/service/subsonic";
import { useCacheStore } from "@/store/cache.store";
import { Albums, SingleAlbum } from "@/types/responses/album";
import { ISong } from "@/types/responses/song";

/**
 * The most songs of a list that go into the queue, as on the native apps. A
 * library can hold tens of thousands.
 */
export const LIST_QUEUE_LIMIT = 500;

/** Songs from all over a long list, kept in its order, for Shuffle. */
export function listShuffleSample<T>(songs: T[]) {
  if (songs.length <= LIST_QUEUE_LIMIT) return songs;

  const positions = songs.map((_, index) => index);
  for (let i = 0; i < LIST_QUEUE_LIMIT; i++) {
    const j = i + Math.floor(Math.random() * (positions.length - i));
    [positions[i], positions[j]] = [positions[j], positions[i]];
  }

  return positions
    .slice(0, LIST_QUEUE_LIMIT)
    .sort((a, b) => a - b)
    .map((index) => songs[index]);
}

/** An album's songs to play: the library's when it has them all. */
export async function getAlbumSongs(albumId: string) {
  const { settings, status } = useCacheStore.getState();
  const album = await readLocalFirst<SingleAlbum | undefined>(
    () => subsonic.albums.getOne(albumId),
    () => getOfflineAlbumDetail(albumId),
    {
      isOnline: status.isOnline,
      preferLocal: settings.libraryCaching,
      isEmpty: (album) => !album || album.song.length < album.songCount,
    },
  );

  return album?.song ?? [];
}

/**
 * The songs of albums one album after the other, up to the queue's limit. A
 * few albums are asked for at a time; one that fails is left out.
 */
export async function getAlbumsSongs(albums: Albums[]) {
  const songs: ISong[] = [];
  const batchSize = 4;

  for (let i = 0; i < albums.length; i += batchSize) {
    const batch = albums.slice(i, i + batchSize);
    const results = await Promise.allSettled(
      batch.map((album) => getAlbumSongs(album.id)),
    );

    for (const result of results) {
      if (result.status === "fulfilled") songs.push(...result.value);
    }

    if (songs.length >= LIST_QUEUE_LIMIT) break;
  }

  return songs.slice(0, LIST_QUEUE_LIMIT);
}
