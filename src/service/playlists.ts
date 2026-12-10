import { httpClient } from "@/api/httpClient";
import {
  favoriteSongsPlaylist,
  getCachedFavorites,
  getFavorites,
} from "@/service/favorites";
import { useCacheStore } from "@/store/cache.store";
import { libraryDb, withStarredAt } from "@/store/library-db";
import {
  CreateParams,
  FAVORITES_PLAYLIST_ID,
  Playlist,
  PlaylistsResponse,
  PlaylistWithEntries,
  PlaylistWithEntriesResponse,
  SinglePlaylistResponse,
  UpdateParams,
} from "@/types/responses/playlist";
import { SubsonicResponse } from "@/types/responses/subsonicResponse";

async function getPersistedPlaylistStarred(
  playlistId: string,
  starred?: string,
) {
  if (starred !== undefined) return starred;
  return (await libraryDb.playlists.get(playlistId))?.starred;
}

async function persistPlaylistSummary(
  playlist: Playlist & { starred?: string },
) {
  const starred = await getPersistedPlaylistStarred(
    playlist.id,
    playlist.starred,
  );
  await libraryDb.playlists.put(
    withStarredAt({
      ...playlist,
      starred,
    }),
  );
}

async function persistPlaylistDetail(
  playlist: PlaylistWithEntries & { starred?: string },
) {
  const starred = await getPersistedPlaylistStarred(
    playlist.id,
    playlist.starred,
  );

  await Promise.all([
    libraryDb.playlists.put(
      withStarredAt({
        id: playlist.id,
        name: playlist.name,
        comment: playlist.comment,
        songCount: playlist.songCount,
        duration: playlist.duration,
        public: playlist.public,
        owner: playlist.owner,
        created: playlist.created,
        changed: playlist.changed,
        coverArt: playlist.coverArt,
        starred,
      }),
    ),
    libraryDb.playlistDetails.put(
      withStarredAt({
        ...playlist,
        starred,
      }),
    ),
  ]);
}

async function getAll() {
  const response = await httpClient<PlaylistsResponse>("/getPlaylists", {
    method: "GET",
  });

  const playlists = response.data.playlists.playlist ?? [];

  try {
    await libraryDb.playlists.bulkPut(playlists.map(withStarredAt));
  } catch (err) {
    console.warn("[playlists] failed to persist playlist summaries:", err);
  }

  return playlists;
}

async function getOne(id: string): Promise<PlaylistWithEntries | null> {
  if (id === FAVORITES_PLAYLIST_ID) {
    const favorites = await (useCacheStore.getState().status.isOnline
      ? getFavorites()
      : getCachedFavorites());
    return favoriteSongsPlaylist(favorites.song);
  }
  const response = await httpClient<PlaylistWithEntriesResponse>(
    "/getPlaylist",
    {
      method: "GET",
      query: {
        id,
      },
    },
  );

  const playlist = response.data.playlist;

  try {
    if (playlist) {
      await persistPlaylistDetail(playlist);
    } else {
      await Promise.all([
        libraryDb.playlists.delete(id),
        libraryDb.playlistDetails.delete(id),
      ]);
    }
  } catch (err) {
    console.warn(`[playlists] failed to persist playlist ${id}:`, err);
  }

  return playlist;
}

async function remove(id: string) {
  if (id === FAVORITES_PLAYLIST_ID)
    throw new Error("Favorite Songs is read-only");
  await httpClient<SubsonicResponse>("/deletePlaylist", {
    method: "DELETE",
    query: {
      id,
    },
  });

  try {
    await Promise.all([
      libraryDb.playlists.delete(id),
      libraryDb.playlistDetails.delete(id),
    ]);
  } catch (err) {
    console.warn(`[playlists] failed to delete playlist ${id} locally:`, err);
  }
}

