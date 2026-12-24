package github.realtvop.aonsoku.ui.companion

import androidx.compose.animation.AnimatedVisibility
import androidx.compose.animation.expandVertically
import androidx.compose.animation.fadeIn
import androidx.compose.animation.fadeOut
import androidx.compose.animation.shrinkVertically
import androidx.compose.foundation.horizontalScroll
import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.fillMaxSize
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.height
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.lazy.LazyColumn
import androidx.compose.foundation.lazy.LazyListScope
import androidx.compose.foundation.lazy.itemsIndexed
import androidx.compose.foundation.lazy.rememberLazyListState
import androidx.compose.foundation.rememberScrollState
import androidx.compose.foundation.shape.CircleShape
import androidx.compose.foundation.text.KeyboardActions
import androidx.compose.foundation.text.KeyboardOptions
import androidx.compose.material.icons.Icons
import androidx.compose.material.icons.rounded.Close
import androidx.compose.material.icons.rounded.Search
import androidx.compose.material3.FilterChip
import androidx.compose.material3.Icon
import androidx.compose.material3.IconButton
import androidx.compose.material3.MaterialTheme
import androidx.compose.material3.Text
import androidx.compose.material3.TextField
import androidx.compose.material3.TextFieldDefaults
import androidx.compose.material3.VerticalDivider
import androidx.compose.material3.pulltorefresh.PullToRefreshBox
import androidx.compose.material3.pulltorefresh.PullToRefreshDefaults
import androidx.compose.material3.pulltorefresh.rememberPullToRefreshState
import androidx.compose.runtime.Composable
import androidx.compose.runtime.LaunchedEffect
import androidx.compose.runtime.getValue
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.draw.alpha
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.platform.LocalFocusManager
import androidx.compose.ui.text.input.ImeAction
import androidx.compose.ui.text.input.KeyboardCapitalization
import androidx.compose.ui.text.style.TextOverflow
import androidx.compose.ui.unit.dp
import androidx.lifecycle.ViewModel
import androidx.lifecycle.compose.collectAsStateWithLifecycle
import androidx.lifecycle.viewModelScope
import github.realtvop.aonsoku.LocalAppGraph
import github.realtvop.aonsoku.data.companion.CompanionFailure
import github.realtvop.aonsoku.data.companion.CompanionLibraryState
import github.realtvop.aonsoku.data.companion.CompanionLoad
import github.realtvop.aonsoku.data.companion.CompanionRepository
import github.realtvop.aonsoku.data.companion.CompanionState
import github.realtvop.aonsoku.i18n.t
import github.realtvop.aonsoku.sdk.generated.CompanionDiscoveryType
import github.realtvop.aonsoku.sdk.generated.CompanionExplore
import github.realtvop.aonsoku.sdk.generated.CompanionExploreProviderErrorsItem
import github.realtvop.aonsoku.sdk.generated.CompanionProvider
import github.realtvop.aonsoku.sdk.generated.CompanionProviderStatus
import github.realtvop.aonsoku.sdk.generated.CompanionSearch
import github.realtvop.aonsoku.sdk.generated.CompanionStations
import github.realtvop.aonsoku.ui.components.EmptyState
import github.realtvop.aonsoku.ui.components.ListLoadingFooter
import github.realtvop.aonsoku.ui.components.ListMessage
import github.realtvop.aonsoku.ui.components.RootHeader
import github.realtvop.aonsoku.ui.components.graphViewModel
import github.realtvop.aonsoku.ui.shell.floatingBarsContentPadding
import kotlinx.coroutines.Job
import kotlinx.coroutines.coroutineScope
import kotlinx.coroutines.flow.MutableStateFlow
import kotlinx.coroutines.flow.StateFlow
import kotlinx.coroutines.flow.asStateFlow
import kotlinx.coroutines.flow.drop
import kotlinx.coroutines.flow.update
import kotlinx.coroutines.launch

/** What a Companion search asks: the words, the kind of result, and which providers (all when empty). */
data class DiscoverQuery(
    val text: String = "",
    val type: CompanionDiscoveryType = CompanionDiscoveryType.Track,
    val providers: Set<String> = emptySet(),
)

data class DiscoverState(
    /** The search field. */
    val draft: String = "",
    /** The search submitted; Explore's landing while its text is empty. */
    val query: DiscoverQuery = DiscoverQuery(),
    val search: CompanionLoad<CompanionSearch> = CompanionLoad(),
    /** The query [search] answers. */
    val searched: DiscoverQuery? = null,
    val refreshing: Boolean = false,
) {
    val isSearching: Boolean get() = query.text.isNotEmpty()

    /** The type and provider chips narrow a search, so they wait for one. */
    val showsFilters: Boolean get() = isSearching || draft.isNotBlank()
}

