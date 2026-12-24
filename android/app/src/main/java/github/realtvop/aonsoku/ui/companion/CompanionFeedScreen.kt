package github.realtvop.aonsoku.ui.companion

import androidx.compose.foundation.layout.Box
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.Spacer
import androidx.compose.foundation.layout.fillMaxSize
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.layout.size
import androidx.compose.foundation.layout.width
import androidx.compose.foundation.lazy.LazyColumn
import androidx.compose.foundation.lazy.rememberLazyListState
import androidx.compose.material3.LoadingIndicator
import androidx.compose.material3.LocalContentColor
import androidx.compose.material3.MaterialTheme
import androidx.compose.material3.OutlinedButton
import androidx.compose.material3.Text
import androidx.compose.runtime.Composable
import androidx.compose.runtime.getValue
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.text.style.TextAlign
import androidx.compose.ui.unit.dp
import androidx.lifecycle.ViewModel
import androidx.lifecycle.compose.collectAsStateWithLifecycle
import androidx.lifecycle.viewModelScope
import github.realtvop.aonsoku.LocalAppGraph
import github.realtvop.aonsoku.data.companion.CompanionFailure
import github.realtvop.aonsoku.data.companion.CompanionRepository
import github.realtvop.aonsoku.i18n.LocalStrings
import github.realtvop.aonsoku.i18n.t
import github.realtvop.aonsoku.sdk.generated.CompanionFeedPage
import github.realtvop.aonsoku.sdk.generated.CompanionSection
import github.realtvop.aonsoku.ui.components.ListMessage
import github.realtvop.aonsoku.ui.components.PageLoading
import github.realtvop.aonsoku.ui.components.PageTitle
import github.realtvop.aonsoku.ui.components.SubPageTopBar
import github.realtvop.aonsoku.ui.components.graphViewModel
import github.realtvop.aonsoku.ui.components.rememberTitleCollapsed
import github.realtvop.aonsoku.ui.components.subPageContentPadding
import github.realtvop.aonsoku.ui.navigation.CompanionFeedRoute
import kotlinx.coroutines.Job
import kotlinx.coroutines.flow.MutableStateFlow
import kotlinx.coroutines.flow.StateFlow
import kotlinx.coroutines.flow.asStateFlow
import kotlinx.coroutines.flow.collectLatest
import kotlinx.coroutines.flow.update
import kotlinx.coroutines.launch

data class CompanionFeedState(
    val sections: List<CompanionSection> = emptyList(),
    /** The feed's own title, when the server names it. */
    val title: String? = null,
    /** The next page's cursor; null on the last page. */
    val nextCursor: String? = null,
    val loaded: Boolean = false,
    val loadingMore: Boolean = false,
    val failure: CompanionFailure? = null,
    /** Why the last Load more failed; the button stays to try again. */
    val moreFailure: CompanionFailure? = null,
) {
    /** Adds a page: items of a section already shown go to the end of that section. */
    fun append(page: CompanionFeedPage): CompanionFeedState {
        val merged = sections.toMutableList()
        for (section in page.sections) {
            val index = merged.indexOfFirst { it.id == section.id }
            if (index >= 0) {
                val known = merged[index]
                merged[index] = known.copy(items = known.items + section.items, more = null)
            } else {
                merged += section
            }
        }
        return copy(sections = merged, title = title ?: page.title, nextCursor = page.nextCursor)
    }
}

