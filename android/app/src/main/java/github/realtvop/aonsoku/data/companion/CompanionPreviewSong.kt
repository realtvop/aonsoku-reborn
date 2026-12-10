package github.realtvop.aonsoku.data.companion

import github.realtvop.aonsoku.data.image.CoverArt
import github.realtvop.aonsoku.data.model.Song
import github.realtvop.aonsoku.plugins.audio.QueueSong
import github.realtvop.aonsoku.plugins.data.CompanionPreviewIds
import github.realtvop.aonsoku.sdk.generated.CompanionDiscoveryResult
import github.realtvop.aonsoku.sdk.generated.CompanionFeedPage
import github.realtvop.aonsoku.sdk.generated.CompanionItemPage
import github.realtvop.aonsoku.sdk.generated.CompanionItemType
import github.realtvop.aonsoku.sdk.generated.CompanionSearch
import github.realtvop.aonsoku.sdk.generated.CompanionSection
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
     * its default gain), with no album or artist IDs. [duration] is in
     * seconds; null or unknown leaves it at 0, and the player then shows the
     * length the stream reports.
     */
    fun song(
        mediaPath: String,
        title: String,
        artist: String? = null,
        album: String? = null,
        duration: Double? = null,
        artworkPath: String? = null,
    ): Song = Song(
        id = CompanionPreviewIds.songId(mediaPath),
        title = title,
        album = album.orEmpty(),
        artist = artist.orEmpty(),
        coverArt = CompanionPreviewIds.coverArtId(artworkPath),
        duration = duration?.takeIf { it.isFinite() && it > 0 }?.roundToInt() ?: 0,
    )
}

/**
 * A Companion preview rather than a song of the library: it has no album,
 * artist, favorite, lyrics, history or download, and stays on this device.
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
            album = album,
            duration = durationSec,
            artworkPath = artworkUrl,
        )
    }

/**
 * The previews a Companion page lists, which the main player plays as its
 * queue (`PlayerController.playCompanionPreviews`): previewable results in
 * page order, each once. [title] names the queue (the search, the section,
 * the provider page); the screens fall back to `sidebar.companion`.
 */
data class CompanionPreviewList(
    val songs: List<Song> = emptyList(),
    val title: String? = null,
) {
    val isEmpty: Boolean get() = songs.isEmpty()

    /** Where the preview of [songId] is in the list; -1 when it is not. */
    fun indexOf(songId: String): Int = songs.indexOfFirst { it.id == songId }

    /** Where [result]'s preview is in the list; -1 when it has none. */
    fun indexOf(result: CompanionDiscoveryResult): Int =
        result.previewSong?.let { indexOf(it.id) } ?: -1

    companion object {
        /** The previewable [results], in order and without repeats. */
        fun of(results: List<CompanionDiscoveryResult>, title: String?): CompanionPreviewList =
            CompanionPreviewList(results.mapNotNull { it.previewSong }.distinctBy { it.id }, title)

        /** Every previewable item of [sections], in page order. */
        fun ofSections(sections: List<CompanionSection>, title: String?): CompanionPreviewList =
            of(sections.flatMap { it.items }, title)
    }
}

/** A search's previewable results, named after the query. */
fun CompanionSearch.previewList(title: String? = query): CompanionPreviewList =
    CompanionPreviewList.of(results, title)

/** One section's previewable items, named after the section. */
fun CompanionSection.previewList(title: String? = this.title): CompanionPreviewList =
    CompanionPreviewList.of(items, title)

/** A See all page's previewable items, named after the page. */
fun CompanionFeedPage.previewList(title: String? = this.title): CompanionPreviewList =
    CompanionPreviewList.ofSections(sections, title)

/** A provider page's previewable tracks, named after its album, artist or playlist. */
fun CompanionItemPage.previewList(title: String? = item.title): CompanionPreviewList =
    CompanionPreviewList.ofSections(sections, title)

/** The playable tracks of a station page (`stationNext`), as the station plays them. */
fun stationPreviews(tracks: List<CompanionDiscoveryResult>): List<Pair<CompanionDiscoveryResult, Song>> =
    tracks.mapNotNull { track ->
        if (track.type != CompanionItemType.Track) return@mapNotNull null
        track.previewSong?.let { track to it }
    }
