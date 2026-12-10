package github.realtvop.aonsoku.ui.navigation

import kotlinx.serialization.Serializable

/**
 * Top-level destinations reachable from the floating navigation bar.
 * [Discover] is there only while a Companion Server is set up.
 */
enum class TopLevelTab { Home, Discover, Library, Search }

@Serializable
data object HomeRoute

@Serializable
data object LibraryRoute

@Serializable
data object SearchRoute

/** The Companion Server's Discover page: Explore's landing and search. */
@Serializable
data object DiscoverRoute

@Serializable
data object ArtistsRoute

/** Song list, optionally scoped to a search query or one artist. */
@Serializable
data class SongsRoute(
    val query: String? = null,
    val artistId: String? = null,
    val artistName: String? = null,
)

/** Album list; arguments mirror the web `?filter=` query parameters. */
@Serializable
data class AlbumsRoute(
    val filter: String? = null,
    val genre: String? = null,
    val artistId: String? = null,
    val artistName: String? = null,
    val query: String? = null,
    val yearFilter: String? = null,
)

/** Serialized route retained for back stacks saved before Favorite Songs moved. */
@Serializable
data object FavoritesRoute

@Serializable
data object PlaylistsRoute

@Serializable
data object RadiosRoute

@Serializable
data class AlbumRoute(val id: String)

@Serializable
data class ArtistRoute(val id: String)

@Serializable
data class PlaylistRoute(val id: String)

/** The order editor of a playlist the user may change. */
@Serializable
data class PlaylistOrderRoute(val id: String)

/** Settings root when [page] is null, otherwise one settings category. */
@Serializable
data class SettingsRoute(val page: String? = null)

/** A Companion section's See all, from its `more` ([cursor] is the first page's). */
@Serializable
data class CompanionFeedRoute(val provider: String, val feed: String, val cursor: String)

/** A Companion provider's album, artist or playlist page; [kind] is its wire name. */
@Serializable
data class CompanionItemRoute(val provider: String, val kind: String, val externalId: String)
