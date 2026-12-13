import { Effect, Schema } from "effect";
import { HostError } from "../host/index.ts";
import { createSearchKeys } from "./search-index.ts";
import { CoreSqlClient, statement } from "./sql-client.ts";

const libraryDdl = [
  `CREATE TABLE IF NOT EXISTS albums (
    id TEXT PRIMARY KEY NOT NULL, name TEXT NOT NULL, artist TEXT NOT NULL,
    artistId TEXT, coverArt TEXT, songCount INTEGER NOT NULL DEFAULT 0,
    duration INTEGER NOT NULL DEFAULT 0, year INTEGER, genre TEXT, created TEXT,
    played TEXT, playCount INTEGER, starred TEXT, starredAt INTEGER
  )`,
  `CREATE TABLE IF NOT EXISTS artists (
    id TEXT PRIMARY KEY NOT NULL, name TEXT NOT NULL,
    albumCount INTEGER NOT NULL DEFAULT 0, coverArt TEXT, artistImageUrl TEXT,
    starred TEXT, starredAt INTEGER, musicBrainzId TEXT, sortName TEXT
  )`,
  `CREATE TABLE IF NOT EXISTS songs (
    id TEXT PRIMARY KEY NOT NULL, parent TEXT, title TEXT NOT NULL, album TEXT,
    artist TEXT, track INTEGER, year INTEGER, genre TEXT, coverArt TEXT,
    size INTEGER, contentType TEXT, suffix TEXT, duration INTEGER NOT NULL DEFAULT 0,
    bitRate INTEGER, path TEXT, playCount INTEGER, discNumber INTEGER, created TEXT,
    albumId TEXT, artistId TEXT, played TEXT, starred TEXT, starredAt INTEGER,
    playedAt INTEGER, bpm INTEGER, comment TEXT, sortName TEXT, mediaType TEXT,
    musicBrainzId TEXT, genresJson TEXT, replayGainJson TEXT
  )`,
  `CREATE TABLE IF NOT EXISTS playlists (
    id TEXT PRIMARY KEY NOT NULL, name TEXT NOT NULL, comment TEXT,
    songCount INTEGER NOT NULL DEFAULT 0, duration INTEGER NOT NULL DEFAULT 0,
    isPublic INTEGER NOT NULL DEFAULT 0, owner TEXT, created TEXT, changed TEXT,
    coverArt TEXT, starred TEXT, starredAt INTEGER
  )`,
  `CREATE TABLE IF NOT EXISTS playlist_songs (
    playlistId TEXT NOT NULL, position INTEGER NOT NULL, songId TEXT NOT NULL,
    songJson TEXT NOT NULL,
    PRIMARY KEY (playlistId, position),
    FOREIGN KEY (playlistId) REFERENCES playlists(id) ON DELETE CASCADE
  )`,
  `CREATE TABLE IF NOT EXISTS genres (
    value TEXT PRIMARY KEY NOT NULL, songCount INTEGER, albumCount INTEGER
  )`,
  `CREATE TABLE IF NOT EXISTS lyrics (
    songId TEXT PRIMARY KEY NOT NULL, content TEXT NOT NULL, synced INTEGER,
    cachedAt INTEGER NOT NULL, lastAccessedAt INTEGER NOT NULL
  )`,
  `CREATE TABLE IF NOT EXISTS cache_meta (
    key TEXT PRIMARY KEY NOT NULL, id TEXT NOT NULL, type TEXT NOT NULL,
    source TEXT NOT NULL, triggersJson TEXT, coverSize TEXT, sizeBytes INTEGER NOT NULL,
    cachedAt INTEGER NOT NULL, lastAccessedAt INTEGER NOT NULL, removedFromServer INTEGER
  )`,
  `CREATE TABLE IF NOT EXISTS sync_state (
    key TEXT PRIMARY KEY NOT NULL, lastSyncedAt INTEGER, phase TEXT, checkpointJson TEXT
  )`,
  `CREATE TABLE IF NOT EXISTS kv_snapshots (
    key TEXT NOT NULL, primaryServerUrl TEXT NOT NULL, username TEXT NOT NULL,
    value TEXT NOT NULL, updatedAt INTEGER NOT NULL,
    PRIMARY KEY (key, primaryServerUrl, username)
  )`,
  "CREATE INDEX IF NOT EXISTS core_albums_name ON albums(name COLLATE NOCASE)",
  "CREATE INDEX IF NOT EXISTS core_albums_artistId ON albums(artistId)",
  "CREATE INDEX IF NOT EXISTS core_albums_year ON albums(year)",
  "CREATE INDEX IF NOT EXISTS core_albums_genre ON albums(genre)",
  "CREATE INDEX IF NOT EXISTS core_albums_starredAt ON albums(starredAt)",
  "CREATE INDEX IF NOT EXISTS core_albums_created ON albums(created)",
  "CREATE INDEX IF NOT EXISTS core_artists_name ON artists(name COLLATE NOCASE)",
  "CREATE INDEX IF NOT EXISTS core_artists_starredAt ON artists(starredAt)",
  "CREATE INDEX IF NOT EXISTS core_songs_title ON songs(title COLLATE NOCASE)",
  "CREATE INDEX IF NOT EXISTS core_songs_albumId ON songs(albumId)",
  "CREATE INDEX IF NOT EXISTS core_songs_artistId ON songs(artistId)",
  "CREATE INDEX IF NOT EXISTS core_songs_starredAt ON songs(starredAt)",
  "CREATE INDEX IF NOT EXISTS core_songs_playCount ON songs(playCount)",
  "CREATE INDEX IF NOT EXISTS core_songs_playedAt ON songs(playedAt)",
  "CREATE INDEX IF NOT EXISTS core_playlists_name ON playlists(name COLLATE NOCASE)",
  "CREATE INDEX IF NOT EXISTS core_playlists_starredAt ON playlists(starredAt)",
  "CREATE INDEX IF NOT EXISTS core_cache_meta_id ON cache_meta(id)",
  "CREATE INDEX IF NOT EXISTS core_cache_meta_type ON cache_meta(type)",
  "CREATE INDEX IF NOT EXISTS core_cache_meta_source ON cache_meta(source)",
  "CREATE INDEX IF NOT EXISTS core_cache_meta_cachedAt ON cache_meta(cachedAt)",
  "CREATE INDEX IF NOT EXISTS core_cache_meta_lastAccessedAt ON cache_meta(lastAccessedAt)",
].map((ddl) => statement(ddl));

