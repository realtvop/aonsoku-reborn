package github.realtvop.aonsoku.ui.companion

import androidx.compose.foundation.layout.Box
import androidx.compose.foundation.layout.Spacer
import androidx.compose.foundation.layout.fillMaxSize
import androidx.compose.foundation.layout.height
import androidx.compose.foundation.layout.padding
import androidx.compose.material.icons.Icons
import androidx.compose.material.icons.rounded.SearchOff
import androidx.compose.runtime.Composable
import androidx.compose.runtime.getValue
import androidx.compose.runtime.remember
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.unit.dp
import androidx.lifecycle.ViewModel
import androidx.lifecycle.compose.collectAsStateWithLifecycle
import androidx.lifecycle.viewModelScope
import github.realtvop.aonsoku.LocalAppGraph
import github.realtvop.aonsoku.data.companion.CompanionFailure
import github.realtvop.aonsoku.data.companion.CompanionPreviewList
import github.realtvop.aonsoku.data.companion.CompanionRepository
import github.realtvop.aonsoku.data.companion.CompanionState
import github.realtvop.aonsoku.data.companion.coverArt
import github.realtvop.aonsoku.data.companion.previewList
import github.realtvop.aonsoku.data.companion.wireName
import github.realtvop.aonsoku.i18n.plural
import github.realtvop.aonsoku.i18n.t
import github.realtvop.aonsoku.sdk.generated.CompanionItemPage
import github.realtvop.aonsoku.sdk.generated.CompanionItemType
import github.realtvop.aonsoku.sdk.generated.CompanionLookupKind
import github.realtvop.aonsoku.sdk.generated.CompanionSectionLayout
import github.realtvop.aonsoku.ui.components.EmptyState
import github.realtvop.aonsoku.ui.components.SubPageTopBar
import github.realtvop.aonsoku.ui.components.graphViewModel
import github.realtvop.aonsoku.ui.detail.CommentCard
import github.realtvop.aonsoku.ui.detail.DetailActions
import github.realtvop.aonsoku.ui.detail.DetailHeader
import github.realtvop.aonsoku.ui.detail.DetailHeaderState
import github.realtvop.aonsoku.ui.detail.DetailLoading
import github.realtvop.aonsoku.ui.detail.DetailPage
import github.realtvop.aonsoku.ui.detail.HeaderBadge
import github.realtvop.aonsoku.ui.navigation.CompanionItemRoute
import github.realtvop.aonsoku.ui.navigation.LocalNavigator
import github.realtvop.aonsoku.ui.overlays.LocalOverlays
import github.realtvop.aonsoku.ui.overlays.Overlay
import kotlinx.coroutines.flow.MutableStateFlow
import kotlinx.coroutines.flow.StateFlow
import kotlinx.coroutines.flow.asStateFlow
import kotlinx.coroutines.flow.collectLatest
import kotlinx.coroutines.flow.update
import kotlinx.coroutines.launch

data class CompanionItemState(
    val page: CompanionItemPage? = null,
    val failure: CompanionFailure? = null,
)

/** A provider's album, artist or playlist page. */
class CompanionItemViewModel(
    private val companion: CompanionRepository,
    private val route: CompanionItemRoute,
) : ViewModel() {
    private val _state = MutableStateFlow(CompanionItemState())
    val state: StateFlow<CompanionItemState> = _state.asStateFlow()

    private val kind = CompanionLookupKind.entries.firstOrNull { it.wireName == route.kind }

    init {
        viewModelScope.launch { companion.generation.collectLatest { load() } }
    }

    private suspend fun load() {
        if (kind == null) {
            _state.update { it.copy(failure = CompanionFailure("NOT_FOUND", "No such page", 404)) }
            return
        }
        val result = companionResult { companion.item(route.provider, kind, route.externalId) } ?: return
        result
            .onSuccess { page -> _state.value = CompanionItemState(page = page) }
            .onFailure { error -> _state.update { it.copy(failure = CompanionFailure.from(error)) } }
    }

    fun retry() {
        _state.update { it.copy(failure = null) }
        viewModelScope.launch { load() }
    }
}