/**
 * Discover's search. Explore's landing and the stations are kept by
 * [CompanionRepository], so they come back at once when the field is cleared.
 */
class DiscoverViewModel(private val companion: CompanionRepository) : ViewModel() {
    private val _state = MutableStateFlow(DiscoverState())
    val state: StateFlow<DiscoverState> = _state.asStateFlow()

    private var searchJob: Job? = null

    init {
        viewModelScope.launch {
            // Another server: what was found came from the old one.
            companion.generation.drop(1).collect {
                searchJob?.cancel()
                _state.update { it.copy(search = CompanionLoad(), searched = null) }
                ensureSearched()
            }
        }
    }

    fun setDraft(value: String) {
        _state.update { it.copy(draft = value) }
        // Clearing the field brings Explore back.
        if (value.isBlank() && _state.value.isSearching) {
            searchJob?.cancel()
            _state.update {
                it.copy(query = it.query.copy(text = ""), search = CompanionLoad(), searched = null)
            }
        }
    }

    fun submit() {
        val text = _state.value.draft.trim()
        if (text.isEmpty()) return
        _state.update { it.copy(query = it.query.copy(text = text)) }
    }

    fun setType(type: CompanionDiscoveryType) {
        _state.update { it.copy(query = it.query.copy(type = type)) }
    }

    fun allProviders() {
        _state.update { it.copy(query = it.query.copy(providers = emptySet())) }
    }

    fun toggleProvider(id: String) {
        _state.update {
            val providers = it.query.providers
            it.copy(query = it.query.copy(providers = if (id in providers) providers - id else providers + id))
        }
    }

    /** Searches for the query unless the results on screen already answer it. */
    fun ensureSearched() {
        val current = _state.value
        if (!current.isSearching) return
        val search = current.search
        if (current.searched == current.query && (search.value != null || search.isLoading || search.failure != null)) return
        search()
    }

    /** Runs the query again; the results on screen stay, dimmed, until it answers. */
    fun search() {
        val query = _state.value.query
        if (query.text.isEmpty()) return
        searchJob?.cancel()
        _state.update { it.copy(searched = query, search = it.search.copy(isLoading = true, failure = null)) }
        searchJob = viewModelScope.launch {
            val result = companionResult {
                companion.search(query.text, query.type, query.providers.toList())
            }
            _state.update { current ->
                if (current.searched != query) return@update current
                val search = when {
                    result == null -> current.search.copy(isLoading = false)
                    else -> result.fold(
                        onSuccess = { CompanionLoad(value = it) },
                        onFailure = { current.search.copy(isLoading = false, failure = CompanionFailure.from(it)) },
                    )
                }
                current.copy(search = search)
            }
        }
    }

    /** Loads Explore's landing and the stations unless they are fresh. */
    fun loadLanding(hasFeeds: Boolean, hasStations: Boolean) {
        viewModelScope.launch { landing(hasFeeds, hasStations, refresh = false) }
    }

    fun retryExplore() {
        viewModelScope.launch { companionResult { companion.loadExplore(refresh = true) } }
    }

    /** Pull to refresh: the landing skipping every cache, or the search again. */
    fun refresh(hasFeeds: Boolean, hasStations: Boolean) {
        if (_state.value.refreshing) return
        _state.update { it.copy(refreshing = true) }
        viewModelScope.launch {
            try {
                if (_state.value.isSearching) {
                    search()
                    searchJob?.join()
                } else {
                    landing(hasFeeds, hasStations, refresh = true)
                }
            } finally {
                _state.update { it.copy(refreshing = false) }
            }
        }
    }

    private suspend fun landing(hasFeeds: Boolean, hasStations: Boolean, refresh: Boolean) = coroutineScope {
        if (hasStations) launch { companionResult { companion.loadStations(refresh) } }
        if (hasFeeds) launch { companionResult { companion.loadExplore(refresh) } }
    }
}

/**
 * The Companion Server's Discover tab: a search field over Explore's
 * landing (the server's sections, then its stations), and the search's
 * results once one is submitted. Previews play in the main player.
 */
@Composable
fun DiscoverScreen() {
    val graph = LocalAppGraph.current
    val companion by graph.companion.state.collectAsStateWithLifecycle()

    Column(modifier = Modifier.fillMaxSize()) {
        RootHeader(title = t("companion.title"))
        if (companion.isConnected && companion.discoverEnabled) {
            DiscoverContent(companion)
        } else {
            CompanionUnavailable(companion)
        }
    }
}