const legacyMarker = "migration.native-library.v1";
const notMigrated = `NOT EXISTS (
  SELECT 1 FROM kv_snapshots WHERE key = ? AND primaryServerUrl = '' AND username = ''
)`;

const playlistColumns =
  "id, name, comment, songCount, duration, isPublic, owner, created, changed, coverArt, starred, starredAt";

// All identifiers below are fixed to the Room/GRDB schema. The copy runs once,
// keeping existing unified rows and leaving the native tables intact.
const nativeCopies = [
  [
    "album",
    "albums",
    "id, name, artist, artistId, coverArt, songCount, duration, year, genre, created, played, playCount, starred, starredAt",
  ],
  [
    "artist",
    "artists",
    "id, name, albumCount, coverArt, artistImageUrl, starred, starredAt, musicBrainzId, sortName",
  ],
  [
    "song",
    "songs",
    "id, parent, title, album, artist, track, year, genre, coverArt, size, contentType, suffix, duration, bitRate, path, playCount, discNumber, created, albumId, artistId, played, starred, starredAt, playedAt, bpm, comment, sortName, mediaType, musicBrainzId, genresJson, replayGainJson",
  ],
  ["playlist", "playlists", playlistColumns],
  ["playlistDetail", "playlists", playlistColumns],
  ["genre", "genres", "value, songCount, albumCount"],
  [
    "cacheMeta",
    "cache_meta",
    "key, id, type, source, triggersJson, coverSize, sizeBytes, cachedAt, lastAccessedAt, removedFromServer",
  ],
  ["syncState", "sync_state", "key, lastSyncedAt, phase, checkpointJson"],
] as const;

const legacyDetail = Schema.Struct({
  rowId: Schema.String,
  id: Schema.String,
  chunk: Schema.String,
  chars: Schema.Int,
});

