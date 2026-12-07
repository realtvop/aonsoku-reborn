import type { SqlStatement } from "../host/index.ts";
import type {
  SubsonicAlbum,
  SubsonicArtist,
  SubsonicPlaylist,
  SubsonicPlaylistDetail,
  SubsonicSong,
  SubsonicSearchResult,
} from "../subsonic/models.ts";
import { timestamp } from "../subsonic/response.ts";
import { statement } from "./sql-client.ts";

// The framework SQLite on older Android releases has no UPSERT syntax.
function upsert(
  table: string,
  columnList: string,
  preserveFavorite: boolean,
  id: string,
  ...values: readonly (string | number | boolean | null)[]
): SqlStatement[] {
  const columns = columnList.split(", ");
  const assignments = columns
    .slice(1)
    .map((column) =>
      preserveFavorite && (column === "starred" || column === "starredAt")
        ? `${column}=COALESCE(?, ${column})`
        : `${column}=?`,
    );
  return [
    statement(
      `INSERT OR IGNORE INTO ${table} (${columnList}) VALUES (${columns.map(() => "?").join(", ")})`,
      id,
      ...values,
    ),
    statement(
      `UPDATE ${table} SET ${assignments.join(", ")} WHERE id = ?`,
      ...values,
      id,
    ),
  ];
}

export function saveAlbum(album: SubsonicAlbum, favorite = false) {
  return upsert(
    "albums",
    "id, name, artist, artistId, coverArt, songCount, duration, year, genre, created, played, playCount, starred, starredAt",
    true,
    album.id,
    album.name,
    album.artist,
    album.artistId,
    album.coverArt,
    album.songCount,
    album.duration,
    album.year,
    album.genre,
    album.created,
    album.played,
    album.playCount,
    album.starred,
    starTime(album.starred, favorite),
  );
}

export function saveArtist(artist: SubsonicArtist, favorite = false) {
  return upsert(
    "artists",
    "id, name, albumCount, coverArt, artistImageUrl, starred, starredAt, musicBrainzId, sortName",
    true,
    artist.id,
    artist.name,
    artist.albumCount,
    artist.coverArt,
    artist.artistImageUrl,
    artist.starred,
    starTime(artist.starred, favorite),
    artist.musicBrainzId ?? null,
    artist.sortName ?? null,
  );
}

export function saveSong(song: SubsonicSong, favorite = false) {
  return upsert(
    "songs",
    "id, parent, title, album, artist, track, year, genre, coverArt, size, contentType, suffix, duration, bitRate, path, playCount, discNumber, created, albumId, artistId, played, starred, starredAt, playedAt, bpm, comment, sortName, mediaType, musicBrainzId, genresJson, replayGainJson",
    true,
    song.id,
    song.parent ?? null,
    song.title,
    song.album,
    song.artist,
    song.track,
    song.year,
    song.genre,
    song.coverArt,
    song.size,
    song.contentType,
    song.suffix,
    song.duration,
    song.bitRate,
    song.path,
    song.playCount,
    song.discNumber,
    song.created,
    song.albumId,
    song.artistId,
    song.played,
    song.starred,
    starTime(song.starred, favorite),
    song.playedAt ?? timestamp(song.played),
    song.bpm ?? null,
    song.comment ?? null,
    song.sortName ?? null,
    song.mediaType ?? null,
    song.musicBrainzId ?? null,
    song.genresJson ?? null,
    song.replayGainJson ?? null,
  );
}

function starTime(starred: string | null, favorite: boolean) {
  return timestamp(starred) ?? (favorite ? 0 : null);
}

export function savePlaylist(playlist: SubsonicPlaylist) {
  return upsert(
    "playlists",
    "id, name, comment, songCount, duration, isPublic, owner, created, changed, coverArt, starred, starredAt",
    false,
    playlist.id,
    playlist.name,
    playlist.comment,
    playlist.songCount,
    playlist.duration,
    playlist.isPublic ?? false,
    playlist.owner,
    playlist.created,
    playlist.changed,
    playlist.coverArt,
    playlist.starred,
    timestamp(playlist.starred),
  );
}

export function replaceFavorites(favorites: SubsonicSearchResult) {
  return [
    statement(
      "UPDATE albums SET starred = NULL, starredAt = NULL WHERE starredAt IS NOT NULL",
    ),
    statement(
      "UPDATE artists SET starred = NULL, starredAt = NULL WHERE starredAt IS NOT NULL",
    ),
    statement(
      "UPDATE songs SET starred = NULL, starredAt = NULL WHERE starredAt IS NOT NULL",
    ),
    ...favorites.albums.flatMap((item) => saveAlbum(item, true)),
    ...favorites.artists.flatMap((item) => saveArtist(item, true)),
    ...favorites.songs.flatMap((item) => saveSong(item, true)),
  ];
}

export function insertSongIfAbsent(song: SubsonicSong): SqlStatement {
  return saveSong(song)[0];
}

export function removePlaylist(id: string) {
  return [
    statement("DELETE FROM playlist_songs WHERE playlistId = ?", id),
    statement("DELETE FROM playlists WHERE id = ?", id),
  ];
}

export function savePlaylistDetail({
  playlist,
  songs,
}: SubsonicPlaylistDetail): SqlStatement[] {
  return [
    ...savePlaylist(playlist),
    statement("DELETE FROM playlist_songs WHERE playlistId = ?", playlist.id),
    ...songs.map((song, position) =>
      statement(
        "INSERT INTO playlist_songs (playlistId, position, songId, songJson) VALUES (?, ?, ?, ?)",
        playlist.id,
        position,
        song.id,
        JSON.stringify(song),
      ),
    ),
  ];
}