/** A section's See all: its feed page by page, from the section's `more`. */
class CompanionFeedViewModel(
    private val companion: CompanionRepository,
    private val route: CompanionFeedRoute,
) : ViewModel() {
    private val _state = MutableStateFlow(CompanionFeedState())
    val state: StateFlow<CompanionFeedState> = _state.asStateFlow()

    private var moreJob: Job? = null

    init {
        // From the first page again whenever the connection changes.
        viewModelScope.launch { companion.generation.collectLatest { load() } }
    }

    private suspend fun load() {
        moreJob?.cancel()
        val result = companionResult { companion.feed(route.provider, route.feed, route.cursor) } ?: return
        result
            .onSuccess { page -> _state.value = CompanionFeedState(loaded = true).append(page) }
            .onFailure { error -> _state.update { it.copy(failure = CompanionFailure.from(error)) } }
    }

    fun retry() {
        _state.update { it.copy(failure = null) }
        viewModelScope.launch { load() }
    }

    fun loadMore() {
        val current = _state.value
        val cursor = current.nextCursor ?: return
        if (current.loadingMore) return
        _state.update { it.copy(loadingMore = true, moreFailure = null) }
        moreJob = viewModelScope.launch {
            try {
                val result = companionResult { companion.feed(route.provider, route.feed, cursor) }
                result
                    ?.onSuccess { page -> _state.update { it.append(page) } }
                    ?.onFailure { error -> _state.update { it.copy(moreFailure = CompanionFailure.from(error)) } }
            } finally {
                _state.update { it.copy(loadingMore = false) }
            }
        }
    }
}

@Composable
fun CompanionFeedScreen(route: CompanionFeedRoute) {
    val graph = LocalAppGraph.current
    val model = graphViewModel { CompanionFeedViewModel(it.companion, route) }
    val state by model.state.collectAsStateWithLifecycle()
    val companion by graph.companion.state.collectAsStateWithLifecycle()
    val listState = rememberLazyListState()
    val collapsed by rememberTitleCollapsed(listState)
    val columns = rememberCompanionGridColumns()
    val library by LocalAppGraph.current.companionLibrary.state.collectAsStateWithLifecycle()
    val queueTitle = t("sidebar.companion")
    val feedName = if (route.feed in STANDARD_FEEDS) t("companion.explore.feeds.${route.feed}") else route.feed
    val title = state.sections.singleOrNull()?.title ?: state.title ?: feedName
    val failure = state.failure
    val strings = LocalStrings.current

    Box(modifier = Modifier.fillMaxSize()) {
        when {
            !state.loaded && failure != null -> CompanionErrorState(
                failure = failure,
                onRetry = model::retry,
                modifier = Modifier.align(Alignment.Center),
            )
            !state.loaded -> PageLoading()
            else -> LazyColumn(
                state = listState,
                modifier = Modifier.fillMaxSize(),
                contentPadding = subPageContentPadding(),
            ) {
                item(key = "title") { PageTitle(title = title) }
                if (state.sections.all { it.items.isEmpty() }) {
                    item(key = "nothing") { ListMessage(t("companion.explore.nothing")) }
                }
                state.sections.forEachIndexed { index, section ->
                    companionSection(
                        section = section,
                        key = "section-$index-${section.rowId}",
                        companion = companion,
                        previews = library.list(section.items, section.title).titled(queueTitle),
                        columns = columns,
                        showsHeader = state.sections.size > 1,
                        showsMore = false,
                    )
                }
                if (state.nextCursor != null) {
                    item(key = "more") {
                        Column(
                            modifier = Modifier
                                .fillMaxWidth()
                                .padding(vertical = 16.dp),
                            horizontalAlignment = Alignment.CenterHorizontally,
                        ) {
                            state.moreFailure?.let { error ->
                                Text(
                                    text = error.message(strings),
                                    style = MaterialTheme.typography.bodySmall,
                                    color = MaterialTheme.colorScheme.error,
                                    textAlign = TextAlign.Center,
                                    modifier = Modifier.padding(horizontal = 24.dp).padding(bottom = 8.dp),
                                )
                            }
                            OutlinedButton(onClick = model::loadMore, enabled = !state.loadingMore) {
                                if (state.loadingMore) {
                                    LoadingIndicator(modifier = Modifier.size(20.dp), color = LocalContentColor.current)
                                    Spacer(Modifier.width(8.dp))
                                }
                                Text(t("companion.explore.loadMore"))
                            }
                        }
                    }
                }
            }
        }
        SubPageTopBar(title = title, collapsed = collapsed)
    }
}

/** Feeds whose names the app translates; a provider's own `x-…` feeds are named by the server. */
private val STANDARD_FEEDS = setOf("for-you", "new-releases", "charts")
