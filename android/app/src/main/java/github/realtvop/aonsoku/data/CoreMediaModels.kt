package github.realtvop.aonsoku.data

import github.realtvop.aonsoku.data.model.Album
import github.realtvop.aonsoku.data.model.Artist
import github.realtvop.aonsoku.data.model.Genre
import github.realtvop.aonsoku.data.model.NamedItem
import github.realtvop.aonsoku.data.model.Playlist
import github.realtvop.aonsoku.data.model.ReplayGain
import github.realtvop.aonsoku.data.model.Song
import github.realtvop.aonsoku.sdk.generated.LibraryAlbum
import github.realtvop.aonsoku.sdk.generated.LibraryAlbumRecordLabelsItem
import github.realtvop.aonsoku.sdk.generated.LibraryArtist
import github.realtvop.aonsoku.sdk.generated.LibraryGenre
import github.realtvop.aonsoku.sdk.generated.LibraryPlaylist
import github.realtvop.aonsoku.sdk.generated.LibrarySong
import github.realtvop.aonsoku.sdk.generated.SubsonicAlbum
import github.realtvop.aonsoku.sdk.generated.SubsonicArtist
import github.realtvop.aonsoku.sdk.generated.SubsonicPlaylist
import github.realtvop.aonsoku.sdk.generated.SubsonicSong
import kotlinx.serialization.json.Json
import java.text.SimpleDateFormat
import java.util.Date
import java.util.Locale
import java.util.TimeZone

private val mediaJson = Json { ignoreUnknownKeys = true }

private fun starDate(starred: String?, starredAt: Long?): String? =
    starred ?: starredAt?.let { timestamp ->
        SimpleDateFormat("yyyy-MM-dd'T'HH:mm:ss.SSS'Z'", Locale.US).apply {
            timeZone = TimeZone.getTimeZone("UTC")
        }.format(Date(timestamp))
    }

private inline fun <reified T> String?.decodeMedia(): T? =
    this?.let { runCatching { mediaJson.decodeFromString<T>(it) }.getOrNull() }

internal fun LibraryAlbum.toModel(): Album = Album(
    id = id,
    name = rpcName,
    artist = artist,
    artistId = artistId,
    coverArt = coverArt,
    songCount = songCount.toInt(),
    duration = duration.toInt(),
    playCount = playCount?.toInt(),
    created = created,
    starred = starDate(starred, starredAt),
    year = year?.toInt(),
    genre = genre,
    played = played,
    recordLabels = recordLabels?.map { NamedItem(it.rpcName) },
)

internal fun SubsonicAlbum.toModel(): Album = Album(
    id = id,
    name = rpcName,
    artist = artist,
    artistId = artistId,
    coverArt = coverArt,
    songCount = songCount.toInt(),
    duration = duration.toInt(),
    playCount = playCount?.toInt(),
    created = created,
    starred = starred,
    year = year?.toInt(),
    genre = genre,
    played = played,
    recordLabels = recordLabels?.map { NamedItem(it.rpcName) },
)

internal fun LibraryArtist.toModel(): Artist = Artist(
    id = id,
    name = rpcName,
    coverArt = coverArt,
    albumCount = albumCount.toInt(),
    starred = starDate(starred, starredAt),
    artistImageUrl = artistImageUrl,
    musicBrainzId = musicBrainzId,
    sortName = sortName,
)

internal fun SubsonicArtist.toModel(): Artist = Artist(
    id = id,
    name = rpcName,
    coverArt = coverArt,
    albumCount = albumCount.toInt(),
    starred = starred,
    artistImageUrl = artistImageUrl,
    musicBrainzId = musicBrainzId,
    sortName = sortName,
)

