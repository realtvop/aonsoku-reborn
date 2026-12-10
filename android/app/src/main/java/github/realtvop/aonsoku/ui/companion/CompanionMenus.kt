package github.realtvop.aonsoku.ui.companion

import androidx.compose.material.icons.Icons
import androidx.compose.material.icons.automirrored.rounded.OpenInNew
import androidx.compose.material.icons.rounded.Person
import androidx.compose.runtime.Composable
import androidx.compose.runtime.getValue
import androidx.compose.ui.platform.LocalUriHandler
import androidx.lifecycle.compose.collectAsStateWithLifecycle
import github.realtvop.aonsoku.LocalAppGraph
import github.realtvop.aonsoku.data.companion.coverArt
import github.realtvop.aonsoku.i18n.t
import github.realtvop.aonsoku.ui.components.ActionItem
import github.realtvop.aonsoku.ui.components.ActionSheet
import github.realtvop.aonsoku.ui.components.SheetHeader
import github.realtvop.aonsoku.ui.navigation.LocalNavigator
import github.realtvop.aonsoku.ui.overlays.Overlay
import github.realtvop.aonsoku.ui.overlays.OverlayController

/** A result's options ([Overlay.CompanionResultMenu]): its artist's page and its link. */
@Composable
fun CompanionResultMenuSheet(overlay: Overlay.CompanionResultMenu, controller: OverlayController) {
    val graph = LocalAppGraph.current
    val navigator = LocalNavigator.current
    val uriHandler = LocalUriHandler.current
    val companion by graph.companion.state.collectAsStateWithLifecycle()
    val result = overlay.result
    val artistPage = companion.artistPageOf(result)
    val link = result.sourceLink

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
        if (artistPage != null) {
            ActionItem(
                icon = Icons.Rounded.Person,
                label = t("options.goto.artist"),
                onClick = { navigator.open(artistPage.route()) },
            )
        }
        if (link != null) {
            ActionItem(
                icon = Icons.AutoMirrored.Rounded.OpenInNew,
                label = link.host ?: link.toString(),
                onClick = { runCatching { uriHandler.openUri(link.toString()) } },
            )
        }
    }
}
