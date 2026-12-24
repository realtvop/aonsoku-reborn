import {
  type QueryFunctionContext,
  type QueryKey,
  type UseQueryOptions,
  useInfiniteQuery,
  useQuery,
} from "@tanstack/react-query";
import { isReachabilityError } from "@/api/errors";
import { queryClient } from "@/lib/queryClient";
import { AonsokuNativeData, isNativeDataAvailable } from "@/native/data/facade";
import { favoriteSongsPlaylist, getCachedFavorites } from "@/service/favorites";
import { useIsOnline, useLibraryCaching } from "@/store/cache.store";
import { libraryDb } from "@/store/library-db";
import type { Albums, SingleAlbum } from "@/types/responses/album";
import type { IArtist, ISimilarArtist } from "@/types/responses/artist";
import type { PlaylistWithEntries } from "@/types/responses/playlist";
import { FAVORITES_PLAYLIST_ID } from "@/types/responses/playlist";
import type { Search } from "@/types/responses/search";
import type { ISong } from "@/types/responses/song";
import {
  AlbumsFilters,
  SongsOrderByOptions,
  SortOptions,
  YearSortOptions,
} from "@/utils/albumsFilter";
import { convertMinutesToMs } from "@/utils/convertSecondsToTime";
import { searchItems } from "@/utils/search";

/**
 * Readers that return the current IDB contents for each library table.
 * These always read Dexie regardless of network state — the sync service
 * is responsible for keeping Dexie fresh.
 */
export const offlineData = {
  genres: async () =>
    isNativeDataAvailable()
      ? (await AonsokuNativeData.getGenres()).items
      : libraryDb.genres.toArray(),
  artists: async () =>
    isNativeDataAvailable()
      ? (await AonsokuNativeData.getArtists({ limit: 100_000, offset: 0 }))
          .items
      : libraryDb.artists.toArray(),
  albums: async (): Promise<Albums[]> =>
    isNativeDataAvailable()
      ? ((await AonsokuNativeData.getAlbums({ limit: 100_000, offset: 0 }))
          .items as unknown as Albums[])
      : libraryDb.albums.toArray(),
  songs: async (): Promise<ISong[]> =>
    isNativeDataAvailable()
      ? ((await AonsokuNativeData.getSongs({ limit: 100_000, offset: 0 }))
          .items as unknown as ISong[])
      : libraryDb.songs.toArray(),
  playlists: async () =>
    isNativeDataAvailable()
      ? (await AonsokuNativeData.getPlaylists({ limit: 100_000, offset: 0 }))
          .items
      : libraryDb.playlists.toArray(),
} as const;

type LibraryTable = "albums" | "songs";

/**
 * Whether a whole sync has filled a table. Opening an album or a playlist
 * also saves rows, so rows alone do not make it the library.
 */
export async function isLibrarySynced(table: LibraryTable): Promise<boolean> {
  if (isNativeDataAvailable()) {
    const { lastSyncedAt } = await AonsokuNativeData.isDataAvailableOffline();
    return lastSyncedAt !== null;
  }
  const tier = await libraryDb.syncState.get(
    table === "songs" ? "tier:t3" : "tier:t2",
  );
  return tier?.lastSyncedAt !== undefined;
}

interface OfflineSearchOptions {
  query: string;
  artistCount?: number;
  albumCount?: number;
  songCount?: number;
}

export async function getOfflineSearchResults(
  options: OfflineSearchOptions,
): Promise<Search> {
  const { query, artistCount = 20, albumCount = 20, songCount = 20 } = options;
  if (isNativeDataAvailable()) {
    const result = await AonsokuNativeData.search({
      query,
      artistCount,
      albumCount,
      songCount,
    });
    return {
      artist: result.artists as unknown as ISimilarArtist[],
      album: result.albums as unknown as Albums[],
      song: result.songs as unknown as ISong[],
    };
  }

  const [artists, albums, songs] = await Promise.all([
    libraryDb.artists.toArray(),
    libraryDb.albums.toArray(),
    libraryDb.songs.toArray(),
  ]);

  return {
    artist: await searchItems(
      artists,
      query,
      (artist) => [artist.name],
      artistCount,
    ),
    album: await searchItems(
      albums,
      query,
      (album) => [album.name, album.artist, album.genre],
      albumCount,
    ),
    song: await searchItems(
      songs,
      query,
      (song) => [song.title, song.artist, song.album],
      songCount,
    ),
  };
}

