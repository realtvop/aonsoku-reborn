import type { Database } from "bun:sqlite";
import { errorMessage } from "../http/errors";
import { logger } from "../log";
import type { ProviderRegistry } from "../providers/registry";
import type { SearchItem } from "../providers/types";
import {
  albumKey,
  type LibrarySong,
  matchAlbumTracks,
  pickAlbum,
  pickArtist,
  type SourceRelease,
} from "./identity";
import type { LibraryIndex } from "./library-index";
import { sameDuration } from "./matching";

const log = logger("sources");

/** Recording codes in one `identify` call. */
export const IDENTIFY_BATCH = 50;
/** Between the calls that go through the whole library. */
const PAUSE_MS = 1500;
const CHECK_INTERVAL_MS = 30 * 60_000;
/** An opened page waits this long for songs not looked up yet. */
const PAGE_WAIT_MS = 6000;
const DAY_MS = 24 * 3600_000;
/** A source changes little of what it has, and adds what it lacked. */
const KEEP_FOUND_MS = 180 * DAY_MS;
const KEEP_MISSING_MS = 14 * DAY_MS;

export type PageKind = "artist" | "album";

/** One provider's pages for the library's artists and albums, both ways. */
interface Matches {
  revision: string;
  artists: Map<string, string>;
  albums: Map<string, string>;
  libraryArtists: Map<string, string>;
  libraryAlbums: Map<string, string>;
}

/** What the library has of the page a source gives for one of its own. */
export interface LocalPage {
  kind: PageKind;
  /** The library's songs on the page's album, by external ID. */
  songs: Map<string, string>;
  /** The artist's library albums, by the name they are compared by. */
  albums: Map<string, string>;
}

/**
 * The library's songs in the catalogs of the sources that can look up a
 * recording code (`identify`), kept in `companion.db`, and what follows from
 * them: which artist and album of the source are which of the library's.
 */
export class SourceIndex {
  readonly #matches = new Map<string, Matches>();
  #songs: { revision: number; list: LibrarySong[] } | null = null;
  #revision = 0;
  #timer: ReturnType<typeof setInterval> | null = null;
  #running: Promise<void> | null = null;
  #disposed = false;

  constructor(
    private readonly db: Database,
    private readonly providers: ProviderRegistry,
    private readonly library: LibraryIndex,
  ) {}

  /** Looks the library's songs up now and as it changes. */
  start() {
    if (!this.library.configured) return;
    this.library.onRefresh = () => this.#check();
    this.#check();
    this.#timer = setInterval(() => this.#check(), CHECK_INTERVAL_MS);
  }

  dispose() {
    this.#disposed = true;
    if (this.#timer) clearInterval(this.#timer);
  }

  #check() {
    this.identifyAll().catch((error) => {
      if (!this.#disposed) {
        log.warn(`could not look the library up: ${errorMessage(error)}`);
      }
    });
  }