const chunkChars = 32_768;
const maxEntryChars = 1_048_576;
const maxBatchChars = 262_144;
const maxBatchEntries = 128;
const stagingTable = "legacy_playlist_entries";

class InvalidPlaylistJson extends Error {}

// SQLite substr offsets count Unicode characters. Inside each slice, scan
// UTF-16 indices so slicing preserves the exact entry text across boundaries.
class LegacyPlaylistDecoder {
  private state: "start" | "first" | "entry" | "end" = "start";
  private parts: string[] = [];
  private chars = 0;
  private depth = 0;
  private quoted = false;
  private escaped = false;
  private position = 0;

  *read(chunk: string) {
    let start = 0;
    for (let index = 0; index < chunk.length; index++) {
      const char = chunk[index];
      if (this.quoted) {
        if (this.escaped) this.escaped = false;
        else if (char === "\\") this.escaped = true;
        else if (char === '"') this.quoted = false;
        continue;
      }
      const whitespace =
        char === " " || char === "\r" || char === "\n" || char === "\t";
      if (
        this.state === "start" ||
        this.state === "end" ||
        this.state === "first"
      ) {
        if (whitespace) continue;
        if (this.state === "start") {
          if (char !== "[") throw new InvalidPlaylistJson();
          this.state = "first";
          continue;
        }
        if (this.state === "end") throw new InvalidPlaylistJson();
        if (char === "]") {
          this.state = "end";
          continue;
        }
        start = index;
        this.state = "entry";
      }
      if (this.depth === 0 && (char === "," || char === "]")) {
        this.append(chunk.slice(start, index));
        const entry = this.takeEntry();
        if (entry) yield { position: this.position, ...entry };
        this.position++;
        start = index + 1;
        if (char === "]") this.state = "end";
      } else if (char === '"') this.quoted = true;
      else if (char === "{" || char === "[") this.depth++;
      else if (char === "}" || char === "]") this.depth--;
    }
    if (this.state === "entry") this.append(chunk.slice(start));
  }

  private append(part: string) {
    this.chars += part.length;
    if (this.chars > maxEntryChars) throw new InvalidPlaylistJson();
    if (part) this.parts.push(part);
  }

  private takeEntry() {
    let entry: unknown;
    try {
      entry = JSON.parse(this.parts.join(""));
    } catch {
      throw new InvalidPlaylistJson();
    }
    this.parts = [];
    this.chars = 0;
    const id =
      entry && typeof entry === "object" && "id" in entry ? entry.id : null;
    if (typeof id !== "string" && typeof id !== "number") return null;
    return { songId: String(id), songJson: JSON.stringify(entry) };
  }

  finish() {
    if (this.state !== "end") throw new InvalidPlaylistJson();
  }
}

function migrateLegacyPlaylist(
  sql: CoreSqlClient["Service"],
  detail: typeof legacyDetail.Type,
) {
  return Effect.gen(function* () {
    const decoder = new LegacyPlaylistDecoder();
    let batch: ReturnType<typeof statement>[] = [];
    let batchChars = 0;
    const flush = () => {
      const pending = batch;
      batch = [];
      batchChars = 0;
      return sql.transaction(pending);
    };

    try {
      let chunk = detail.chunk;
      for (let offset = 1; ; ) {
        for (const { position, songId, songJson } of decoder.read(chunk)) {
          const chars = songJson.length + songId.length;
          if (
            batch.length &&
            (batch.length >= maxBatchEntries ||
              batchChars + chars > maxBatchChars)
          ) {
            yield* flush();
          }
          batch.push(
            statement(
              `INSERT INTO ${stagingTable} (position, songId, songJson) VALUES (?, ?, ?)`,
              position,
              songId,
              songJson,
            ),
          );
          batchChars += chars;
        }
        offset += chunkChars;
        if (offset > detail.chars) break;
        const [next] = yield* sql.query(
          statement(
            "SELECT substr(entriesJson, ?, ?) AS chunk FROM playlistDetail WHERE rowid = CAST(? AS INTEGER)",
            offset,
            chunkChars,
            detail.rowId,
          ),
          Schema.Struct({ chunk: Schema.String }),
        );
        if (!next || !next.chunk)
          return yield* new HostError({ kind: "other" });
        chunk = next.chunk;
      }
      decoder.finish();
    } catch (error) {
      if (!(error instanceof InvalidPlaylistJson)) throw error;
      // Incomplete or malformed legacy JSON must not publish a valid prefix.
      yield* sql.execute(statement(`DELETE FROM ${stagingTable}`));
      return;
    }

    if (batch.length) yield* flush();
    yield* sql.transaction([
      statement(
        `INSERT OR IGNORE INTO playlist_songs (playlistId, position, songId, songJson)
         SELECT ?, position, songId, songJson FROM ${stagingTable} WHERE ${notMigrated}`,
        detail.id,
        legacyMarker,
      ),
      statement(`DELETE FROM ${stagingTable}`),
    ]);
  });
}

