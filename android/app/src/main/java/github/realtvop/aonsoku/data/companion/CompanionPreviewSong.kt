package github.realtvop.aonsoku.data.companion

import github.realtvop.aonsoku.data.image.CoverArt
import github.realtvop.aonsoku.data.model.Song
import github.realtvop.aonsoku.plugins.audio.QueueSong
import github.realtvop.aonsoku.plugins.data.CompanionPreviewIds
import github.realtvop.aonsoku.sdk.generated.CompanionDiscoveryResult
import github.realtvop.aonsoku.sdk.generated.CompanionItemType
import kotlin.math.roundToInt

/**
 * Companion previews play as ordinary queue songs through the core's Queue
 * and Playback RPCs, as songs of the shared preview-song scheme
 * ([CompanionPreviewIds], the mirror of `preview-song.ts`). Neither ID holds
 * the Companion address or token: the core adds them when it hands the
 * player the stream, and [CompanionRepository] when it loads artwork.
 */
object CompanionPreviewSong {
    /**
     * A preview as a song the player can queue: untagged (so ReplayGain uses
     * its default gain). [duration] is in
     * seconds; null or unknown leaves it at 0, and the player then shows the
     * length the stream reports.
     */
    fun song(
        mediaPath: String,
        title: String,
        artist: String? = null,
        artistId: String? = null,
        album: String? = null,
        albumId: String? = null,
        duration: Double? = null,
        artworkPath: String? = null,
    ): Song = Song(
        id = CompanionPreviewIds.songId(mediaPath),
        title = title,
        album = album.orEmpty(),
        albumId = albumId,
        artist = artist.orEmpty(),
        artistId = artistId,
        coverArt = CompanionPreviewIds.coverArtId(artworkPath),
        duration = duration?.takeIf { it.isFinite() && it > 0 }?.roundToInt() ?: 0,
    )
}

/**
 * A Companion preview rather than a song of the library: it has no favorite
 * or download, its album and artist are the source's
 * ([CompanionPreviewIds.itemPage]), and it stays on this device, where only a
 * source's song ([CompanionPreviewIds.item]) enters the play history.
 */
val Song.isCompanionPreview: Boolean get() = CompanionPreviewIds.isPreviewId(id)

val QueueSong.isCompanionPreview: Boolean get() = CompanionPreviewIds.isPreviewId(id)

/**
 * Artwork of a Companion path (a result's `artworkUrl`, a server path or a
 * provider URL) for `CoverImage`: it loads through the device's Companion
 * connection and is kept in memory only, never in the cover cache.
 */
fun companionCoverArt(path: String?): CoverArt = CoverArt(CompanionPreviewIds.coverArtId(path))

/** The result's artwork, for `CoverImage`. */
val CompanionDiscoveryResult.coverArt: CoverArt get() = companionCoverArt(artworkUrl)

/** The result as a preview song, when it can play at once; null otherwise. */
val CompanionDiscoveryResult.previewSong: Song?
    get() {
        val path = previewPath?.takeIf { it.isNotEmpty() } ?: return null
        if (!supportsInstantPreview) return null
        return CompanionPreviewSong.song(
            mediaPath = path,
            title = title,
            artist = artist,
            artistId = CompanionPreviewIds.itemId(provider, "artist", artistId),
            album = album,
            albumId = CompanionPreviewIds.itemId(provider, "album", albumId),
            duration = durationSec,
            artworkPath = artworkUrl,
        )
    }

/**
 * What a Companion page plays as the main player's queue
 * (`PlayerController.playCompanionPreviews`): the songs that can play, in
 * page order and each once, the library's own copy where it has one
 * ([CompanionLibraryState.list]). [title] names the queue (the search, the
 * section, the provider page); the screens fall back to `sidebar.companion`.
 */
data class CompanionPreviewList(
    val songs: List<Song> = emptyList(),
    val title: String? = null,
) {
    /** Where the song of [songId] is in the list; -1 when it is not. */
    fun indexOf(songId: String): Int = songs.indexOfFirst { it.id == songId }
}

/** The playable tracks of a station page (`stationNext`), as the station plays them. */
fun stationPreviews(tracks: List<CompanionDiscoveryResult>): List<Pair<CompanionDiscoveryResult, Song>> =
    tracks.mapNotNull { track ->
        if (track.type != CompanionItemType.Track) return@mapNotNull null
        track.previewSong?.let { track to it }
    }