internal fun LibrarySong.toModel(): Song = Song(
    id = id,
    parent = parent,
    title = title,
    album = album,
    artist = artist,
    track = track?.toInt(),
    year = year?.toInt(),
    genre = genre,
    coverArt = coverArt,
    size = size,
    contentType = contentType,
    suffix = suffix,
    duration = duration.toInt(),
    bitRate = bitRate?.toInt(),
    path = path,
    playCount = playCount?.toInt(),
    discNumber = discNumber?.toInt(),
    created = created,
    albumId = albumId,
    artistId = artistId,
    played = played,
    bpm = bpm?.toInt(),
    starred = starDate(starred, starredAt),
    comment = comment,
    sortName = sortName,
    mediaType = mediaType,
    musicBrainzId = musicBrainzId,
    genres = genresJson.decodeMedia<List<NamedItem>>(),
    replayGain = replayGainJson.decodeMedia<ReplayGain>(),
)

internal fun SubsonicSong.toModel(): Song = Song(
    id = id,
    parent = parent,
    title = title,
    album = album,
    artist = artist,
    track = track?.toInt(),
    year = year?.toInt(),
    genre = genre,
    coverArt = coverArt,
    size = size,
    contentType = contentType,
    suffix = suffix,
    duration = duration.toInt(),
    bitRate = bitRate?.toInt(),
    path = path,
    playCount = playCount?.toInt(),
    discNumber = discNumber?.toInt(),
    created = created,
    albumId = albumId,
    artistId = artistId,
    played = played,
    bpm = bpm?.toInt(),
    starred = starred,
    comment = comment,
    sortName = sortName,
    mediaType = mediaType,
    musicBrainzId = musicBrainzId,
    genres = genresJson.decodeMedia<List<NamedItem>>(),
    replayGain = replayGainJson.decodeMedia<ReplayGain>(),
)

internal fun LibraryPlaylist.toModel(): Playlist = Playlist(
    id = id,
    name = rpcName,
    comment = comment,
    songCount = songCount.toInt(),
    duration = duration.toInt(),
    isPublic = isPublic,
    owner = owner,
    created = created,
    changed = changed,
    coverArt = coverArt,
    starred = starDate(starred, starredAt),
)

internal fun SubsonicPlaylist.toModel(): Playlist = Playlist(
    id = id,
    name = rpcName,
    comment = comment,
    songCount = songCount.toInt(),
    duration = duration.toInt(),
    isPublic = isPublic ?: false,
    owner = owner,
    created = created,
    changed = changed,
    coverArt = coverArt,
    starred = starred,
)

internal fun LibraryGenre.toModel(): Genre = Genre(
    value = value,
    songCount = songCount?.toInt(),
    albumCount = albumCount?.toInt(),
)

internal fun Song.toCore(): SubsonicSong = SubsonicSong(
    album = album.orEmpty(),
    albumId = albumId,
    artist = artist.orEmpty(),
    artistId = artistId,
    bitRate = bitRate?.toLong(),
    bpm = bpm?.toLong(),
    comment = comment,
    contentType = contentType,
    coverArt = coverArt,
    created = created,
    discNumber = discNumber?.toLong(),
    duration = duration.toLong(),
    genre = genre,
    genresJson = genres?.let { mediaJson.encodeToString(it) },
    id = id,
    mediaType = mediaType,
    musicBrainzId = musicBrainzId,
    parent = parent,
    path = path,
    playCount = playCount?.toLong(),
    played = played,
    replayGainJson = replayGain?.let { mediaJson.encodeToString(it) },
    size = size,
    sortName = sortName,
    starred = starred,
    suffix = suffix,
    title = title,
    track = track?.toLong(),
    year = year?.toLong(),
)

internal fun Album.toCore(): LibraryAlbum = LibraryAlbum(
    artist = artist.orEmpty(),
    artistId = artistId,
    coverArt = coverArt,
    created = created,
    duration = duration.toLong(),
    genre = genre,
    id = id,
    letter = "",
    rpcName = name,
    playCount = playCount?.toLong(),
    played = played,
    recordLabels = recordLabels?.map { LibraryAlbumRecordLabelsItem(it.name) },
    songCount = songCount.toLong(),
    starred = starred,
    starredAt = parseIsoTimestamp(starred),
    year = year?.toLong(),
)