@Composable
fun CompanionItemScreen(route: CompanionItemRoute) {
    val graph = LocalAppGraph.current
    val model = graphViewModel { CompanionItemViewModel(it.companion, route) }
    val state by model.state.collectAsStateWithLifecycle()
    val companion by graph.companion.state.collectAsStateWithLifecycle()
    val page = state.page
    val failure = state.failure

    when {
        page != null -> ItemContent(page, companion)
        failure != null -> Box(modifier = Modifier.fillMaxSize()) {
            if (failure.isNotFound) {
                EmptyState(
                    title = t("companion.explore.notFound"),
                    icon = Icons.Rounded.SearchOff,
                    modifier = Modifier.align(Alignment.Center),
                )
            } else {
                CompanionErrorState(failure, onRetry = model::retry, modifier = Modifier.align(Alignment.Center))
            }
            SubPageTopBar(title = "", collapsed = false)
        }
        else -> DetailLoading()
    }
}

/**
 * The page in the detail pages' style: cover, type, title, the artist (a
 * link when the provider has artist pages), year, song count and quality,
 * Play for the track list's previews, the note, then the sections (an
 * album's tracks numbered, without covers).
 */
@Composable
private fun ItemContent(page: CompanionItemPage, companion: CompanionState) {
    val graph = LocalAppGraph.current
    val navigator = LocalNavigator.current
    val overlays = LocalOverlays.current
    val item = page.item
    val header = remember(item.provider, item.externalId) { DetailHeaderState() }
    val columns = rememberCompanionGridColumns()
    val queueTitle = t("sidebar.companion")

    // The track list plays under the page's title; other sections under their own.
    val tracks = page.sections.firstOrNull {
        it.layout == CompanionSectionLayout.List || it.layout == CompanionSectionLayout.Chart
    }
    val previews = tracks?.previewList(item.title)?.titled(queueTitle) ?: CompanionPreviewList()
    val artistPage = companion.artistPageOf(item)
    val hasMenu = artistPage != null || item.sourceLink != null
    val type = when (item.type) {
        CompanionItemType.Artist -> t("artist.headline")
        CompanionItemType.Playlist -> t("playlist.headline")
        else -> t("album.headline")
    }
    val badges = listOfNotNull(
        item.artist?.takeIf { it.isNotBlank() }?.let { artist ->
            HeaderBadge(artist, onClick = artistPage?.let { { navigator.open(it.route()) } })
        },
    )
    val secondaryBadges = listOfNotNull(
        item.releaseDate?.take(4)?.takeIf { it.isNotBlank() },
        item.trackCount?.takeIf { it > 0 }?.let { plural("companion.explore.songs", it.toInt()) },
        item.qualityHint?.takeIf { it.isNotBlank() },
    ).map { HeaderBadge(it) }
    val note = item.rpcDescription?.takeIf { it.isNotBlank() }

    DetailPage(title = item.title, header = header) {
        item(key = "header", contentType = "header") {
            DetailHeader(
                state = header,
                type = type,
                title = item.title,
                art = item.coverArt,
                kind = item.coverKind,
                badges = badges,
                secondaryBadges = secondaryBadges,
            )
        }
        item(key = "actions", contentType = "actions") {
            DetailActions(
                state = header,
                name = item.title,
                onPlay = if (previews.isEmpty) {
                    null
                } else {
                    { graph.player.playCompanionPreviews(previews.songs, 0, previews.title) }
                },
                onMore = if (hasMenu) {
                    { overlays.show(Overlay.CompanionResultMenu(item)) }
                } else {
                    null
                },
            )
        }
        if (note != null) {
            item(key = "note") { CommentCard(note, modifier = Modifier.padding(bottom = 16.dp)) }
        }
        page.sections.forEachIndexed { index, section ->
            companionSection(
                section = section,
                key = "section-$index-${section.rowId}",
                companion = companion,
                previews = if (section.id == tracks?.id) previews else section.previewList().titled(queueTitle),
                columns = columns,
                // A page that is only its track list needs no title over it.
                showsHeader = !(page.sections.size == 1 && tracks != null),
                showsArtwork = item.type != CompanionItemType.Album,
            )
        }
        item(key = "end") { Spacer(Modifier.height(8.dp)) }
    }
}
