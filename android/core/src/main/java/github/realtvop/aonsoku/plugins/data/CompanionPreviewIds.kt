package github.realtvop.aonsoku.plugins.data

import java.net.URLDecoder

/**
 * The preview ID scheme of `@aonsoku/core/companion-shared`
 * (`preview-song.ts`). Companion previews (Discover results, staged run
 * artifacts and library files) play as ordinary queue songs, told apart by
 * their ID alone:
 *
 * - song ID: `companion-preview:<media path>`, e.g.
 *   `companion-preview:/v1/discovery/preview?provider=yt-dlp&externalId=abc`;
 * - cover art ID: `companion-preview:<artwork path or provider URL>`, or none.
 *
 * Neither ever holds the Companion address or token. Previews stay on this
 * device: no scrobble, history, lyrics, favorite, download, audio cache,
 * Subsonic cover or handoff.
 */
object CompanionPreviewIds {
    const val PREFIX = "companion-preview:"

    /** Whether a song or cover art ID belongs to a Companion preview. */
    fun isPreviewId(id: String?): Boolean =
        id != null && id.startsWith(PREFIX) && id.length > PREFIX.length

    /** The song ID of a preview of [mediaPath] (a path the server returned). */
    fun songId(mediaPath: String): String = PREFIX + mediaPath

    /** The cover art ID of a preview's artwork; null when it has none. */
    fun coverArtId(artworkPath: String?): String? =
        artworkPath?.takeIf { it.isNotEmpty() }?.let { PREFIX + it }

    /**
     * The media path in a preview song ID, or the artwork path or provider
     * URL in a preview cover art ID; null for any other ID.
     */
    fun path(id: String?): String? = id?.takeIf(::isPreviewId)?.substring(PREFIX.length)

    /**
     * The source (provider ID) a preview song came from, read from its media
     * path; null for a file of the music folder and any other ID.
     */
    fun provider(id: String?): String? =
        path(id)?.substringBefore('#')?.substringAfter('?', "")?.split('&')
            ?.firstOrNull { it.startsWith("provider=") }?.removePrefix("provider=")
            ?.takeIf(PROVIDER_ID::matches)

    /**
     * The source and the item there that a preview song plays; null for a
     * run's file, a file of the music folder and any other ID.
     */
    fun item(id: String?): Pair<String, String>? {
        val path = path(id)?.takeIf { it.startsWith("/v1/discovery/preview?") } ?: return null
        val query = path.substringBefore('#').substringAfter('?').split('&')
        fun value(name: String): String? =
            query.firstOrNull { it.startsWith("$name=") }?.removePrefix("$name=")
                ?.let { runCatching { URLDecoder.decode(it, "UTF-8") }.getOrNull() }
                ?.takeIf { it.isNotEmpty() }
        return (value("provider") ?: return null) to (value("externalId") ?: return null)
    }

    /**
     * The cover art ID of a source's icon, loaded like a preview's cover.
     * Without one the server answers 404 and the badge shows the Discover
     * icon.
     */
    fun providerIconId(provider: String): String = "$PREFIX/v1/discovery/providers/$provider/icon"

    private val PROVIDER_ID = Regex("[a-z0-9][a-z0-9-]{0,63}")
}