async function create(name: string, songs?: string[]) {
  const query = new URLSearchParams();
  query.append("name", name);

  if (songs) {
    songs.forEach((song) => query.append("songId", song));
  }

  const response = await httpClient<SinglePlaylistResponse>(
    `/createPlaylist?${query.toString()}`,
    {
      method: "GET",
    },
  );

  const playlist = response.data.playlist as Playlist;

  try {
    await persistPlaylistSummary(playlist);
  } catch (err) {
    console.warn(
      `[playlists] failed to persist created playlist ${playlist.id}:`,
      err,
    );
  }

  return playlist;
}

async function update({
  playlistId,
  name,
  comment,
  songIdToAdd,
  songIndexToRemove,
  isPublic,
}: UpdateParams) {
  if (playlistId === FAVORITES_PLAYLIST_ID)
    throw new Error("Favorite Songs is read-only");
  const query = new URLSearchParams({
    playlistId,
  });
  if (name) query.append("name", name);
  if (comment) query.append("comment", comment);
  if (isPublic) query.append("public", isPublic);

  if (songIdToAdd) {
    if (typeof songIdToAdd === "string") {
      query.append("songIdToAdd", songIdToAdd);
    } else {
      songIdToAdd.forEach((songId) => query.append("songIdToAdd", songId));
    }
  }

  if (songIndexToRemove) {
    if (typeof songIndexToRemove === "string") {
      query.append("songIndexToRemove", songIndexToRemove);
    } else {
      songIndexToRemove.forEach((songIndex) =>
        query.append("songIndexToRemove", songIndex),
      );
    }
  }

  await httpClient<SubsonicResponse>(`/updatePlaylist?${query.toString()}`, {
    method: "GET",
  });

  try {
    return await getOne(playlistId);
  } catch (err) {
    console.warn(
      `[playlists] failed to refresh updated playlist ${playlistId}:`,
      err,
    );
    return null;
  }
}

export async function createWithDetails(data: CreateParams) {
  const playlist = await create(data.name);

  if (playlist) {
    return update({
      playlistId: playlist.id,
      comment: data.comment,
      isPublic: data.isPublic,
      songIdToAdd: data.songIdToAdd,
    });
  }

  return null;
}

export class PlaylistChangedError extends Error {
  constructor(playlistId: string) {
    super(`Playlist ${playlistId} changed on the server`);
    this.name = "PlaylistChangedError";
  }
}

function hasSameSongs(current: string[], next: string[]) {
  if (current.length !== next.length) return false;

  const counts = new Map<string, number>();
  for (const id of current) counts.set(id, (counts.get(id) ?? 0) + 1);

  for (const id of next) {
    const count = counts.get(id);
    if (!count) return false;
    counts.set(id, count - 1);
  }

  return true;
}

/**
 * Saves a new song order by replacing the playlist's songs through
 * `createPlaylist?playlistId=` (Subsonic has no move endpoint). The playlist
 * is read fresh first: when `songIds` is not a permutation of the server's
 * current entries nothing is written and `PlaylistChangedError` is thrown
 * (the fresh read has already refreshed the local copy). An unchanged order
 * sends nothing. Callers invalidate the playlist queries.
 */
async function reorder(playlistId: string, songIds: string[]) {
  if (playlistId === FAVORITES_PLAYLIST_ID)
    throw new Error("Favorite Songs is read-only");

  const current = await getOne(playlistId);
  const currentIds = (current?.entry ?? []).map((song) => song.id);

  if (!current || !hasSameSongs(currentIds, songIds)) {
    throw new PlaylistChangedError(playlistId);
  }

  if (currentIds.every((id, index) => id === songIds[index])) return current;

  const query = new URLSearchParams({ playlistId });
  songIds.forEach((songId) => query.append("songId", songId));

  await httpClient<SubsonicResponse>(`/createPlaylist?${query.toString()}`, {
    method: "GET",
  });

  try {
    return await getOne(playlistId);
  } catch (err) {
    console.warn(
      `[playlists] failed to refresh reordered playlist ${playlistId}:`,
      err,
    );
    return null;
  }
}

export const playlists = {
  getAll,
  getOne,
  remove,
  create,
  createWithDetails,
  update,
  reorder,
};
