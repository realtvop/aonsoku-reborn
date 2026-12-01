import { httpClient } from "@/api/httpClient";
import i18n from "@/i18n";
import { libraryAccountKey } from "@/lib/library-owner";
import { useAppStore } from "@/store/app.store";
import { libraryDb, withStarredAt } from "@/store/library-db";
import type { PlaylistWithEntries } from "@/types/responses/playlist";
import { FAVORITES_PLAYLIST_ID } from "@/types/responses/playlist";
import type {
  FavoritesResponse,
  ISong,
  SongList,
} from "@/types/responses/song";

type FavoriteItems = SongList & {
  album?: import("@/types/responses/album").Albums[];
  artist?: import("@/types/responses/artist").ISimilarArtist[];
};

export async function getCachedFavorites(): Promise<FavoriteItems> {
  const [song, album, artist] = await Promise.all([
    libraryDb.songs.where("starredAt").above(0).toArray(),
    libraryDb.albums.where("starredAt").above(0).toArray(),
    libraryDb.artists.where("starredAt").above(0).toArray(),
  ]);
  return { song, album, artist };
}

export async function getFavorites(
  signal?: AbortSignal,
): Promise<FavoriteItems> {
  const account = libraryAccountKey(useAppStore.getState().data);
  const { data } = await httpClient<FavoritesResponse>("/getStarred2", {
    method: "GET",
    signal,
  });
  const favorites = { ...data.starred2, song: data.starred2.song ?? [] };
  const checkCurrent = () => {
    signal?.throwIfAborted();
    if (libraryAccountKey(useAppStore.getState().data) !== account) {
      throw new DOMException("Account changed", "AbortError");
    }
  };

  await libraryDb.transaction(
    "rw",
    [libraryDb.songs, libraryDb.albums, libraryDb.artists],
    async () => {
      checkCurrent();
      const sync = async <T extends { id: string; starred?: string }>(
        table: import("dexie").Table<T & { starredAt?: number }, string>,
        entries: NoInfer<T>[] = [],
      ) => {
        const ids = new Set(entries.map(({ id }) => id));
        const rows = await table.where("starredAt").above(0).toArray();
        await Promise.all([
          ...rows
            .filter(({ id }) => !ids.has(id))
            .map((row) =>
              table.put(withStarredAt({ ...row, starred: undefined })),
            ),
          ...entries.map(async (entry) => {
            const previous = await table.get(entry.id);
            await table.put(withStarredAt({ ...previous, ...entry }));
          }),
        ]);
      };
      await Promise.all([
        sync(libraryDb.songs, favorites.song),
        sync(libraryDb.albums, favorites.album),
        sync(libraryDb.artists, favorites.artist),
      ]);
      checkCurrent();
    },
  );
  return favorites;
}

export function favoriteSongsPlaylist(
  songs: ISong[] = [],
  name = i18n.t("favorites.playlistTitle"),
): PlaylistWithEntries {
  const entry = [...songs].sort(
    (a, b) =>
      (Date.parse(b.starred ?? "") || 0) - (Date.parse(a.starred ?? "") || 0) ||
      a.id.localeCompare(b.id),
  );
  const changed = entry[0]?.starred ?? "";
  return {
    id: FAVORITES_PLAYLIST_ID,
    name,
    entry,
    duration: entry.reduce((total, song) => total + (song.duration ?? 0), 0),
    songCount: entry.length,
    changed,
    created: "",
    coverArt: FAVORITES_PLAYLIST_ID,
    owner: "",
    comment: "",
    public: false,
  };
}
