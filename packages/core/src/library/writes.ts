import type { SqlStatement } from "../host/index.ts";
import type {
  SubsonicAlbum,
  SubsonicArtist,
  SubsonicPlaylist,
  SubsonicPlaylistDetail,
  SubsonicSong,
} from "../subsonic/models.ts";
import { timestamp } from "../subsonic/response.ts";
import { statement } from "./sql-client.ts";

export function saveAlbum(album: SubsonicAlbum, favorite = false) {
  return statement(
    `INSERT INTO albums (id, name, artist, artistId, coverArt, songCount, duration,
       year, genre, created, played, playCount, starred, starredAt)
     VALUES (?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?)
     ON CONFLICT(id) DO UPDATE SET name=excluded.name, artist=excluded.artist,
       artistId=excluded.artistId, coverArt=excluded.coverArt, songCount=excluded.songCount,
       duration=excluded.duration, year=excluded.year, genre=excluded.genre,
       created=excluded.created, played=excluded.played, playCount=excluded.playCount,
       starred=COALESCE(excluded.starred, albums.starred),
       starredAt=COALESCE(excluded.starredAt, albums.starredAt)`,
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
  return statement(
    `INSERT INTO artists (id, name, albumCount, coverArt, artistImageUrl, starred,
       starredAt, musicBrainzId, sortName)
     VALUES (?, ?, ?, ?, ?, ?, ?, ?, ?)
     ON CONFLICT(id) DO UPDATE SET name=excluded.name, albumCount=excluded.albumCount,
       coverArt=excluded.coverArt, artistImageUrl=excluded.artistImageUrl,
       starred=COALESCE(excluded.starred, artists.starred),
       starredAt=COALESCE(excluded.starredAt, artists.starredAt),
       musicBrainzId=excluded.musicBrainzId, sortName=excluded.sortName`,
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
  return statement(
    `INSERT INTO songs (id, parent, title, album, artist, track, year, genre, coverArt,
       size, contentType, suffix, duration, bitRate, path, playCount, discNumber,
       created, albumId, artistId, played, starred, starredAt, playedAt, bpm, comment,
       sortName, mediaType, musicBrainzId, genresJson, replayGainJson)
     VALUES (?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?)
     ON CONFLICT(id) DO UPDATE SET parent=excluded.parent, title=excluded.title,
       album=excluded.album, artist=excluded.artist, track=excluded.track, year=excluded.year,
       genre=excluded.genre, coverArt=excluded.coverArt, size=excluded.size,
       contentType=excluded.contentType, suffix=excluded.suffix, duration=excluded.duration,
       bitRate=excluded.bitRate, path=excluded.path, playCount=excluded.playCount,
       discNumber=excluded.discNumber, created=excluded.created, albumId=excluded.albumId,
       artistId=excluded.artistId, played=excluded.played,
       starred=COALESCE(excluded.starred, songs.starred),
       starredAt=COALESCE(excluded.starredAt, songs.starredAt),
       playedAt=excluded.playedAt, bpm=excluded.bpm, comment=excluded.comment,
       sortName=excluded.sortName, mediaType=excluded.mediaType,
       musicBrainzId=excluded.musicBrainzId, genresJson=excluded.genresJson,
       replayGainJson=excluded.replayGainJson`,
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

function savePlaylist(playlist: SubsonicPlaylist) {
  return statement(
    `INSERT INTO playlists (id, name, comment, songCount, duration, isPublic,
       owner, created, changed, coverArt, starred, starredAt)
     VALUES (?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?)
     ON CONFLICT(id) DO UPDATE SET name=excluded.name, comment=excluded.comment,
       songCount=excluded.songCount, duration=excluded.duration, isPublic=excluded.isPublic,
       owner=excluded.owner, created=excluded.created, changed=excluded.changed,
       coverArt=excluded.coverArt, starred=excluded.starred, starredAt=excluded.starredAt`,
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
    savePlaylist(playlist),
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
