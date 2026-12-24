import { randomUUID } from "node:crypto";
import { realpathSync, statSync } from "node:fs";
import {
  mkdir,
  readdir,
  readFile,
  rename,
  rm,
  stat,
  writeFile,
} from "node:fs/promises";
import { join, sep } from "node:path";
import { pathToFileURL } from "node:url";
import type {
  AlbumFilter,
  ArtistFilter,
  NativeAlbum,
  NativeArtist,
  NativeCachedCoverImageFile,
  NativeGenre,
  NativePlaylist,
  NativePlaylistWithEntries,
  NativeSearchResult,
  NativeSong,
  NativeSyncState,
  PaginatedQuery,
  SongFilter,
} from "@aonsoku/capacitor-native/data";
import { app } from "electron";
import { libraryAccountKey } from "../../../../src/lib/library-owner";
import { searchItems } from "../../../../src/utils/search";
import { AonsokuStore } from "../../core/store";
import type { DesktopNativeBridgeService } from "../bridge/service";

interface DataState {
  albumOwner?: string;
  artists: NativeArtist[];
  albums: NativeAlbum[];
  songs: NativeSong[];
  playlists: NativePlaylist[];
  playlistDetails: Record<string, NativePlaylistWithEntries>;
  genres: NativeGenre[];
  lyrics: Record<
    string,
    {
      content: string;
      synced: boolean;
      cachedAt: number;
      lastAccessedAt: number;
    }
  >;
  lastSyncedAt?: number;
  coverFiles: Record<
    string,
    {
      fileName: string;
      contentType: string;
      coverSize: string;
      revision?: string;
    }
  >;
}

const defaults: DataState = {
  artists: [],
  albums: [],
  songs: [],
  playlists: [],
  playlistDetails: {},
  genres: [],
  lyrics: {},
  coverFiles: {},
};

function paginate<T>(items: T[], { limit, offset }: PaginatedQuery) {
  return {
    items: items.slice(offset, offset + limit),
    total: items.length,
    hasMore: offset + limit < items.length,
  };
}

function text(value: unknown): string {
  return String(value ?? "").toLocaleLowerCase();
}

/** Numbers by value, everything else as text. */
function compareValues(a: unknown, b: unknown): number {
  return typeof a === "number" || typeof b === "number"
    ? Number(a ?? 0) - Number(b ?? 0)
    : text(a).localeCompare(text(b));
}

const artistSearchTexts = (item: NativeArtist) => [item.name];
const albumSearchTexts = (item: NativeAlbum) => [
  item.name,
  item.artist,
  item.genre,
];
const songSearchTexts = (item: NativeSong) => [
  item.title,
  item.artist,
  item.album,
];

function normalizedCoverSize(size: string | undefined): number {
  const parsed = Number(size);
  return Number.isFinite(parsed) && parsed > 0 ? parsed : 0;
}

function legacyCoverRevision(info: { mtimeMs: number; size: number }): string {
  return `${Math.trunc(info.mtimeMs)}-${info.size}`;
}

interface CoverGeneration {
  cache: number;
  entry: number;
}

interface CoverDownloadTask {
  requestedSize: number;
  promise: Promise<NativeCachedCoverImageFile | null>;
}

export class DesktopNativeDataService {
  private readonly store = new AonsokuStore<DataState>({
    name: "native-library",
    defaults,
  });
  private syncState: NativeSyncState = {
    phase: "idle",
    isSyncing: false,
    progress: 0,
    processedItems: 0,
    totalItems: 0,
  };
  private cancelled = false;
  private accountGeneration = 0;
  private readonly coverDownloads = new Map<string, CoverDownloadTask>();
  private readonly coverGenerations = new Map<string, number>();
  private coverPublicationTail = Promise.resolve();
  private coverCacheGeneration = 0;

  constructor(
    private readonly bridge: DesktopNativeBridgeService,
    private readonly emit: (event: string, payload: unknown) => void,
  ) {}

  initialize() {
    return { ready: true, needsMigration: false };
  }

  importBulk(): void {}

  getSyncState() {
    return this.syncState;
  }

  cancelSync(): void {
    this.cancelled = true;
  }

  async resetAccount(): Promise<void> {
    this.accountGeneration++;
    this.cancelSync();
    this.coverDownloads.clear();
    await this.clearCoverImages();
    this.store.set(
      structuredClone({
        ...defaults,
        albumOwner: undefined,
        lastSyncedAt: undefined,
      }),
    );
    this.updateSyncState({ phase: "idle", isSyncing: false, progress: 0 });
  }