function normalizeArtistAlbums(
  albums: Albums[],
  artistName: string,
  artistId: string,
): Albums[] {
  return albums.map((album) => ({
    ...album,
    artist: album.artist || artistName,
    artistId: album.artistId || artistId,
  }));
}

function compareAlbumCreatedDesc(a: Albums, b: Albums): number {
  const aTime = a.created ? Date.parse(a.created) || 0 : 0;
  const bTime = b.created ? Date.parse(b.created) || 0 : 0;
  return bTime - aTime;
}

function compareAlbumPlayedDesc(a: Albums, b: Albums): number {
  const aTime = a.played ? Date.parse(a.played) || 0 : 0;
  const bTime = b.played ? Date.parse(b.played) || 0 : 0;
  return bTime - aTime;
}

function sortAlbumsByName(albums: Albums[]): Albums[] {
  return [...albums].sort((a, b) => a.name.localeCompare(b.name));
}

function sortAlbumsByArtist(albums: Albums[]): Albums[] {
  return [...albums].sort((a, b) => {
    const byArtist = (a.artist || "").localeCompare(b.artist || "");
    if (byArtist !== 0) return byArtist;
    return a.name.localeCompare(b.name);
  });
}

function sortAlbumsByYear(
  albums: Albums[],
  yearFilter: `${YearSortOptions}`,
): Albums[] {
  return [...albums].sort((a, b) => {
    const yearA = a.year ?? 0;
    const yearB = b.year ?? 0;
    const comparison = yearA - yearB;
    if (comparison !== 0) {
      return yearFilter === YearSortOptions.Oldest ? comparison : -comparison;
    }
    return a.name.localeCompare(b.name);
  });
}

function sortSongs(
  songs: ISong[],
  orderBy: SongsOrderByOptions,
  sort: SortOptions,
): ISong[] {
  const isAsc = sort === SortOptions.Asc;

  return [...songs].sort((a, b) => {
    let comparison = 0;

    switch (orderBy) {
      case SongsOrderByOptions.Artist:
        comparison = (a.artist || "").localeCompare(b.artist || "");
        break;
      case SongsOrderByOptions.Title:
        comparison = (a.title || "").localeCompare(b.title || "");
        break;
      case SongsOrderByOptions.Album:
        comparison = (a.album || "").localeCompare(b.album || "");
        break;
      case SongsOrderByOptions.LastAdded:
      default: {
        const dateA = a.created ? new Date(a.created).getTime() || 0 : 0;
        const dateB = b.created ? new Date(b.created).getTime() || 0 : 0;
        comparison = dateA - dateB;
      }
    }

    return isAsc ? comparison : -comparison;
  });
}

function buildAlbumSkeleton(song: ISong): Albums {
  return {
    id: song.albumId,
    name: song.album,
    artist: song.artist,
    artistId: song.artistId,
    coverArt: song.coverArt,
    songCount: 0,
    duration: 0,
    playCount: 0,
    created: song.created,
    starred: undefined,
    year: song.year,
    genre: song.genre ?? "",
    played: song.played,
    userRating: 0,
    genres: [],
    musicBrainzId: "",
    isCompilation: false,
    sortName: song.album,
    discTitles: [],
    artists: song.albumArtists ?? song.artists,
    displayArtist: song.displayAlbumArtist ?? song.displayArtist,
    explicitStatus: song.explicitStatus,
    version: undefined,
  };
}

