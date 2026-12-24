package github.realtvop.aonsoku.ui.companion

import androidx.compose.foundation.layout.Box
import androidx.compose.foundation.layout.Spacer
import androidx.compose.foundation.layout.fillMaxSize
import androidx.compose.foundation.layout.height
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.layout.size
import androidx.compose.foundation.lazy.itemsIndexed
import androidx.compose.material.icons.Icons
import androidx.compose.material.icons.rounded.SearchOff
import androidx.compose.material3.LocalContentColor
import androidx.compose.runtime.Composable
import androidx.compose.runtime.getValue
import androidx.compose.runtime.remember
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.draw.alpha
import androidx.compose.ui.unit.dp
import androidx.lifecycle.ViewModel
import androidx.lifecycle.compose.collectAsStateWithLifecycle
import androidx.lifecycle.viewModelScope
import github.realtvop.aonsoku.LocalAppGraph
import github.realtvop.aonsoku.data.companion.CompanionAddItem
import github.realtvop.aonsoku.data.companion.CompanionFailure
import github.realtvop.aonsoku.data.companion.CompanionLibrary
import github.realtvop.aonsoku.data.companion.CompanionPreviewSong
import github.realtvop.aonsoku.data.companion.CompanionRepository
import github.realtvop.aonsoku.data.companion.CompanionState
import github.realtvop.aonsoku.data.companion.coverArt
import github.realtvop.aonsoku.data.companion.previewSong
import github.realtvop.aonsoku.data.companion.wireName
import github.realtvop.aonsoku.data.model.Song
import github.realtvop.aonsoku.i18n.plural
import github.realtvop.aonsoku.i18n.t
import github.realtvop.aonsoku.sdk.generated.CompanionDiscoveryResult
import github.realtvop.aonsoku.sdk.generated.CompanionItemPage
import github.realtvop.aonsoku.sdk.generated.CompanionItemType
import github.realtvop.aonsoku.sdk.generated.CompanionLookupKind
import github.realtvop.aonsoku.sdk.generated.CompanionSectionLayout
import github.realtvop.aonsoku.ui.components.EmptyState
import github.realtvop.aonsoku.ui.components.SectionHeader
import github.realtvop.aonsoku.ui.components.SongRow
import github.realtvop.aonsoku.ui.components.SubPageTopBar
import github.realtvop.aonsoku.ui.components.graphViewModel
import github.realtvop.aonsoku.ui.components.rememberNowPlaying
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
import kotlinx.coroutines.flow.distinctUntilChanged
import kotlinx.coroutines.flow.drop
import kotlinx.coroutines.flow.map
import kotlinx.coroutines.flow.update
import kotlinx.coroutines.launch

data class CompanionItemState(
    val page: CompanionItemPage? = null,
    val failure: CompanionFailure? = null,
)

/** A provider's album, artist or playlist page. */
class CompanionItemViewModel(
    private val companion: CompanionRepository,
    library: CompanionLibrary,
    private val route: CompanionItemRoute,
) : ViewModel() {
    private val _state = MutableStateFlow(CompanionItemState())
    val state: StateFlow<CompanionItemState> = _state.asStateFlow()

    private val kind = CompanionLookupKind.entries.firstOrNull { it.wireName == route.kind }

    init {
        viewModelScope.launch { companion.generation.collectLatest { load() } }
        // Again once something added is in the library.
        viewModelScope.launch {
            library.state.map { it.arrivals }.distinctUntilChanged().drop(1).collectLatest { load() }
        }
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
    val model = graphViewModel { CompanionItemViewModel(it.companion, it.companionLibrary, route) }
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
 * An ordinary detail page: the cover with its source's icon, type, title, the
 * artist (a link when the provider has artist pages), year, song count and
 * quality, then Shuffle, Play and Add to Library, the note, the first track
 * list as the library's song rows, and the other sections. Songs the library
 * has play their own file and the others play from the source, in one queue.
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
    val library by graph.companionLibrary.state.collectAsStateWithLifecycle()
    val previews = library.list(tracks?.items.orEmpty(), item.title).titled(queueTitle)
    val addItem = CompanionAddItem.of(item)
    val nowPlaying = rememberNowPlaying()
    val notPlayable = t("companion.explore.notPlayable")
    val artistPage = companion.artistPageOf(item)
    val hasMenu = artistPage != null || item.sourceLink != null || previews.songs.isNotEmpty() || addItem != null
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
        t("companion.discover.inLibrary").takeIf { item.inLibrary },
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
                provider = item.provider,
            )
        }
        item(key = "actions", contentType = "actions") {
            DetailActions(
                state = header,
                name = item.title,
                onPlay = if (previews.songs.isEmpty()) {
                    null
                } else {
                    { graph.player.playCompanionPreviews(previews.songs, 0, previews.title) }
                },
                onShuffle = if (previews.songs.size > 1) {
                    { graph.player.playCompanionPreviews(previews.songs, null, previews.title, shuffle = true) }
                } else {
                    null
                },
                onMore = if (hasMenu) {
                    { overlays.show(Overlay.CompanionResultMenu(item, previews.songs)) }
                } else {
                    null
                },
                extra = addItem?.let {
                    { CompanionAddButton(it, Modifier.size(48.dp), iconSize = 24.dp, tint = LocalContentColor.current) }
                },
            )
        }
        if (note != null) {
            item(key = "note") { CommentCard(note, modifier = Modifier.padding(bottom = 16.dp)) }
        }
        if (tracks != null) {
            if (page.sections.size > 1) {
                item(key = "tracks-header", contentType = "companion-header") {
                    SectionHeader(title = tracks.title, subtitle = tracks.subtitle)
                }
            }
            itemsIndexed(
                items = tracks.items,
                key = { index, result -> "track-$index-${result.rowId}" },
                contentType = { _, _ -> "song" },
            ) { _, result ->
                val song = library.song(result)
                val rowAdd = CompanionAddItem.of(result)
                SongRow(
                    song = song ?: remember(result) { result.unplayableSong() },
                    // It can still play from its source after the library got it.
                    nowPlaying = if (song != null && nowPlaying.songId == result.previewSong?.id) {
                        nowPlaying.copy(songId = song.id)
                    } else {
                        nowPlaying
                    },
                    modifier = Modifier.alpha(if (song == null) 0.5f else 1f),
                    onClick = {
                        if (song == null) {
                            graph.toaster.info(notPlayable)
                        } else {
                            graph.player.playCompanionPreviews(previews, song.id)
                        }
                    },
                    onMore = { overlays.show(Overlay.CompanionResultMenu(result, listOfNotNull(song))) }
                        .takeIf {
                            song != null || rowAdd != null || result.sourceLink != null ||
                                companion.artistPageOf(result) != null
                        },
                ) {
                    if (rowAdd != null) CompanionAddButton(rowAdd)
                }
            }
        }
        page.sections.forEachIndexed { index, section ->
            if (section === tracks) return@forEachIndexed
            companionSection(
                section = section,
                key = "section-$index-${section.rowId}",
                companion = companion,
                previews = library.list(section.items, section.title).titled(queueTitle),
                columns = columns,
            )
        }
        item(key = "end") { Spacer(Modifier.height(8.dp)) }
    }
}

/** A song that cannot play before the library has it, for its row only. */
private fun CompanionDiscoveryResult.unplayableSong(): Song =
    CompanionPreviewSong.song(
        mediaPath = "unplayable?provider=$provider#$externalId",
        title = title,
        artist = artist,
        album = album,
        duration = durationSec,
        artworkPath = artworkUrl,
    )