function migrateLegacyPlaylists(sql: CoreSqlClient["Service"]) {
  return Effect.gen(function* () {
    // Only a fully decoded playlist is published. After interruption, replay
    // committed playlists by position and discard the unfinished staging rows.
    yield* sql.transaction([
      statement(`CREATE TABLE IF NOT EXISTS ${stagingTable} (
        position INTEGER PRIMARY KEY, songId TEXT NOT NULL, songJson TEXT NOT NULL
      )`),
      statement(`DELETE FROM ${stagingTable}`),
    ]);
    let cursor: string | undefined;
    while (true) {
      const [detail] = yield* sql.query(
        statement(
          `SELECT CAST(rowid AS TEXT) AS rowId, id, substr(entriesJson, 1, ?) AS chunk,
          length(entriesJson) AS chars FROM playlistDetail
          ${cursor === undefined ? "" : "WHERE rowid > CAST(? AS INTEGER)"}
          ORDER BY rowid LIMIT 1`,
          chunkChars,
          ...(cursor === undefined ? [] : [cursor]),
        ),
        legacyDetail,
      );
      if (!detail) break;
      yield* migrateLegacyPlaylist(sql, detail);
      cursor = detail.rowId;
    }
  });
}

export const migrateLibrarySchema = Effect.gen(function* () {
  const sql = yield* CoreSqlClient;
  const tables = yield* sql.query(
    statement("SELECT name FROM sqlite_master WHERE type = ?", "table"),
    Schema.Struct({ name: Schema.String }),
  );
  const names = new Set(tables.map(({ name }) => name));
  yield* sql.execute(createSearchKeys);
  if (names.has("kv_snapshots")) {
    const migrated = yield* sql.query(
      statement(
        `SELECT key FROM kv_snapshots WHERE key = ? AND primaryServerUrl = '' AND username = ''`,
        legacyMarker,
      ),
      Schema.Struct({ key: Schema.String }),
    );
    if (migrated.length) return;
  }

  const copies = nativeCopies.flatMap(([from, to, columns]) =>
    names.has(from)
      ? [
          statement(
            `INSERT OR IGNORE INTO ${to} (${columns}) SELECT ${columns} FROM ${from} WHERE ${notMigrated}`,
            legacyMarker,
          ),
        ]
      : [],
  );
  const home = names.has("preferences")
    ? [
        statement(
          `INSERT OR IGNORE INTO kv_snapshots (key, primaryServerUrl, username, value, updatedAt)
         SELECT ?, '', '', value, updatedAt FROM preferences WHERE key = ? AND ${notMigrated}`,
          "home.snapshot.v1.legacy",
          "home.snapshot.v1",
          legacyMarker,
        ),
      ]
    : [];

  yield* sql.transaction([...libraryDdl, ...copies, ...home]);
  if (names.has("playlistDetail")) yield* migrateLegacyPlaylists(sql);
  yield* sql.transaction([
    ...(names.has("playlistDetail")
      ? [statement(`DROP TABLE ${stagingTable}`)]
      : []),
    statement(
      `INSERT OR IGNORE INTO kv_snapshots (key, primaryServerUrl, username, value, updatedAt)
       VALUES (?, '', '', '', 0)`,
      legacyMarker,
    ),
  ]);
});