@Composable
private fun DiscoverContent(companion: CompanionState) {
    val graph = LocalAppGraph.current
    val model = graphViewModel { DiscoverViewModel(it.companion) }
    val state by model.state.collectAsStateWithLifecycle()
    val explore by graph.companion.explore.collectAsStateWithLifecycle()
    val stations by graph.companion.stations.collectAsStateWithLifecycle()
    val generation by graph.companion.generation.collectAsStateWithLifecycle()
    val focusManager = LocalFocusManager.current
    val columns = rememberCompanionGridColumns()
    val listState = rememberLazyListState()
    val refreshState = rememberPullToRefreshState()
    val library by graph.companionLibrary.state.collectAsStateWithLifecycle()
    val queueTitle = t("sidebar.companion")

    LaunchedEffect(state.isSearching, companion.hasFeeds, companion.hasStations, generation) {
        if (!state.isSearching) model.loadLanding(companion.hasFeeds, companion.hasStations)
    }
    LaunchedEffect(state.query) { model.ensureSearched() }

    DiscoverSearchField(
        value = state.draft,
        onValueChange = model::setDraft,
        onSearch = {
            model.submit()
            focusManager.clearFocus()
        },
    )
    AnimatedVisibility(
        visible = state.showsFilters,
        enter = expandVertically() + fadeIn(),
        exit = shrinkVertically() + fadeOut(),
    ) {
        DiscoverFilters(
            query = state.query,
            providers = companion.searchProviders,
            onType = model::setType,
            onAllProviders = model::allProviders,
            onProvider = model::toggleProvider,
        )
    }
    PullToRefreshBox(
        isRefreshing = state.refreshing,
        onRefresh = { model.refresh(companion.hasFeeds, companion.hasStations) },
        modifier = Modifier.fillMaxSize(),
        state = refreshState,
        indicator = {
            PullToRefreshDefaults.LoadingIndicator(
                state = refreshState,
                isRefreshing = state.refreshing,
                modifier = Modifier.align(Alignment.TopCenter),
            )
        },
    ) {
        LazyColumn(
            state = listState,
            modifier = Modifier.fillMaxSize(),
            contentPadding = floatingBarsContentPadding(),
        ) {
            val errors = if (state.isSearching) {
                state.search.value?.providerErrors.orEmpty()
            } else {
                explore.value?.providerErrors.orEmpty() + stations.value?.providerErrors.orEmpty()
            }
            providerErrors(errors, companion)
            if (state.isSearching) {
                searchResults(state, companion, library, queueTitle, onRetry = model::search)
            } else {
                landing(explore, stations, companion, library, columns, queueTitle, onRetry = model::retryExplore)
            }
        }
    }
}

/** The search field in the app's search style; the keyboard's search key submits it. */
@Composable
private fun DiscoverSearchField(value: String, onValueChange: (String) -> Unit, onSearch: () -> Unit) {
    TextField(
        value = value,
        onValueChange = onValueChange,
        modifier = Modifier
            .fillMaxWidth()
            .padding(start = 16.dp, end = 16.dp, bottom = 8.dp),
        placeholder = {
            Text(t("companion.discover.placeholder"), maxLines = 1, overflow = TextOverflow.Ellipsis)
        },
        leadingIcon = { Icon(Icons.Rounded.Search, contentDescription = null) },
        trailingIcon = if (value.isNotEmpty()) {
            {
                IconButton(onClick = { onValueChange("") }) {
                    Icon(Icons.Rounded.Close, contentDescription = t("generic.clear"))
                }
            }
        } else {
            null
        },
        singleLine = true,
        shape = CircleShape,
        colors = TextFieldDefaults.colors(
            focusedIndicatorColor = Color.Transparent,
            unfocusedIndicatorColor = Color.Transparent,
            disabledIndicatorColor = Color.Transparent,
            focusedContainerColor = MaterialTheme.colorScheme.surfaceContainerHigh,
            unfocusedContainerColor = MaterialTheme.colorScheme.surfaceContainerHigh,
        ),
        keyboardOptions = KeyboardOptions(
            capitalization = KeyboardCapitalization.None,
            autoCorrectEnabled = false,
            imeAction = ImeAction.Search,
        ),
        keyboardActions = KeyboardActions(onSearch = { onSearch() }),
    )
}