function accumulateAlbumFromSongs(existing: Albums, song: ISong): Albums {
  const createdTime = existing.created ? Date.parse(existing.created) || 0 : 0;
  const songCreatedTime = song.created ? Date.parse(song.created) || 0 : 0;
  const playedTime = existing.played ? Date.parse(existing.played) || 0 : 0;
  const songPlayedTime = song.played ? Date.parse(song.played) || 0 : 0;

  return {
    ...existing,
    artist: existing.artist || song.artist,
    artistId: existing.artistId || song.artistId,
    coverArt: existing.coverArt || song.coverArt,
    songCount: existing.songCount + 1,
    duration: existing.duration + song.duration,
    playCount: (existing.playCount ?? 0) + (song.playCount ?? 0),
    created:
      songCreatedTime > createdTime && song.created
        ? song.created
        : existing.created,
    starred: existing.starred ?? song.starred,
    year: existing.year || song.year,
    genre: existing.genre || song.genre || "",
    played:
      songPlayedTime > playedTime && song.played
        ? song.played
        : existing.played,
    artists:
      existing.artists && existing.artists.length > 0
        ? existing.artists
        : (song.albumArtists ?? song.artists),
    displayArtist:
      existing.displayArtist || song.displayAlbumArtist || song.displayArtist,
    explicitStatus: existing.explicitStatus || song.explicitStatus,
  };
}

function buildAlbumsFromSongs(songs: ISong[]): Albums[] {
  const byAlbum = new Map<string, Albums>();

  for (const song of songs) {
    if (!song.albumId) continue;
    const existing = byAlbum.get(song.albumId);
    if (!existing) {
      byAlbum.set(
        song.albumId,
        accumulateAlbumFromSongs(buildAlbumSkeleton(song), song),
      );
      continue;
    }
    byAlbum.set(song.albumId, accumulateAlbumFromSongs(existing, song));
  }

  return Array.from(byAlbum.values());
}

function withAlbumSongDefaults(song: ISong): ISong {
  return {
    ...song,
    genres: song.genres ?? [],
    replayGain: song.replayGain ?? {
      trackGain: 0,
      trackPeak: 0,
      albumGain: 0,
      albumPeak: 0,
    },
    albumArtists: song.albumArtists ?? song.artists,
  };
}

/**
 * An album and its songs from the library. On Electron the sync fills the
 * main process's store; Dexie only has the albums that were opened.
 */
async function getLocalAlbum(albumId: string) {
  const [saved, savedSongs] = await Promise.all([
    libraryDb.albums.get(albumId),
    libraryDb.songs.where("albumId").equals(albumId).toArray(),
  ]);
  const isComplete = saved && savedSongs.length >= saved.songCount;
  if (isComplete || !isNativeDataAvailable())
    return { album: saved, songs: savedSongs };

  const synced = await AonsokuNativeData.getAlbum({ id: albumId });
  if (!synced || (synced.song?.length ?? 0) < savedSongs.length)
    return { album: saved, songs: savedSongs };
  const { song, ...album } = synced;
  return {
    album: { ...saved, ...album } as unknown as Albums &
      Partial<Pick<SingleAlbum, "recordLabels" | "moods" | "releaseTypes">>,
    songs: (song ?? []) as unknown as ISong[],
  };
}

export async function getOfflineAlbumDetail(
  albumId: string,
): Promise<SingleAlbum> {
  const { album, songs } = await getLocalAlbum(albumId);

  if (!album) {
    throw new Error(`Album ${albumId} not found offline`);
  }

  const songsUnavailable = songs.length === 0 && album.songCount > 0;

  return {
    ...album,
    songsUnavailable: songsUnavailable || undefined,
    song: songs.map(withAlbumSongDefaults).sort((a, b) => {
      if ((a.discNumber ?? 0) !== (b.discNumber ?? 0)) {
        return (a.discNumber ?? 0) - (b.discNumber ?? 0);
      }
      return (a.track ?? 0) - (b.track ?? 0);
    }),
    recordLabels: album.recordLabels ?? [],
    discTitles: album.discTitles ?? [],
    genres: album.genres ?? [],
    moods: album.moods ?? [],
    releaseTypes: album.releaseTypes ?? [],
  };
}