  /** Asks every source for the songs it was not asked for, a few at a time. */
  identifyAll(pauseMs = PAUSE_MS): Promise<void> {
    this.#running ??= this.#identifyAll(pauseMs).finally(() => {
      this.#running = null;
    });
    return this.#running;
  }

  async #identifyAll(pauseMs: number) {
    const codes = [...new Set(this.#library().flatMap((song) => song.isrcs))];
    for (const provider of this.#sources()) {
      const missing = this.#unknown(provider, codes);
      for (let start = 0; start < missing.length; start += IDENTIFY_BATCH) {
        if (start > 0) await Bun.sleep(pauseMs);
        if (this.#disposed) return;
        await this.#identify(
          provider,
          missing.slice(start, start + IDENTIFY_BATCH),
        );
      }
      if (missing.length > 0) {
        log.info(`looked ${missing.length} recordings up in ${provider}`);
      }
    }
  }

  /**
   * The source page of a library artist or album, or null. The preferred
   * provider is asked first.
   */
  async find(
    kind: PageKind,
    id: string,
    preferred: string | null = null,
  ): Promise<{ provider: string; externalId: string } | null> {
    const songs = this.#library().filter((song) =>
      kind === "album"
        ? song.albumId === id
        : song.artists.some((artist) => artist.id === id),
    );
    if (songs.length === 0) return null;
    const providers = this.#sources().sort(
      (a, b) => Number(b === preferred) - Number(a === preferred),
    );
    for (const provider of providers) {
      const missing = this.#unknown(
        provider,
        songs.flatMap((song) => song.isrcs),
      ).slice(0, IDENTIFY_BATCH);
      if (missing.length > 0) {
        await this.#identify(
          provider,
          missing,
          AbortSignal.timeout(PAGE_WAIT_MS),
        ).catch((error) => log.debug(`${provider}: ${errorMessage(error)}`));
      }
      const { artists, albums } = this.#matchesOf(provider);
      const externalId = (kind === "album" ? albums : artists).get(id);
      if (externalId) return { provider, externalId };
    }
    return null;
  }

  /** The library's artist or album a source's page is about, or null. */
  libraryId(
    provider: string,
    kind: string,
    externalId: string | null | undefined,
  ): string | null {
    if (!externalId || (kind !== "artist" && kind !== "album")) return null;
    if (!this.#sources().includes(provider)) return null;
    const matches = this.#matchesOf(provider);
    const known =
      kind === "album" ? matches.libraryAlbums : matches.libraryArtists;
    return known.get(externalId) ?? null;
  }

  /** How many songs a library album has. */
  songCount(albumId: string): number {
    return this.#library().filter((song) => song.albumId === albumId).length;
  }

  /** What the library has of the source's page of its artist or album. */
  localPage(
    kind: PageKind,
    id: string,
    tracks: readonly SearchItem[],
  ): LocalPage {
    const albums = new Map<string, string>();
    if (kind === "album") {
      const songs = this.#library().filter((song) => song.albumId === id);
      return { kind, songs: matchAlbumTracks(tracks, songs), albums };
    }
    for (const { albumId, albumKey: key, artists } of this.#library()) {
      if (albumId && artists.some((artist) => artist.id === id)) {
        albums.set(albumKey(key), albumId);
      }
    }
    return { kind, songs: new Map(), albums };
  }

  #sources(): string[] {
    return this.providers
      .list()
      .filter((info) => info.identify && info.status !== "unavailable")
      .map((info) => info.id);
  }

  #library(): LibrarySong[] {
    const { revision } = this.library;
    if (this.#songs?.revision !== revision) {
      this.#songs = { revision, list: this.library.songs() };
    }
    return this.#songs.list;
  }

  /** The codes a source was not asked for, or not for a long time. */
  #unknown(provider: string, codes: readonly string[]): string[] {
    const now = Date.now();
    const known = new Set(
      (
        this.db
          .query(
            `SELECT isrc FROM source_recordings
             WHERE provider = ? AND looked_up_at >
               CASE releases WHEN '[]' THEN ? ELSE ? END`,
          )
          .all(provider, now - KEEP_MISSING_MS, now - KEEP_FOUND_MS) as {
          isrc: string;
        }[]
      ).map((row) => row.isrc),
    );
    return [...new Set(codes)].filter((code) => !known.has(code));
  }

  async #identify(provider: string, isrcs: string[], signal?: AbortSignal) {
    const source = this.providers.get(provider);
    if (!source.identify) return;
    const found = await source.identify(
      isrcs,
      signal ?? AbortSignal.timeout(60_000),
    );
    if (this.#disposed) return;
    const insert = this.db.query(
      `INSERT OR REPLACE INTO source_recordings
         (provider, isrc, looked_up_at, releases) VALUES (?, ?, ?, ?)`,
    );
    const now = Date.now();
    this.db.transaction(() => {
      for (const isrc of isrcs) {
        insert.run(provider, isrc, now, JSON.stringify(found.get(isrc) ?? []));
      }
    })();
    this.#revision++;
  }

  #matchesOf(provider: string): Matches {
    const songs = this.#library();
    const revision = `${this.library.revision}/${this.#revision}`;
    const current = this.#matches.get(provider);
    if (current?.revision === revision) return current;

    const recordings = new Map(
      (
        this.db
          .query(
            "SELECT isrc, releases FROM source_recordings WHERE provider = ? AND releases != '[]'",
          )
          .all(provider) as { isrc: string; releases: string }[]
      ).map((row) => [row.isrc, JSON.parse(row.releases) as SourceRelease[]]),
    );
    const artistSongs = new Map<string, IdentifiedLibrarySong[]>();
    const albumSongs = new Map<string, IdentifiedLibrarySong[]>();
    const add = (
      map: Map<string, IdentifiedLibrarySong[]>,
      id: string,
      song: IdentifiedLibrarySong,
    ) => {
      const list = map.get(id);
      if (list) list.push(song);
      else map.set(id, [song]);
    };
    for (const song of songs) {
      // A code on the wrong file gives itself away by its length.
      const releases = song.isrcs
        .flatMap((isrc) => recordings.get(isrc) ?? [])
        .filter((release) => sameDuration(release.durationSec, song.duration));
      const entry = { song, releases };
      if (song.albumId) add(albumSongs, song.albumId, entry);
      if (releases.length === 0) continue;
      for (const { id } of song.artists) add(artistSongs, id, entry);
    }

    const matches: Matches = {
      revision,
      artists: new Map(),
      albums: new Map(),
      libraryArtists: new Map(),
      libraryAlbums: new Map(),
    };
    // The one with the most songs answers for a page two of them have.
    const bySize = (map: Map<string, IdentifiedLibrarySong[]>) =>
      [...map].sort(([, a], [, b]) => b.length - a.length);
    for (const [id, list] of bySize(artistSongs)) {
      const externalId = pickArtist(id, list);
      if (!externalId) continue;
      matches.artists.set(id, externalId);
      if (!matches.libraryArtists.has(externalId)) {
        matches.libraryArtists.set(externalId, id);
      }
    }
    for (const [id, list] of bySize(albumSongs)) {
      const externalId = pickAlbum(list[0].song.albumKey, list);
      if (!externalId) continue;
      matches.albums.set(id, externalId);
      if (!matches.libraryAlbums.has(externalId)) {
        matches.libraryAlbums.set(externalId, id);
      }
    }
    this.#matches.set(provider, matches);
    return matches;
  }
}

interface IdentifiedLibrarySong {
  song: LibrarySong;
  releases: SourceRelease[];
}