  async syncAll(options?: {
    includeCoverArt?: boolean;
    includeFullSongs?: boolean;
    coverArtConcurrency?: number;
    useAlbumCoverForSongs?: boolean;
    trackCoverAlbumIds?: string[];
  }): Promise<void> {
    await this.sync(false, options?.includeFullSongs ?? false, options);
  }

  async syncIncremental(options?: {
    includeCoverArt?: boolean;
    includeFullSongs?: boolean;
    coverArtConcurrency?: number;
    useAlbumCoverForSongs?: boolean;
    trackCoverAlbumIds?: string[];
  }): Promise<void> {
    await this.sync(true, false, options);
  }

  private updateSyncState(state: Partial<NativeSyncState>): void {
    this.syncState = { ...this.syncState, ...state };
    this.emit("syncStateChanged", this.syncState);
  }

  private async sync(
    _incremental: boolean,
    includeFullSongs: boolean,
    options?: {
      includeCoverArt?: boolean;
      coverArtConcurrency?: number;
      useAlbumCoverForSongs?: boolean;
      trackCoverAlbumIds?: string[];
    },
  ): Promise<void> {
    if (this.syncState.isSyncing) return;
    const generation = this.accountGeneration;
    const owner = this.currentAlbumOwner();
    this.cancelled = false;
    this.updateSyncState({ isSyncing: true, phase: "genres", progress: 0 });
    try {
      const [
        genresResponse,
        playlistsResponse,
        starredResponse,
        artistsResponse,
      ] = await Promise.all([
        this.bridge.request({ path: "/getGenres.view" }),
        this.bridge.request({ path: "/getPlaylists.view" }),
        this.bridge.request({ path: "/getStarred2.view" }),
        this.bridge.request({ path: "/getArtists.view" }),
      ]);
      if (
        generation !== this.accountGeneration ||
        this.cancelled ||
        owner !== this.currentAlbumOwner()
      )
        return;

      const genres = ((genresResponse.data.genres as { genre?: NativeGenre[] })
        ?.genre ?? []) as NativeGenre[];
      const playlists = ((
        playlistsResponse.data.playlists as {
          playlist?: NativePlaylist[];
        }
      )?.playlist ?? []) as NativePlaylist[];
      const starred = (starredResponse.data.starred2 ?? {}) as {
        song?: NativeSong[];
      };
      const artistIndexes = (
        (
          artistsResponse.data.artists as {
            index?: Array<{ artist?: NativeArtist[] }>;
          }
        )?.index ?? []
      ).flatMap((index) => index.artist ?? []);

      this.store.set({ genres, playlists, artists: artistIndexes });
      this.updateSyncState({ phase: "playlists", progress: 0.1 });
      await this.syncPlaylistDetails(playlists, generation);
      if (
        generation !== this.accountGeneration ||
        this.cancelled ||
        owner !== this.currentAlbumOwner()
      )
        return;
      this.updateSyncState({ phase: "albums", progress: 0.3 });

      const albums: NativeAlbum[] = [];
      for (
        let offset = 0;
        generation === this.accountGeneration && !this.cancelled;
        offset += 500
      ) {
        if (
          generation !== this.accountGeneration ||
          owner !== this.currentAlbumOwner()
        )
          return;
        const response = await this.bridge.request({
          path: "/getAlbumList2.view",
          query: { type: "alphabeticalByName", size: 500, offset },
        });
        const page = ((
          response.data.albumList2 as {
            album?: NativeAlbum[];
          }
        )?.album ?? []) as NativeAlbum[];
        albums.push(...page);
        this.updateSyncState({ processedItems: albums.length });
        if (page.length < 500) break;
      }
      if (
        generation !== this.accountGeneration ||
        this.cancelled ||
        owner !== this.currentAlbumOwner()
      )
        return;

      if (!includeFullSongs) {
        this.store.set({
          albums,
          albumOwner: owner,
          songs: this.mergeStarredSongs(
            this.store.get("songs"),
            starred.song ?? [],
          ),
          lastSyncedAt: Date.now(),
        });
        this.emit("dataChanged", {
          tables: [
            "genres",
            "playlists",
            "favorites",
            "artists",
            "albums",
            "songs",
          ],
        });
        if (options?.includeCoverArt) {
          await this.syncCoverArt({
            artists: this.store.get("artists"),
            albums,
            playlists,
            songs: this.store.get("songs"),
            concurrency: options.coverArtConcurrency,
            useAlbumCoverForSongs: options.useAlbumCoverForSongs,
            trackCoverAlbumIds: options.trackCoverAlbumIds,
          });
          if (
            generation !== this.accountGeneration ||
            this.cancelled ||
            owner !== this.currentAlbumOwner()
          )
            return;
        }
        this.updateSyncState({ phase: "done", progress: 1 });
        return;
      }

      const songs: NativeSong[] = [];
      this.updateSyncState({ phase: "songs", progress: 0.6 });
      for (
        let offset = 0;
        generation === this.accountGeneration && !this.cancelled;
        offset += 500
      ) {
        const response = await this.bridge.request({
          path: "/search3.view",
          query: {
            query:
              this.bridge.getCredentials()?.serverType === "navidrome"
                ? '""'
                : "",
            artistCount: 0,
            albumCount: 0,
            songCount: 500,
            songOffset: offset,
          },
        });
        const page = ((
          response.data.searchResult3 as {
            song?: NativeSong[];
          }
        )?.song ?? []) as NativeSong[];
        songs.push(...page);
        this.updateSyncState({ processedItems: songs.length });
        if (page.length < 500) break;
      }
      const mergedSongs = this.mergeStarredSongs(songs, starred.song ?? []);
      if (
        generation !== this.accountGeneration ||
        this.cancelled ||
        owner !== this.currentAlbumOwner()
      )
        return;
      this.store.set({
        albums,
        albumOwner: owner,
        songs: mergedSongs,
        lastSyncedAt: Date.now(),
      });
      this.emit("dataChanged", {
        tables: [
          "genres",
          "playlists",
          "favorites",
          "artists",
          "albums",
          "songs",
        ],
      });
      if (options?.includeCoverArt) {
        await this.syncCoverArt({
          artists: this.store.get("artists"),
          albums,
          playlists,
          songs: mergedSongs,
          concurrency: options.coverArtConcurrency,
          useAlbumCoverForSongs: options.useAlbumCoverForSongs,
          trackCoverAlbumIds: options.trackCoverAlbumIds,
        });
        if (
          generation !== this.accountGeneration ||
          this.cancelled ||
          owner !== this.currentAlbumOwner()
        )
          return;
      }
      this.updateSyncState({ phase: "done", progress: 1 });
    } catch (error) {
      if (generation !== this.accountGeneration) return;
      this.updateSyncState({ phase: "error" });
      throw error;
    } finally {
      if (generation === this.accountGeneration)
        this.updateSyncState({ isSyncing: false });
    }
  }

