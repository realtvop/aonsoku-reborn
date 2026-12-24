import type { Database } from "bun:sqlite";
import type { Config } from "../config";
import { errorMessage } from "../http/errors";
import { logger } from "../log";
import { subsonicRequest } from "../navidrome";
import type { LibraryArtist, LibrarySong } from "./identity";
import {
  normalizeIsrc,
  normalizeName,
  sameDuration,
  songKey,
} from "./matching";

const log = logger("library-index");

const PAGE_SIZE = 500;
const CHECK_INTERVAL_MS = 30 * 60_000;
/** Between a scan this server asks for and the first look at its result. */
const AFTER_SCAN_MS = 15_000;

/** A song as a source names it. */
export interface SongQuery {
  title: string;
  artist: string | null;
  album?: string | null;
  durationSec: number | null;
  isrc?: string | null;
}

/** A file this server put into the library, by its final tags. */
export interface FileQuery extends SongQuery {
  sizeBytes: number;
  suffix: string;
}

interface SongRow {
  id: string;
  album_key: string;
  duration: number | null;
  size: number | null;
  suffix: string | null;
}

/** A library song as a client read it from its own Navidrome sign-in. */
export interface OfferedSong extends FileQuery {
  id: string;
}

interface SubsonicSong {
  id?: unknown;
  title?: unknown;
  artist?: unknown;
  album?: unknown;
  duration?: unknown;
  size?: unknown;
  suffix?: unknown;
  isrc?: unknown;
  albumId?: unknown;
  artistId?: unknown;
  artists?: unknown;
  track?: unknown;
  discNumber?: unknown;
}

/**
 * A small copy of Navidrome's songs in `companion.db`, so results can say
 * which library song they are. Song IDs are the same for every Navidrome
 * user. It reads with the account of the server's `navidrome` settings and is
 * off without one.
 */
export class LibraryIndex {
  #timer: ReturnType<typeof setInterval> | null = null;
  #afterScan: ReturnType<typeof setTimeout> | null = null;
  #refreshing: Promise<void> | null = null;
  #disposed = false;
  /** Changes with the songs. */
  revision = 0;
  /** Called after the whole library was read. */
  onRefresh: (() => void) | null = null;

  constructor(
    private readonly config: Config,
    private readonly db: Database,
  ) {
    // Songs of another Navidrome or account must not answer for this one.
    const { navidrome } = config;
    const source = navidrome ? `${navidrome.url}\n${navidrome.username}` : "";
    if (this.#state("source") !== source) {
      this.db.transaction(() => {
        this.db.exec("DELETE FROM library_songs");
        this.db.exec("DELETE FROM library_index_state");
        this.db.exec("UPDATE imports SET library_song_id = NULL");
        this.#setState("source", source);
      })();
    }
  }

  get configured(): boolean {
    return this.config.navidrome !== null;
  }

  /** Reads the library now and looks for a new scan every half hour. */
  start() {
    if (!this.configured) return;
    this.#check();
    this.#timer = setInterval(() => this.#check(), CHECK_INTERVAL_MS);
  }

  /** The server asked Navidrome for a scan: look at the result soon. */
  scanStarted() {
    if (!this.configured || this.#disposed) return;
    if (this.#afterScan) clearTimeout(this.#afterScan);
    this.#afterScan = setTimeout(() => {
      this.#afterScan = null;
      this.#check();
    }, AFTER_SCAN_MS);
  }