export async function getOfflineArtistDetail(
  artistId: string,
): Promise<IArtist> {
  const [artist, albums] = isNativeDataAvailable()
    ? await Promise.all([
        AonsokuNativeData.getArtist({
          id: artistId,
        }) as Promise<ISimilarArtist | null>,
        AonsokuNativeData.getAlbums({
          artistId,
          limit: 10_000,
          offset: 0,
        }).then(({ items }) => items as unknown as Albums[]),
      ])
    : await Promise.all([
        libraryDb.artists.get(artistId),
        libraryDb.albums.where("artistId").equals(artistId).toArray(),
      ]);

  if (!artist) {
    throw new Error(`Artist ${artistId} not found offline`);
  }

  return {
    ...artist,
    album: normalizeArtistAlbums(
      sortAlbumsByYear(albums, YearSortOptions.Newest),
      artist.name,
      artist.id,
    ),
  };
}

export async function getOfflinePlaylistDetail(
  playlistId: string,
): Promise<PlaylistWithEntries> {
  if (playlistId === FAVORITES_PLAYLIST_ID) {
    return favoriteSongsPlaylist((await getCachedFavorites()).song);
  }
  const saved = await libraryDb.playlistDetails.get(playlistId);
  let playlist: PlaylistWithEntries | undefined = saved;
  if (isNativeDataAvailable()) {
    const synced = (await AonsokuNativeData.getPlaylist({
      id: playlistId,
    }).catch(() => null)) as PlaylistWithEntries | null;
    if (synced && (!saved || synced.changed > saved.changed)) playlist = synced;
  }

  if (!playlist) {
    throw new Error(`Playlist ${playlistId} not found offline`);
  }

  return {
    ...playlist,
    entry: playlist.entry ?? [],
  };
}

export async function getOfflineAlbumsList(params: {
  currentFilter: string;
  yearFilter: `${YearSortOptions}`;
  genre: string;
  artistId: string;
  query: string;
  source?: Albums[];
}): Promise<Albums[]> {
  const { currentFilter, yearFilter, genre, artistId, query } = params;

  if (artistId && !params.source && !query) {
    const artist = await getOfflineArtistDetail(artistId);
    return artist.album ?? [];
  }

  let albums = params.source ?? (await offlineData.albums());
  if (!params.source && albums.length === 0) {
    const songs = await offlineData.songs();
    albums = buildAlbumsFromSongs(songs);
  }

  if (artistId) albums = albums.filter((album) => album.artistId === artistId);
  if (query) {
    albums = await searchItems(albums, query, (album) => [
      album.name,
      album.artist,
      album.genre,
    ]);
  }

  switch (currentFilter) {
    case AlbumsFilters.ByArtist:
      return sortAlbumsByArtist(albums);
    case AlbumsFilters.ByGenre:
      return sortAlbumsByName(albums.filter((album) => album.genre === genre));
    case AlbumsFilters.Starred:
      return [...albums]
        .filter((album) => Boolean(album.starred))
        .sort((a, b) => {
          const aTime = a.starred ? Date.parse(a.starred) || 0 : 0;
          const bTime = b.starred ? Date.parse(b.starred) || 0 : 0;
          return bTime - aTime;
        });
    case AlbumsFilters.MostPlayed:
      return [...albums].sort(
        (a, b) => (b.playCount ?? 0) - (a.playCount ?? 0),
      );
    case AlbumsFilters.ByName:
      return sortAlbumsByName(albums);
    case AlbumsFilters.Random:
      return [...albums]
        .map((album) => ({ album, key: Math.random() }))
        .sort((a, b) => a.key - b.key)
        .map(({ album }) => album);
    case AlbumsFilters.RecentlyPlayed:
      return [...albums]
        .filter((album) => Boolean(album.played))
        .sort(compareAlbumPlayedDesc);
    case AlbumsFilters.ByYear:
      return sortAlbumsByYear(albums, yearFilter);
    case AlbumsFilters.Search:
      return query.trim() ? sortAlbumsByName(albums) : [];
    case AlbumsFilters.RecentlyAdded:
    default:
      return [...albums].sort(compareAlbumCreatedDesc);
  }
}