  /** Reads the songs of new and changed playlists, so they open offline. */
  private async syncPlaylistDetails(
    playlists: NativePlaylist[],
    generation: number,
  ): Promise<void> {
    const saved = this.store.get("playlistDetails");
    const details: DataState["playlistDetails"] = {};
    const outdated: string[] = [];
    for (const { id, changed, songCount } of playlists) {
      const detail = saved[id];
      if (detail) details[id] = detail;
      if (detail?.changed !== changed || detail?.songCount !== songCount)
        outdated.push(id);
    }

    const worker = async () => {
      for (let id = outdated.pop(); id !== undefined; id = outdated.pop()) {
        if (this.cancelled || generation !== this.accountGeneration) return;
        try {
          const response = await this.bridge.request({
            path: "/getPlaylist.view",
            query: { id },
          });
          const playlist = response.data.playlist as
            | NativePlaylistWithEntries
            | undefined;
          if (playlist) details[id] = playlist;
        } catch (error) {
          console.warn(
            `[desktopNativeData] failed to load playlist ${id}:`,
            error,
          );
        }
      }
    };
    await Promise.all(Array.from({ length: 4 }, () => worker()));
    if (this.cancelled || generation !== this.accountGeneration) return;

    // The app may have changed, deleted or opened playlists meanwhile: what
    // it dropped stays dropped, and a newer copy stays.
    const listed = new Map(playlists.map(({ id, changed }) => [id, changed]));
    const current = this.store.get("playlistDetails");
    const merged: DataState["playlistDetails"] = {};
    for (const { id, changed } of this.store.get("playlists")) {
      const now = current[id];
      const read = details[id];
      const isUnchanged =
        listed.has(id) && listed.get(id) === changed && (now || !saved[id]);
      const isNewer = (now?.changed ?? "") > (read?.changed ?? "");
      const detail = isUnchanged && read && !isNewer ? read : now;
      if (detail) merged[id] = detail;
    }
    this.store.set({ playlistDetails: merged });
  }