/** The kind of result, then the providers to ask when there is a choice. */
@Composable
private fun DiscoverFilters(
    query: DiscoverQuery,
    providers: List<CompanionProvider>,
    onType: (CompanionDiscoveryType) -> Unit,
    onAllProviders: () -> Unit,
    onProvider: (String) -> Unit,
) {
    Row(
        modifier = Modifier
            .fillMaxWidth()
            .horizontalScroll(rememberScrollState())
            .padding(horizontal = 16.dp)
            .padding(bottom = 8.dp),
        horizontalArrangement = Arrangement.spacedBy(8.dp),
        verticalAlignment = Alignment.CenterVertically,
    ) {
        for (type in SEARCH_TYPES) {
            FilterChip(
                selected = query.type == type,
                onClick = { onType(type) },
                label = { Text(t("companion.discover.type.${type.name.lowercase()}")) },
            )
        }
        if (providers.size > 1) {
            VerticalDivider(modifier = Modifier.height(24.dp))
            FilterChip(
                selected = query.providers.isEmpty(),
                onClick = onAllProviders,
                label = { Text(t("companion.discover.allProviders")) },
            )
            for (provider in providers) {
                FilterChip(
                    selected = provider.id in query.providers,
                    onClick = { onProvider(provider.id) },
                    label = { Text(provider.rpcName) },
                    enabled = provider.status != CompanionProviderStatus.Unavailable,
                )
            }
        }
    }
}

private val SEARCH_TYPES = listOf(
    CompanionDiscoveryType.Track,
    CompanionDiscoveryType.Album,
    CompanionDiscoveryType.Playlist,
)

private fun LazyListScope.providerErrors(
    errors: List<CompanionExploreProviderErrorsItem>,
    companion: CompanionState,
) {
    itemsIndexed(errors, key = { index, error -> "provider-error-$index-${error.provider}" }) { _, error ->
        CompanionProviderError(
            t(
                "companion.discover.providerError",
                "provider" to companion.providerName(error.provider),
                "message" to error.message,
            ),
        )
    }
}

private fun LazyListScope.searchResults(
    state: DiscoverState,
    companion: CompanionState,
    library: CompanionLibraryState,
    queueTitle: String,
    onRetry: () -> Unit,
) {
    val search = state.search
    val value = search.value
    val failure = search.failure
    when {
        failure != null -> item(key = "search-failure") {
            CompanionErrorState(failure, onRetry = onRetry)
        }
        value == null -> item(key = "search-loading") { ListLoadingFooter() }
        value.results.isEmpty() -> item(key = "search-empty") { ListMessage(t("companion.discover.noResults")) }
        else -> {
            // Named after the query, as on the web and iOS.
            val previews = library.list(value.results, state.searched?.text).titled(queueTitle)
            itemsIndexed(
                items = value.results,
                key = { index, result -> "result-$index-${result.rowId}" },
                contentType = { _, _ -> "companion-row" },
            ) { _, result ->
                CompanionResultRow(
                    result = result,
                    companion = companion,
                    previews = previews,
                    modifier = Modifier.alpha(if (search.isLoading) 0.6f else 1f),
                )
            }
        }
    }
}

private fun LazyListScope.landing(
    explore: CompanionLoad<CompanionExplore>,
    stations: CompanionLoad<CompanionStations>,
    companion: CompanionState,
    library: CompanionLibraryState,
    columns: Int,
    queueTitle: String,
    onRetry: () -> Unit,
) {
    val sections = if (companion.hasFeeds) explore.value?.sections.orEmpty() else emptyList()
    val stationList = if (companion.hasStations) stations.value?.stations.orEmpty() else emptyList()
    val failure = explore.failure
    if (sections.isEmpty() && stationList.isEmpty()) {
        when {
            companion.hasFeeds && explore.value == null && failure != null && !explore.isLoading ->
                item(key = "explore-failure") { CompanionErrorState(failure, onRetry = onRetry) }
            (companion.hasFeeds && !explore.isSettled) || (companion.hasStations && !stations.isSettled) ->
                item(key = "explore-loading") { ListLoadingFooter() }
            else -> item(key = "explore-empty") {
                EmptyState(title = t("companion.discover.empty"), icon = CompanionIcon)
            }
        }
        return
    }
    sections.forEachIndexed { index, section ->
        companionSection(
            section = section,
            key = "section-$index-${section.rowId}",
            companion = companion,
            previews = library.list(section.items, section.title).titled(queueTitle),
            columns = columns,
        )
    }
    if (stationList.isNotEmpty()) companionStations(stationList)
}