export async function getOfflineSongsList(params: {
  query: string;
  artistId: string;
  orderBy: SongsOrderByOptions;
  sort: SortOptions;
  source?: ISong[];
}): Promise<ISong[]> {
  const { query, artistId, orderBy, sort } = params;
  const allSongs = params.source ?? (await offlineData.songs());
  let songs = allSongs;

  if (artistId) {
    songs = songs.filter((song) => song.artistId === artistId);
  }
  if (query.trim()) {
    songs = await searchItems(songs, query, (song) => [
      song.title,
      song.artist,
      song.album,
    ]);
  }

  return sortSongs(songs, orderBy, sort);
}

function isEmptyResult(v: unknown): boolean {
  if (v == null) return true;
  if (Array.isArray(v)) return v.length === 0;
  return false;
}

interface LocalFirstOptions<T> {
  isOnline: boolean;
  /** The synced library answers before the server. */
  preferLocal: boolean;
  isEmpty?: (value: T) => boolean;
}

/**
 * Reads with the rule every list and search shares:
 *
 *  - offline: the local library, even when it has nothing;
 *  - with library caching: the local library, or the server when the library
 *    has nothing (not synced yet, or not in it);
 *  - without: the server.
 *
 * A server that cannot be reached leaves the local copy, if there is one.
 * The sync keeps the library fresh and invalidates what it changed.
 */
export async function readLocalFirst<T>(
  onlineFn: () => Promise<T>,
  offlineFn: (() => Promise<T>) | undefined,
  { isOnline, preferLocal, isEmpty = isEmptyResult }: LocalFirstOptions<T>,
): Promise<T> {
  if (!offlineFn) return onlineFn();

  const readLocal = async () => {
    try {
      const value = await offlineFn();
      return value == null ? undefined : { value };
    } catch (err) {
      console.warn("[offlineQueryClient] local read failed:", err);
      return undefined;
    }
  };

  if (!isOnline || preferLocal) {
    const local = await readLocal();
    if (local && (!isOnline || !isEmpty(local.value))) return local.value;
  }
  try {
    return await onlineFn();
  } catch (err) {
    if (!isReachabilityError(err)) throw err;
    const local = await readLocal();
    if (local && !isEmpty(local.value)) return local.value;
    throw err;
  }
}

type QueryOptionKeys<T> = Pick<
  UseQueryOptions<T>,
  | "staleTime"
  | "gcTime"
  | "refetchInterval"
  | "refetchOnWindowFocus"
  | "refetchOnMount"
  | "refetchOnReconnect"
  | "initialData"
  | "placeholderData"
>;

interface UseOfflineQueryOptions<T> extends QueryOptionKeys<T> {
  enabled?: boolean;
  offlineFn?: () => Promise<T>;
  /** Results to ask the server for instead; by default null and []. */
  isEmpty?: (value: T) => boolean;
  /** Counts as local only once a sync has filled this table. */
  table?: LibraryTable;
}

/**
 * React Query wrapper over `readLocalFirst`.
 *
 * When `offlineFn` is not provided (pure-network queries like
 * getArtistInfo, getAlbumInfo), the hook disables the query while the
 * user is offline so the UI doesn't flash an error screen on startup.
 */
export function useOfflineQuery<T>(
  queryKey: unknown[],
  onlineFn: () => Promise<T>,
  options?: UseOfflineQueryOptions<T>,
) {
  const isOnline = useIsOnline();
  const preferLocal = useLibraryCaching();
  const { offlineFn, enabled, isEmpty, table, ...queryOptions } = options ?? {};

  // With an IDB fallback we can always run; otherwise require network.
  const canRun = offlineFn ? true : isOnline;
  const resolvedEnabled = enabled !== undefined ? enabled && canRun : canRun;

  return useQuery<T>({
    queryKey,
    queryFn: async () =>
      readLocalFirst(onlineFn, offlineFn, {
        isOnline,
        preferLocal: preferLocal && (!table || (await isLibrarySynced(table))),
        isEmpty,
      }),
    enabled: resolvedEnabled,
    ...queryOptions,
  });
}