  private async syncCoverArt({
    artists,
    albums,
    playlists,
    songs,
    concurrency = 4,
    useAlbumCoverForSongs = false,
    trackCoverAlbumIds = [],
  }: {
    artists: NativeArtist[];
    albums: NativeAlbum[];
    playlists: NativePlaylist[];
    songs: NativeSong[];
    concurrency?: number;
    useAlbumCoverForSongs?: boolean;
    /** Albums whose songs keep their own covers despite the option above. */
    trackCoverAlbumIds?: string[];
  }): Promise<void> {
    const coverArtIds = new Set<string>();
    const isLms = this.bridge.getCredentials()?.serverType === "lms";

    for (const artist of artists) {
      if (artist.coverArt) coverArtIds.add(artist.coverArt);
      // Album details expose artist.id, while artist grids expose coverArt.
      // Keep both keys available so either surface can resolve offline.
      if (!isLms && artist.id) coverArtIds.add(artist.id);
    }
    for (const album of albums) {
      if (album.coverArt) coverArtIds.add(album.coverArt);
      if (useAlbumCoverForSongs && album.id) coverArtIds.add(album.id);
    }
    for (const playlist of playlists) {
      if (playlist.coverArt) coverArtIds.add(playlist.coverArt);
    }
    if (!useAlbumCoverForSongs) {
      for (const song of songs) {
        if (song.coverArt) coverArtIds.add(song.coverArt);
      }
    } else if (Array.isArray(trackCoverAlbumIds)) {
      for (const coverArtId of await this.trackCoverIds(
        trackCoverAlbumIds,
        songs,
      )) {
        coverArtIds.add(coverArtId);
      }
    }

    const queue = Array.from(coverArtIds);
    const total = queue.length;
    this.updateSyncState({
      phase: "coverArt",
      progress: total === 0 ? 1 : 0,
      processedItems: 0,
      totalItems: total,
    });
    if (total === 0) return;

    const parsedConcurrency = Number(concurrency);
    const workerCount = Math.min(
      total,
      Number.isFinite(parsedConcurrency)
        ? Math.max(1, Math.min(8, Math.trunc(parsedConcurrency)))
        : 4,
    );
    let nextIndex = 0;
    let processed = 0;

    const worker = async () => {
      while (!this.cancelled) {
        const index = nextIndex++;
        if (index >= total) return;
        const coverArtId = queue[index];
        try {
          const existing = await this.getCoverImageSize({ coverArtId });
          if (!existing.coverSize || Number(existing.coverSize) < 700) {
            await this.downloadCoverImage({ coverArtId, size: "700" });
          }
        } catch (error) {
          console.warn(
            `[desktopNativeData] failed to cache cover ${coverArtId}:`,
            error,
          );
        } finally {
          processed++;
          this.updateSyncState({
            processedItems: processed,
            progress: processed / total,
          });
        }
      }
    };

    await Promise.all(Array.from({ length: workerCount }, () => worker()));
  }

  /**
   * The covers of the songs of `albumIds`, from the synced songs when they
   * include them, otherwise from the server.
   */
  private async trackCoverIds(
    albumIds: string[],
    songs: NativeSong[],
  ): Promise<Set<string>> {
    const wanted = new Set(
      albumIds.filter((id): id is string => typeof id === "string" && !!id),
    );
    const coverArtIds = new Set<string>();
    const known = new Set<string>();
    for (const song of songs) {
      if (!song.albumId || !wanted.has(song.albumId)) continue;
      known.add(song.albumId);
      if (song.coverArt) coverArtIds.add(song.coverArt);
    }
    for (const albumId of wanted) {
      if (known.has(albumId) || this.cancelled) continue;
      try {
        const response = await this.bridge.request({
          path: "/getAlbum.view",
          query: { id: albumId },
        });
        const album = response.data.album as { song?: NativeSong[] } | null;
        for (const song of album?.song ?? []) {
          if (song.coverArt) coverArtIds.add(song.coverArt);
        }
      } catch (error) {
        console.warn(
          `[desktopNativeData] failed to load album ${albumId}:`,
          error,
        );
      }
    }
    return coverArtIds;
  }

  private mergeStarredSongs(
    songs: NativeSong[],
    starred: NativeSong[],
  ): NativeSong[] {
    const starredById = new Map(starred.map((song) => [song.id, song]));
    const merged = songs.map((song) => ({
      ...song,
      ...(starredById.get(song.id)?.starred
        ? { starred: starredById.get(song.id)?.starred }
        : {}),
    }));
    const known = new Set(merged.map((song) => song.id));
    return [...merged, ...starred.filter((song) => !known.has(song.id))];
  }

  async getArtists(options: PaginatedQuery & ArtistFilter) {
    let items = [...this.store.get("artists")];
    if (options.search)
      items = await searchItems(items, options.search, artistSearchTexts);
    if (options.starredOnly)
      items = items.filter((item) => Boolean(item.starred));
    items.sort(
      (a, b) =>
        text(a.name).localeCompare(text(b.name)) *
        (options.sortOrder === "desc" ? -1 : 1),
    );
    return paginate(items, options);
  }

