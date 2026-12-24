package github.realtvop.aonsoku.plugins.data

import java.net.URLDecoder
import java.net.URLEncoder

/**
 * The preview ID scheme of `@aonsoku/core/companion-shared`
 * (`preview-song.ts`). Companion previews (Discover results, staged run
 * artifacts and library files) play as ordinary queue songs, told apart by
 * their ID alone:
 *
 * - song ID: `companion-preview:<media path>`, e.g.
 *   `companion-preview:/v1/discovery/preview?provider=yt-dlp&externalId=abc`;
 * - cover art ID: `companion-preview:<artwork path or provider URL>`, or none;
 * - album and artist IDs: `companion-preview:<item path>`, e.g.
 *   `companion-preview:/v1/discovery/items/example/album/abc`, where the
 *   source has a page for them, or none. The navigator opens that page; such
 *   an ID is never a cover and never reaches the library or the server.
 *
 * Neither ever holds the Companion address or token. Previews stay on this
 * device: no scrobble, favorite, download, audio cache, Subsonic cover or
 * handoff. A source's song ([item]) stays in the device's own play history;
 * a run's file and one of the music folder do not.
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
        return (query.value("provider") ?: return null) to (query.value("externalId") ?: return null)
    }

    /** The web page of what a preview song plays; null when the source gave none. */
    fun webPage(id: String?): String? =
        path(id)?.substringAfter('?', "")?.split('&')?.value("page")?.takeIf(WEB_PAGE::matches)

    private fun List<String>.value(name: String): String? =
        firstOrNull { it.startsWith("$name=") }?.removePrefix("$name=")?.let(::decode)?.takeIf { it.isNotEmpty() }

    private fun decode(text: String): String? = runCatching { URLDecoder.decode(text, "UTF-8") }.getOrNull()

    /**
     * The album or artist ID of a preview song, which leads to the source's
     * own page of [kind] (`album`, `artist` or `playlist`); null when the
     * source names none.
     */
    fun itemId(provider: String, kind: String, externalId: String?): String? =
        externalId?.takeIf { it.isNotEmpty() }?.let { "$PREFIX$ITEMS${encode(provider)}/$kind/${encode(it)}" }

    /** The source, kind and item an album or artist ID leads to; null for a library ID. */
    fun itemPage(id: String?): Triple<String, String, String>? {
        val parts = path(id)?.takeIf { it.startsWith(ITEMS) }?.removePrefix(ITEMS)?.split('/') ?: return null
        if (parts.size != 3 || parts[1] !in ITEM_KINDS) return null
        val provider = decode(parts[0])?.takeIf { it.isNotEmpty() } ?: return null
        val externalId = decode(parts[2])?.takeIf { it.isNotEmpty() } ?: return null
        return Triple(provider, parts[1], externalId)
    }

    private fun encode(text: String): String = URLEncoder.encode(text, "UTF-8").replace("+", "%20")

    /**
     * The cover art ID of a source's icon, loaded like a preview's cover.
     * Without one the server answers 404 and the badge shows the Discover
     * icon.
     */
    fun providerIconId(provider: String): String = "$PREFIX/v1/discovery/providers/$provider/icon"

    private const val ITEMS = "/v1/discovery/items/"
    private val ITEM_KINDS = setOf("album", "artist", "playlist")
    private val WEB_PAGE = Regex("https?://.+", RegexOption.IGNORE_CASE)
    private val PROVIDER_ID = Regex("[a-z0-9][a-z0-9-]{0,63}")
}