  dispose() {
    this.#disposed = true;
    if (this.#timer) clearInterval(this.#timer);
    if (this.#afterScan) clearTimeout(this.#afterScan);
  }

  #check() {
    this.refreshIfScanned().catch((error) =>
      log.warn(`could not read the library: ${errorMessage(error)}`),
    );
  }

  /** Reads the library again when Navidrome scanned since the last time. */
  async refreshIfScanned(): Promise<void> {
    if (!this.config.navidrome || this.#disposed) return;
    const { scanStatus } = await subsonicRequest(
      this.config.navidrome,
      "getScanStatus",
    );
    const status = (scanStatus ?? {}) as {
      scanning?: boolean;
      lastScan?: string;
      count?: number;
    };
    if (this.#disposed) return;
    if (status.scanning) {
      this.scanStarted();
      return;
    }
    const scan = `${status.lastScan ?? ""}/${status.count ?? ""}`;
    if (this.#state("scan") === scan) return;
    await this.refresh();
    if (!this.#disposed) this.#setState("scan", scan);
  }

  /** Reads every song, page by page, then drops the ones that are gone. */
  refresh(): Promise<void> {
    this.#refreshing ??= this.#refresh().finally(() => {
      this.#refreshing = null;
    });
    return this.#refreshing;
  }

  async #refresh() {
    const { navidrome } = this.config;
    if (!navidrome) return;
    // Rows written from here on, also by `find`, survive the clean-up.
    const started = Date.now();
    const seen = new Set<string>();
    for (let offset = 0; ; offset += PAGE_SIZE) {
      // Navidrome lists everything for a quoted empty query.
      const songs = await this.#search('""', PAGE_SIZE, offset);
      if (this.#disposed) return;
      const known = seen.size;
      for (const song of songs) seen.add(String(song.id));
      if (seen.size === known) break;
      this.#store(songs);
    }
    this.db
      .query("DELETE FROM library_songs WHERE updated_at < ?")
      .run(started);
    this.revision++;
    log.info(`${seen.size} library songs`);
    this.onRefresh?.();
  }

  async #search(
    query: string,
    count: number,
    offset = 0,
  ): Promise<SubsonicSong[]> {
    if (!this.config.navidrome) return [];
    const body = await subsonicRequest(this.config.navidrome, "search3", {
      query,
      artistCount: "0",
      albumCount: "0",
      songCount: String(count),
      songOffset: String(offset),
    });
    const result = body.searchResult3 as { song?: SubsonicSong[] } | undefined;
    return Array.isArray(result?.song) ? result.song : [];
  }

  #store(songs: SubsonicSong[]) {
    const insert = this.db.query(
      `INSERT OR REPLACE INTO library_songs
         (id, song_key, album_key, duration, size, suffix, updated_at,
          album_id, artists, track, disc)
       VALUES (?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?)`,
    );
    const clear = this.db.query("DELETE FROM library_isrcs WHERE song_id = ?");
    const code = this.db.query(
      "INSERT OR IGNORE INTO library_isrcs (isrc, song_id) VALUES (?, ?)",
    );
    const text = (value: unknown) => (typeof value === "string" ? value : null);
    const number = (value: unknown) =>
      typeof value === "number" && Number.isFinite(value) ? value : null;
    const now = Date.now();
    this.db.transaction(() => {
      for (const song of songs) {
        const id = text(song.id);
        if (!id) continue;
        insert.run(
          id,
          songKey(text(song.title), text(song.artist)),
          normalizeName(text(song.album)),
          number(song.duration),
          number(song.size),
          text(song.suffix)?.toLowerCase() ?? null,
          now,
          text(song.albumId),
          JSON.stringify(artistsOf(song)),
          number(song.track),
          number(song.discNumber),
        );
        clear.run(id);
        // OpenSubsonic lists them; older answers hold one string.
        for (const value of [song.isrc].flat()) {
          const isrc = normalizeIsrc(value);
          if (isrc) code.run(isrc, id);
        }
      }
    })();
    this.revision++;
  }

  /** Every song, with what tells its artists and album in a source. */
  songs(): LibrarySong[] {
    const isrcs = new Map<string, string[]>();
    for (const { song_id, isrc } of this.db
      .query("SELECT song_id, isrc FROM library_isrcs")
      .all() as { song_id: string; isrc: string }[]) {
      isrcs.set(song_id, [...(isrcs.get(song_id) ?? []), isrc]);
    }
    const rows = this.db
      .query(
        `SELECT id, song_key AS key, duration, album_id AS albumId,
           album_key AS albumKey, artists, track, disc
         FROM library_songs ORDER BY id`,
      )
      .all() as (Omit<LibrarySong, "artists" | "isrcs"> & {
      artists: string;
    })[];
    return rows.map((row) => ({
      ...row,
      artists: JSON.parse(row.artists) as LibraryArtist[],
      isrcs: isrcs.get(row.id) ?? [],
    }));
  }

  /** The library song a source's song is, or null. */
  match(song: SongQuery): string | null {
    if (!this.configured) return null;
    const isrc = normalizeIsrc(song.isrc);
    if (isrc) {
      const rows = this.db
        .query(
          `SELECT s.* FROM library_songs s JOIN library_isrcs i ON i.song_id = s.id
           WHERE i.isrc = ? ORDER BY s.id`,
        )
        .all(isrc) as SongRow[];
      const found = preferAlbum(rows, song.album);
      if (found) return found.id;
    }
    const rows = this.#byKey(song).filter((row) =>
      sameDuration(row.duration, song.durationSec),
    );
    return preferAlbum(rows, song.album)?.id ?? null;
  }