  getArtist({ id }: { id: string }) {
    return this.store.get("artists").find((item) => item.id === id) ?? null;
  }

  private currentAlbumOwner(): string | undefined {
    const credentials = this.bridge.getCredentials();
    return credentials?.serverUrl && credentials.username
      ? libraryAccountKey({
          url: credentials.serverUrl,
          username: credentials.username,
        })
      : undefined;
  }

  async getAlbums(options: PaginatedQuery & AlbumFilter) {
    const libraryOwner = this.store.get("albumOwner");
    let items = [...this.store.get("albums")];
    if (options.search)
      items = await searchItems(items, options.search, albumSearchTexts);
    if (options.artistId)
      items = items.filter((item) => item.artistId === options.artistId);
    if (options.genre)
      items = items.filter((item) => item.genre === options.genre);
    if (options.fromYear !== undefined)
      items = items.filter((item) => (item.year ?? 0) >= options.fromYear!);
    if (options.toYear !== undefined)
      items = items.filter((item) => (item.year ?? 0) <= options.toYear!);
    if (options.starredOnly)
      items = items.filter((item) => Boolean(item.starred));
    if (options.sortBy === "random") {
      for (let i = items.length - 1; i > 0; i -= 1) {
        const j = Math.floor(Math.random() * (i + 1));
        [items[i], items[j]] = [items[j], items[i]];
      }
    } else {
      const field = (options.sortBy ?? "name") as keyof NativeAlbum;
      // Recently Played leaves out what was never played.
      if (field === "played") items = items.filter((item) => item.played);
      items.sort(
        (a, b) =>
          compareValues(a[field], b[field]) *
          (options.sortOrder === "desc" ? -1 : 1),
      );
    }
    return { ...paginate(items, options), libraryOwner };
  }

  getAlbum({ id }: { id: string }) {
    const album = this.store.get("albums").find((item) => item.id === id);
    return album
      ? {
          ...album,
          song: this.store.get("songs").filter((song) => song.albumId === id),
        }
      : null;
  }

  getAllSongs(): NativeSong[] {
    return this.store.get("songs");
  }

  async getSongs(options: PaginatedQuery & SongFilter) {
    let items = [...this.store.get("songs")];
    if (options.search)
      items = await searchItems(items, options.search, songSearchTexts);
    if (options.albumId)
      items = items.filter((item) => item.albumId === options.albumId);
    if (options.artistId)
      items = items.filter((item) => item.artistId === options.artistId);
    if (options.genre)
      items = items.filter((item) => item.genre === options.genre);
    if (options.starredOnly)
      items = items.filter((item) => Boolean(item.starred));
    const field = options.sortBy ?? "title";
    items.sort(
      (a, b) =>
        text(a[field as keyof NativeSong]).localeCompare(
          text(b[field as keyof NativeSong]),
        ) * (options.sortOrder === "desc" ? -1 : 1),
    );
    return paginate(items, options);
  }

  getPlaylists(options: PaginatedQuery = { limit: 10_000, offset: 0 }) {
    return paginate(this.store.get("playlists"), options);
  }

  async getPlaylist({ id }: { id: string }) {
    const generation = this.accountGeneration;
    const cached = this.store.get("playlistDetails")[id];
    if (cached) return cached;
    const response = await this.bridge.request({
      path: "/getPlaylist.view",
      query: { id },
    });
    const playlist = response.data.playlist as
      | NativePlaylistWithEntries
      | undefined;
    if (!playlist || generation !== this.accountGeneration) return null;
    this.store.set(`playlistDetails.${id}`, playlist);
    return playlist;
  }

  /**
   * Re-reads the playlists after the renderer changed one (`id`), so what it
   * reads from this store shows the change before the next sync. A store
   * holding no library is left alone: the renderer then reads the server.
   */
  async refreshPlaylists(options?: { id?: string }): Promise<void> {
    if (
      this.store.get("lastSyncedAt") === undefined &&
      this.store.get("playlists").length === 0
    )
      return;
    const generation = this.accountGeneration;
    const owner = this.currentAlbumOwner();
    const response = await this.bridge.request({
      path: "/getPlaylists.view",
    });
    if (
      generation !== this.accountGeneration ||
      owner !== this.currentAlbumOwner()
    )
      return;
    const playlists = ((
      response.data.playlists as { playlist?: NativePlaylist[] }
    )?.playlist ?? []) as NativePlaylist[];
    const ids = new Set(playlists.map((playlist) => playlist.id));
    const playlistDetails = Object.fromEntries(
      Object.entries(this.store.get("playlistDetails")).filter(
        ([id]) => id !== options?.id && ids.has(id),
      ),
    );
    this.store.set({ playlists, playlistDetails });
    this.emit("dataChanged", { tables: ["playlists"] });
  }

