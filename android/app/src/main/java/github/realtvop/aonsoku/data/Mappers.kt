package github.realtvop.aonsoku.data

import android.net.Uri
import github.realtvop.aonsoku.data.api.SubsonicJson
import github.realtvop.aonsoku.data.model.Album
import github.realtvop.aonsoku.data.model.Artist
import github.realtvop.aonsoku.data.model.Genre
import github.realtvop.aonsoku.data.model.NamedItem
import github.realtvop.aonsoku.data.model.Playlist
import github.realtvop.aonsoku.data.model.ReplayGain
import github.realtvop.aonsoku.data.model.Song
import github.realtvop.aonsoku.plugins.audio.QueueSong
import github.realtvop.aonsoku.plugins.data.CompanionPreviewIds
import kotlinx.serialization.builtins.ListSerializer

private val json get() = SubsonicJson.json

private val ISO_TIMESTAMP = Regex(
    """^(\d{4})-(\d{2})-(\d{2})[T ](\d{2}):(\d{2}):(\d{2})(?:\.(\d{1,9}))?(Z|[+-]\d{2}:?\d{2})?$""",
)

/**
 * Epoch milliseconds of an ISO-8601 server timestamp, or null when it cannot
 * be parsed. Timestamps without an offset are read as UTC. Implemented without
 * `java.time`, which is unavailable below API 26.
 */
fun parseIsoTimestamp(value: String?): Long? {
    val match = ISO_TIMESTAMP.matchEntire(value?.trim().orEmpty()) ?: return null
    val (year, month, day, hour, minute, second, fraction, zone) = match.destructured
    val calendar = java.util.Calendar.getInstance(java.util.TimeZone.getTimeZone("UTC"))
    calendar.clear()
    calendar.isLenient = false
    return runCatching {
        calendar.set(
            year.toInt(),
            month.toInt() - 1,
            day.toInt(),
            hour.toInt(),
            minute.toInt(),
            second.toInt(),
        )
        val millis = fraction.padEnd(3, '0').take(3).toIntOrNull() ?: 0
        val offsetMinutes = if (zone.isEmpty() || zone == "Z") {
            0
        } else {
            val digits = zone.drop(1).replace(":", "")
            val total = digits.take(2).toInt() * 60 + digits.drop(2).toInt()
            if (zone.startsWith("-")) -total else total
        }
        calendar.timeInMillis + millis - offsetMinutes * 60_000L
    }.getOrNull()
}

/** ISO-8601 UTC timestamp in the format Subsonic servers use. */
fun formatIsoTimestamp(epochMillis: Long): String =
    java.text.SimpleDateFormat("yyyy-MM-dd'T'HH:mm:ss'Z'", java.util.Locale.US).apply {
        timeZone = java.util.TimeZone.getTimeZone("UTC")
    }.format(java.util.Date(epochMillis))

/** Cover art id for a song, honoring the "always use album covers" preference. */
fun Song.coverArtId(useAlbumCover: Boolean): String? =
    if (useAlbumCover && !albumId.isNullOrEmpty()) {
        albumId
    } else {
        // A Companion preview's album ID leads to a page and is no cover.
        coverArt ?: albumId?.takeUnless(CompanionPreviewIds::isPreviewId)
    }

/**
 * Converts a song into the queue representation of the native playback
 * service. The stream URL stays symbolic (`aonsoku-media://stream`); the
 * service resolves it against the stored credentials or a cached file.
 */
fun Song.toQueueSong(useAlbumCover: Boolean = false): QueueSong = QueueSong(
    id = id,
    title = title,
    artist = artistLabel,
    artistId = artistId,
    album = album.orEmpty(),
    albumId = albumId,
    duration = duration.toDouble(),
    coverArtId = coverArtId(useAlbumCover),
    streamUrl = Uri.Builder()
        .scheme("aonsoku-media")
        .authority("stream")
        .appendQueryParameter("id", id)
        .build()
        .toString(),
    cachedFileUri = null,
)

/** Minimal song for queue entries whose full metadata is not loaded yet. */
fun QueueSong.toSong(): Song = Song(
    id = id,
    title = title,
    artist = artist,
    artistId = artistId,
    album = album,
    albumId = albumId,
    duration = duration.toInt(),
    coverArt = coverArtId,
)