  /** Whether the library has as many songs of the album as it holds. */
  hasAlbum(album: {
    title: string;
    artist: string | null;
    trackCount: number | null;
  }): boolean {
    const title = normalizeName(album.title);
    const artist = normalizeName(album.artist);
    if (!this.configured || !title || !artist || !album.trackCount) {
      return false;
    }
    const { count } = this.db
      .query(
        `SELECT COUNT(DISTINCT song_key) AS count FROM library_songs
         WHERE album_key = ? AND substr(song_key, instr(song_key, char(10)) + 1) = ?`,
      )
      .get(title, artist) as { count: number };
    return count >= album.trackCount;
  }

  /** Whether the library still has the song. */
  has(id: string): boolean {
    return (
      this.db.query("SELECT 1 FROM library_songs WHERE id = ?").get(id) !== null
    );
  }

  /**
   * The library song a file became, asking Navidrome for its title so a new
   * song is found without reading the whole library again.
   */
  async findFile(file: FileQuery): Promise<string | null> {
    if (!this.configured) return null;
    if (file.title.trim()) this.#store(await this.#search(file.title, 100));
    const found = pickFile(this.#byKey(file), file);
    if (found) return found.id;
    // Tags this server could not write differ from the names it knows.
    const sized = this.db
      .query(
        "SELECT * FROM library_songs WHERE size = ? AND suffix = ? ORDER BY id LIMIT 2",
      )
      .all(file.sizeBytes, file.suffix.toLowerCase()) as SongRow[];
    return sized.length === 1 ? sized[0].id : null;
  }

  #byKey(song: SongQuery): SongRow[] {
    const key = songKey(song.title, song.artist);
    if (!key) return [];
    return this.db
      .query("SELECT * FROM library_songs WHERE song_key = ? ORDER BY id")
      .all(key) as SongRow[];
  }

  #state(key: string): string | null {
    const row = this.db
      .query("SELECT value FROM library_index_state WHERE key = ?")
      .get(key) as { value: string } | null;
    return row?.value ?? null;
  }

  #setState(key: string, value: string) {
    this.db
      .query(
        "INSERT OR REPLACE INTO library_index_state (key, value) VALUES (?, ?)",
      )
      .run(key, value);
  }
}

/** A song's artists; servers without OpenSubsonic name one. */
function artistsOf(song: SubsonicSong): LibraryArtist[] {
  const listed = Array.isArray(song.artists)
    ? song.artists
    : [{ id: song.artistId, name: song.artist }];
  return listed.flatMap((artist: Record<string, unknown> | null) =>
    typeof artist?.id === "string" && artist.id
      ? [
          {
            id: artist.id,
            name: typeof artist.name === "string" ? artist.name : "",
          },
        ]
      : [],
  );
}

/** The song a file became, of those with its title and artist. */
function pickFile(rows: SongRow[], file: FileQuery): SongRow | undefined {
  const named = rows.filter(
    (row) =>
      row.duration === null ||
      file.durationSec === null ||
      sameDuration(row.duration, file.durationSec),
  );
  return (
    named.find(
      (row) =>
        row.size === file.sizeBytes && row.suffix === file.suffix.toLowerCase(),
    ) ?? preferAlbum(named, file.album)
  );
}

/** The song a file became among those a client offers, or null. */
export function pickOffered(
  songs: OfferedSong[],
  file: FileQuery,
): string | null {
  const key = songKey(file.title, file.artist);
  if (!key) return null;
  const rows = songs
    .filter((song) => songKey(song.title, song.artist) === key)
    .map((song) => ({
      id: song.id,
      album_key: normalizeName(song.album),
      duration: song.durationSec,
      size: song.sizeBytes || null,
      suffix: song.suffix.toLowerCase() || null,
    }));
  return pickFile(rows, file)?.id ?? null;
}

/** The song on the same album, else the first (rows come by ID). */
function preferAlbum(
  rows: SongRow[],
  album: string | null | undefined,
): SongRow | undefined {
  const key = normalizeName(album);
  return (key && rows.find((row) => row.album_key === key)) || rows[0];
}