  getGenres() {
    return { items: this.store.get("genres") };
  }

  getFavorites(
    options: PaginatedQuery & { type: "songs" | "albums" | "artists" },
  ) {
    const source = this.store
      .get(options.type)
      .filter((item) => Boolean(item.starred));
    return paginate(source, options);
  }

  async getSearch(options: {
    query: string;
    artistCount?: number;
    albumCount?: number;
    songCount?: number;
  }): Promise<NativeSearchResult> {
    return {
      artists: await searchItems(
        this.store.get("artists"),
        options.query,
        artistSearchTexts,
        options.artistCount ?? 20,
      ),
      albums: await searchItems(
        this.store.get("albums"),
        options.query,
        albumSearchTexts,
        options.albumCount ?? 20,
      ),
      songs: await searchItems(
        this.store.get("songs"),
        options.query,
        songSearchTexts,
        options.songCount ?? 20,
      ),
    };
  }

  getLyrics({ songId }: { songId: string }) {
    return this.store.get("lyrics")[songId] ?? null;
  }

  storeLyrics(options: {
    songId: string;
    content: string;
    synced: boolean;
  }): void {
    const now = Date.now();
    this.store.set(`lyrics.${options.songId}`, {
      ...options,
      cachedAt: now,
      lastAccessedAt: now,
    });
  }

  getCacheStats() {
    return {
      totalItems: this.store.get("songs").length,
      totalSizeBytes: 0,
      audioCount: 0,
      coverCount: 0,
    };
  }

  isDataAvailableOffline() {
    const lastSyncedAt = this.store.get("lastSyncedAt") ?? null;
    return { available: this.store.get("songs").length > 0, lastSyncedAt };
  }

  async storeCoverImage(options: {
    coverArtId: string;
    dataBase64: string;
    contentType: string;
    coverSize: string;
  }) {
    const generation = this.coverGeneration(options.coverArtId);
    return {
      file: await this.writeCover(
        options.coverArtId,
        Buffer.from(options.dataBase64, "base64"),
        options.contentType,
        options.coverSize,
        generation,
      ),
    };
  }

  async resolveCoverImage({ coverArtId }: { coverArtId: string }) {
    let meta = this.store.get("coverFiles")[coverArtId];
    for (let attempt = 0; meta && attempt < 2; attempt++) {
      try {
        const info = await stat(join(this.coverDirectory(), meta.fileName));
        const revision = meta.revision ?? legacyCoverRevision(info);
        return {
          file: {
            coverArtId,
            uri: this.cachedCoverUri(coverArtId, revision),
            contentType: meta.contentType,
            sizeBytes: info.size,
            coverSize: meta.coverSize,
            revision,
          },
        };
      } catch {
        const current = this.store.get("coverFiles")[coverArtId];
        if (!current || current.fileName === meta.fileName) break;
        meta = current;
      }
    }
    return { file: null };
  }

  resolveCoverFileUri(coverArtId: string): string | undefined {
    const meta = this.store.get("coverFiles")[coverArtId];
    if (!meta) return undefined;
    try {
      const directory = realpathSync(this.coverDirectory());
      const path = realpathSync(join(directory, meta.fileName));
      if (!path.startsWith(`${directory}${sep}`) || !statSync(path).isFile()) {
        return undefined;
      }
      return pathToFileURL(path).toString();
    } catch {
      return undefined;
    }
  }

  async getCoverImageSize({ coverArtId }: { coverArtId: string }) {
    const resolved = await this.resolveCoverImage({ coverArtId });
    return {
      sizeBytes: resolved.file?.sizeBytes ?? null,
      coverSize: resolved.file?.coverSize ?? null,
    };
  }