interface LocalThenServerOptions<T> extends LocalFirstOptions<T> {
  local: () => Promise<T>;
  server: () => Promise<T>;
  /** Whether the server's answer may still replace what is shown. */
  canReplace?: () => boolean;
}

/**
 * A query function that shows the local copy at once and replaces it when the
 * server answers: for details, which have more than the library keeps. Once
 * something is shown, a refetch goes to the server.
 */
export function localThenServer<T>({
  local,
  server,
  canReplace = () => true,
  ...options
}: LocalThenServerOptions<T>) {
  return async ({ queryKey }: QueryFunctionContext<QueryKey>): Promise<T> => {
    const isShown = queryClient.getQueryData(queryKey) !== undefined;
    let usedServer = false;
    const value = await readLocalFirst(
      () => {
        usedServer = true;
        return server();
      },
      local,
      { ...options, preferLocal: options.preferLocal && !isShown },
    );
    if (options.isOnline && !usedServer)
      server()
        .then((fresh) => {
          if (fresh != null && canReplace())
            queryClient.setQueryData(queryKey, fresh);
        })
        .catch((err) => {
          console.warn("[offlineQueryClient] refresh failed:", err);
        });
    return value;
  };
}

interface UseDetailQueryOptions<T> {
  enabled?: boolean;
  offlineFn: () => Promise<T>;
  isEmpty?: (value: T) => boolean;
  canReplace?: () => boolean;
}

/** An album, artist or playlist: the local copy, then the server's. */
export function useDetailQuery<T>(
  queryKey: unknown[],
  onlineFn: () => Promise<T>,
  { enabled = true, offlineFn, isEmpty, canReplace }: UseDetailQueryOptions<T>,
) {
  const isOnline = useIsOnline();
  const preferLocal = useLibraryCaching();

  return useQuery<T>({
    queryKey,
    queryFn: localThenServer({
      local: offlineFn,
      server: onlineFn,
      isOnline,
      preferLocal,
      isEmpty,
      canReplace,
    }),
    enabled,
    staleTime: convertMinutesToMs(5),
  });
}

interface UseOfflineInfiniteQueryOptions<TPage> {
  enabled?: boolean;
  /** The whole local list as one page. */
  offlineFn?: () => Promise<TPage>;
  isEmpty: (page: TPage) => boolean;
  /** Counts as local only once a sync has filled this table. */
  table: LibraryTable;
  initialPageParam: number;
  getNextPageParam: (lastPage: TPage) => number | null | undefined;
}

/** `readLocalFirst` for a paged list; later pages come from the first's source. */
export function useOfflineInfiniteQuery<TPage>(
  queryKey: unknown[],
  onlineFn: ({ pageParam }: { pageParam: number }) => Promise<TPage>,
  options: UseOfflineInfiniteQueryOptions<TPage>,
) {
  const isOnline = useIsOnline();
  // Electron's `onlineFn` reads the main process's library page by page.
  const preferLocal = useLibraryCaching() && !isNativeDataAvailable();
  const {
    offlineFn,
    enabled,
    isEmpty,
    table,
    initialPageParam,
    getNextPageParam,
  } = options;

  const canRun = offlineFn ? true : isOnline;
  const resolvedEnabled = enabled !== undefined ? enabled && canRun : canRun;

  return useInfiniteQuery<TPage>({
    queryKey,
    queryFn: async ({ pageParam }) =>
      readLocalFirst(
        () => onlineFn({ pageParam: pageParam as number }),
        pageParam === initialPageParam ? offlineFn : undefined,
        {
          isOnline,
          preferLocal: preferLocal && (await isLibrarySynced(table)),
          isEmpty,
        },
      ),
    enabled: resolvedEnabled,
    initialPageParam,
    getNextPageParam: (lastPage) => getNextPageParam(lastPage),
  });
}
