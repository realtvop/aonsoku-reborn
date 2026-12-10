package github.realtvop.aonsoku.ui.overlays

import androidx.compose.material.icons.Icons
import androidx.compose.material.icons.rounded.SwapVert
import androidx.compose.runtime.Composable
import github.realtvop.aonsoku.LocalAppGraph
import github.realtvop.aonsoku.data.model.Playlist
import github.realtvop.aonsoku.i18n.t
import github.realtvop.aonsoku.ui.components.ActionItem
import github.realtvop.aonsoku.ui.navigation.LocalNavigator
import github.realtvop.aonsoku.ui.navigation.PlaylistOrderRoute

/** "Edit order" in a playlist's menu, for a playlist whose order the user may change. */
@Composable
internal fun PlaylistOrderAction(playlist: Playlist) {
    val graph = LocalAppGraph.current
    val navigator = LocalNavigator.current
    if (!playlist.canEditOrder(graph.session.credentials?.username)) return
    ActionItem(
        icon = Icons.Rounded.SwapVert,
        label = t("options.playlist.reorder"),
        onClick = { navigator.open(PlaylistOrderRoute(playlist.id)) },
    )
}

/**
 * Not Favorite Songs, the user's own or without an owner (Apple's
 * `Playlist.isEditable`), and at least two songs.
 */
internal fun Playlist.canEditOrder(username: String?): Boolean =
    !isFavorites &&
        (owner.isNullOrEmpty() || owner == username) &&
        maxOf(songCount, entry?.size ?: 0) >= 2