  async deleteCoverImage({
    coverArtId,
    expectedRevision,
  }: {
    coverArtId: string;
    expectedRevision?: string;
  }) {
    return this.withCoverPublicationLock(async () => {
      const files = { ...this.store.get("coverFiles") };
      const meta = files[coverArtId];
      if (!meta) {
        if (expectedRevision !== undefined) return { deleted: false };
        this.coverGenerations.set(
          coverArtId,
          (this.coverGenerations.get(coverArtId) ?? 0) + 1,
        );
        return { deleted: false };
      }
      let currentRevision = meta.revision;
      if (!currentRevision && expectedRevision !== undefined) {
        try {
          const info = await stat(join(this.coverDirectory(), meta.fileName));
          currentRevision = legacyCoverRevision(info);
        } catch {}
      }
      if (
        expectedRevision !== undefined &&
        currentRevision !== expectedRevision
      ) {
        return { deleted: false };
      }
      this.coverGenerations.set(
        coverArtId,
        (this.coverGenerations.get(coverArtId) ?? 0) + 1,
      );
      await rm(join(this.coverDirectory(), meta.fileName), { force: true });
      delete files[coverArtId];
      this.store.set("coverFiles", files);
      this.emit("coverCacheChanged", { coverArtId, file: null });
      return { deleted: true };
    });
  }

  async clearCoverImages() {
    // Invalidate every task that captured the previous cache generation before
    // entering the publication queue. New writes line up behind this clear.
    this.coverCacheGeneration++;
    return this.withCoverPublicationLock(async () => {
      const directory = this.coverDirectory();
      const coverArtIds = Object.keys(this.store.get("coverFiles"));
      let deletedCount = 0;
      try {
        const files = await readdir(directory);
        deletedCount = files.length;
        await Promise.all(
          files.map((file) => rm(join(directory, file), { force: true })),
        );
      } catch {}
      this.store.set("coverFiles", {});
      for (const coverArtId of coverArtIds) {
        this.emit("coverCacheChanged", { coverArtId, file: null });
      }
      return { deletedCount };
    });
  }

  async downloadCoverImage({
    coverArtId,
    size,
  }: {
    coverArtId: string;
    size: string;
  }) {
    return {
      file: await this.downloadAndStoreCover("cover", coverArtId, size),
    };
  }

  async downloadAvatar({ username, size }: { username: string; size: string }) {
    return {
      file: await this.downloadAndStoreCover("avatar", username, size),
    };
  }

  private async downloadAndStoreCover(
    kind: "cover" | "avatar",
    coverArtId: string,
    size: string,
  ) {
    const requestedSize = normalizedCoverSize(size);
    const taskKey = `${kind}:${coverArtId}`;

    while (true) {
      const cached = await this.resolveCoverImage({ coverArtId });
      if (
        cached.file &&
        normalizedCoverSize(cached.file.coverSize) >= requestedSize
      ) {
        return cached.file;
      }

      const current = this.coverDownloads.get(taskKey);
      if (current) {
        try {
          await current.promise;
        } catch (error) {
          // A larger request queued behind a failed smaller request gets one
          // chance to become the next owner. Equal/smaller callers observe the
          // shared failure; a later request can retry after `finally` cleanup.
          if (current.requestedSize >= requestedSize) throw error;
        }
        continue;
      }

      const generation = this.coverGeneration(coverArtId);
      const promise: CoverDownloadTask["promise"] = this.fetchAndStoreCover(
        kind,
        coverArtId,
        size,
        generation,
      ).finally(() => {
        if (this.coverDownloads.get(taskKey)?.promise === promise) {
          this.coverDownloads.delete(taskKey);
        }
      });
      this.coverDownloads.set(taskKey, { requestedSize, promise });
      return promise;
    }
  }

  private async fetchAndStoreCover(
    kind: "cover" | "avatar",
    coverArtId: string,
    size: string,
    generation: CoverGeneration,
  ) {
    const response = await this.bridge.downloadBinary(
      kind === "cover" ? "/getCoverArt.view" : "/getAvatar.view",
      {
        [kind === "cover" ? "id" : "username"]: coverArtId,
        ...(size ? { size } : {}),
      },
    );
    return this.writeCover(
      coverArtId,
      response.data,
      response.contentType,
      size,
      generation,
    );
  }

  private coverDirectory(): string {
    return join(app.getPath("userData"), "CoverCache");
  }

