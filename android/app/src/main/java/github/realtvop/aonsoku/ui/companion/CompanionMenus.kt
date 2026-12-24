package github.realtvop.aonsoku.ui.companion

import androidx.compose.material.icons.Icons
import androidx.compose.material.icons.automirrored.rounded.OpenInNew
import androidx.compose.material.icons.rounded.Album
import androidx.compose.material.icons.rounded.Person
import androidx.compose.runtime.Composable
import androidx.compose.runtime.getValue
import androidx.compose.runtime.remember
import androidx.compose.ui.platform.LocalUriHandler
import androidx.lifecycle.compose.collectAsStateWithLifecycle
import github.realtvop.aonsoku.LocalAppGraph
import github.realtvop.aonsoku.data.companion.CompanionAddItem
import github.realtvop.aonsoku.data.companion.coverArt
import github.realtvop.aonsoku.data.model.Song
import github.realtvop.aonsoku.i18n.t
import github.realtvop.aonsoku.plugins.data.CompanionPreviewIds
import github.realtvop.aonsoku.ui.components.ActionDivider
import github.realtvop.aonsoku.ui.components.ActionItem
import github.realtvop.aonsoku.ui.components.ActionSheet
import github.realtvop.aonsoku.ui.components.SheetHeader
import github.realtvop.aonsoku.ui.navigation.AlbumRoute
import github.realtvop.aonsoku.ui.navigation.ArtistRoute
import github.realtvop.aonsoku.ui.navigation.LocalNavigator
import github.realtvop.aonsoku.ui.overlays.EnqueueActions
import github.realtvop.aonsoku.ui.overlays.Overlay
import github.realtvop.aonsoku.ui.overlays.OverlayController
import github.realtvop.aonsoku.ui.overlays.SongMenuSheet

/**
 * A result's options ([Overlay.CompanionResultMenu]): Play next and last, Add
 * to Library, its artist's and album's pages and its page at the source. A song the
 * library has gets the song's own menu.
 */
@Composable
fun CompanionResultMenuSheet(overlay: Overlay.CompanionResultMenu, controller: OverlayController) {
    val graph = LocalAppGraph.current
    val navigator = LocalNavigator.current
    val uriHandler = LocalUriHandler.current
    val companion by graph.companion.state.collectAsStateWithLifecycle()
    val result = overlay.result
    // As it was when the menu opened: a song arriving meanwhile must not swap the menu.
    val librarySong = remember(overlay) { graph.companionLibrary.state.value.librarySong(result) }
    if (librarySong != null) {
        SongMenuSheet(Overlay.SongMenu(librarySong), controller)
        return
    }
    val artistPage = companion.artistPageOf(result)
    val albumPage = companion.albumPageOf(result)
    val link = result.sourceLink
    val addItem = CompanionAddItem.of(result)

    ActionSheet(
        onDismiss = controller::dismiss,
        header = {
            SheetHeader(
                title = result.title,
                subtitle = result.subtitle,
                art = result.coverArt,
                kind = result.coverKind,
            )
        },
    ) {
        if (overlay.songs.isNotEmpty()) EnqueueActions(overlay.songs)
        if (addItem != null) {
            if (overlay.songs.isNotEmpty()) ActionDivider()
            CompanionAddAction(addItem)
        }
        val hasLinks = artistPage != null || albumPage != null || link != null
        if ((overlay.songs.isNotEmpty() || addItem != null) && hasLinks) ActionDivider()
        if (artistPage != null) {
            ActionItem(
                icon = Icons.Rounded.Person,
                label = t("options.goto.artist"),
                onClick = { navigator.open(artistPage.route()) },
            )
        }
        if (albumPage != null) {
            ActionItem(
                icon = Icons.Rounded.Album,
                label = t("options.goto.album"),
                onClick = { navigator.open(albumPage.route()) },
            )
        }
        if (link != null) {
            ActionItem(
                icon = Icons.AutoMirrored.Rounded.OpenInNew,
                label = t("companion.explore.openIn", "name" to companion.providerName(result.provider)),
                onClick = { runCatching { uriHandler.openUri(link.toString()) } },
            )
        }
    }
}

/** To the artist, the album and the web page of a preview [song] at its source, after a divider. */
@Composable
fun SourceLinkActions(song: Song) {
    val artistId = song.artistId?.takeIf { it.isNotEmpty() }
    val albumId = song.albumId?.takeIf { it.isNotEmpty() }
    val page = CompanionPreviewIds.webPage(song.id)
    if (artistId == null && albumId == null && page == null) return
    val navigator = LocalNavigator.current
    val uriHandler = LocalUriHandler.current
    val companion by LocalAppGraph.current.companion.state.collectAsStateWithLifecycle()
    ActionDivider()
    if (artistId != null) {
        ActionItem(
            icon = Icons.Rounded.Person,
            label = t("options.goto.artist"),
            onClick = { navigator.open(ArtistRoute(artistId)) },
        )
    }
    if (albumId != null) {
        ActionItem(
            icon = Icons.Rounded.Album,
            label = t("options.goto.album"),
            onClick = { navigator.open(AlbumRoute(albumId)) },
        )
    }
    if (page != null) {
        val provider = CompanionPreviewIds.provider(song.id).orEmpty()
        ActionItem(
            icon = Icons.AutoMirrored.Rounded.OpenInNew,
            label = t("companion.explore.openIn", "name" to companion.providerName(provider)),
            onClick = { runCatching { uriHandler.openUri(page) } },
        )
    }
}