  private async writeCover(
    coverArtId: string,
    data: Buffer,
    contentType: string,
    coverSize: string,
    generation: CoverGeneration,
  ) {
    return this.withCoverPublicationLock(async () => {
      if (!this.isCurrentCoverGeneration(coverArtId, generation)) return null;

      const existing = await this.resolveCoverImage({ coverArtId });
      if (
        existing.file &&
        normalizedCoverSize(existing.file.coverSize) >
          normalizedCoverSize(coverSize)
      ) {
        return existing.file;
      }

      const directory = this.coverDirectory();
      await mkdir(directory, { recursive: true });
      const extension = contentType.includes("png")
        ? "png"
        : contentType.includes("webp")
          ? "webp"
          : "jpg";
      const encodedId = Buffer.from(coverArtId).toString("base64url");
      const publicationId = randomUUID();
      const fileName = `${encodedId}.${publicationId}.${extension}`;
      const tempPath = join(directory, `${fileName}.tmp`);
      const path = join(directory, fileName);

      try {
        await writeFile(tempPath, data);
        await rename(tempPath, path);
        if (!this.isCurrentCoverGeneration(coverArtId, generation)) {
          await rm(path, { force: true });
          return null;
        }

        // Recheck under the publication lock immediately before publication.
        // This is the final guard against a smaller completion replacing a
        // larger file written through another entry point.
        const files = this.store.get("coverFiles");
        const current = files[coverArtId];
        if (
          current &&
          normalizedCoverSize(current.coverSize) >
            normalizedCoverSize(coverSize)
        ) {
          await rm(path, { force: true });
          return (await this.resolveCoverImage({ coverArtId })).file;
        }

        const revision = publicationId;
        const file: NativeCachedCoverImageFile = {
          coverArtId,
          uri: `aonsoku-media://cached?id=${encodeURIComponent(coverArtId)}&v=${encodeURIComponent(revision)}`,
          contentType,
          sizeBytes: data.byteLength,
          coverSize,
          revision,
        };
        this.store.set("coverFiles", {
          ...files,
          [coverArtId]: { fileName, contentType, coverSize, revision },
        });
        this.emit("coverCacheChanged", { coverArtId, file });
        if (current?.fileName && current.fileName !== fileName) {
          await rm(join(directory, current.fileName), { force: true }).catch(
            () => {},
          );
        }
        return file;
      } finally {
        await rm(tempPath, { force: true }).catch(() => {});
      }
    });
  }

  private coverGeneration(coverArtId: string): CoverGeneration {
    return {
      cache: this.coverCacheGeneration,
      entry: this.coverGenerations.get(coverArtId) ?? 0,
    };
  }

  private cachedCoverUri(coverArtId: string, revision?: string): string {
    const query = new URLSearchParams({ id: coverArtId });
    if (revision) query.set("v", revision);
    return `aonsoku-media://cached?${query}`;
  }

  private isCurrentCoverGeneration(
    coverArtId: string,
    generation: CoverGeneration,
  ): boolean {
    return (
      generation.cache === this.coverCacheGeneration &&
      generation.entry === (this.coverGenerations.get(coverArtId) ?? 0)
    );
  }

  private async withCoverPublicationLock<T>(
    operation: () => Promise<T>,
  ): Promise<T> {
    const previous = this.coverPublicationTail;
    let release = () => {};
    const lock = new Promise<void>((resolve) => {
      release = resolve;
    });
    this.coverPublicationTail = lock;
    await previous;
    try {
      return await operation();
    } finally {
      release();
      if (this.coverPublicationTail === lock) {
        this.coverPublicationTail = Promise.resolve();
      }
    }
  }

  async readCover(
    coverArtId: string,
  ): Promise<{ data: Buffer; contentType: string } | null> {
    const stored = await this.readStoredCover(coverArtId);
    return stored
      ? { data: stored.data, contentType: stored.meta.contentType }
      : null;
  }

  /**
   * Read a cached cover/avatar together with its stored `coverSize`.
   *
   * Used by the `aonsoku-media://` image proxy to serve a disk-cached image
   * without re-hitting the server. The caller compares `coverSize` against
   * the requested size and only reverts to the network when the cached copy
   * is too small, mirroring `isCoverSizeAtLeast` on the renderer side.
   */
  async readCoverWithMeta(coverArtId: string): Promise<{
    data: Buffer;
    contentType: string;
    coverSize: string;
    revision?: string;
  } | null> {
    const stored = await this.readStoredCover(coverArtId);
    return stored
      ? {
          data: stored.data,
          contentType: stored.meta.contentType,
          coverSize: stored.meta.coverSize,
          revision: stored.meta.revision,
        }
      : null;
  }

  private async readStoredCover(coverArtId: string) {
    let meta = this.store.get("coverFiles")[coverArtId];
    for (let attempt = 0; meta && attempt < 2; attempt++) {
      try {
        return {
          data: await readFile(join(this.coverDirectory(), meta.fileName)),
          meta,
        };
      } catch {
        // Atomic replacement publishes a new filename before removing the old
        // one. A reader that captured the old metadata can lose that race; if
        // publication advanced, retry once against the current filename.
        const current = this.store.get("coverFiles")[coverArtId];
        if (!current || current.fileName === meta.fileName) break;
        meta = current;
      }
    }
    return null;
  }
}
