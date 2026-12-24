package github.realtvop.aonsoku.ui.home

import androidx.lifecycle.ViewModel
import androidx.lifecycle.viewModelScope
import github.realtvop.aonsoku.AppGraph
import github.realtvop.aonsoku.data.HomeSection
import github.realtvop.aonsoku.data.HomeSnapshot
import github.realtvop.aonsoku.data.LibraryChange
import github.realtvop.aonsoku.data.PinnedEntry
import github.realtvop.aonsoku.data.model.Album
import github.realtvop.aonsoku.data.runSuspendCatching
import kotlinx.coroutines.Job
import kotlinx.coroutines.async
import kotlinx.coroutines.awaitAll
import kotlinx.coroutines.coroutineScope
import kotlinx.coroutines.delay
import kotlinx.coroutines.flow.MutableStateFlow
import kotlinx.coroutines.flow.StateFlow
import kotlinx.coroutines.flow.asStateFlow
import kotlinx.coroutines.flow.distinctUntilChanged
import kotlinx.coroutines.flow.drop
import kotlinx.coroutines.flow.map
import kotlinx.coroutines.flow.update
import kotlinx.coroutines.launch

data class HomeState(
    val loading: Boolean = true,
    val refreshing: Boolean = false,
    val carouselLoading: Boolean = true,
    val loadingSections: Set<HomeSection> = HomeSection.entries.toSet(),
    val carousel: List<Album> = emptyList(),
    val pinned: List<PinnedEntry> = emptyList(),
    val sections: Map<HomeSection, List<Album>> = emptyMap(),
) {
    val isEmpty: Boolean
        get() = carousel.isEmpty() && pinned.isEmpty() && sections.values.all { it.isEmpty() }
}

class HomeViewModel(
    private val graph: AppGraph,
) : ViewModel() {
    private val initialSnapshot = graph.homeCache.initial(graph.homeAccountKey())
    private val _state = MutableStateFlow(initialSnapshot?.let { snapshot ->
        val sections = snapshot.displaySections()
        HomeState(
            loading = false,
            carouselLoading = snapshot.carousel == null,
            carousel = snapshot.carousel.orEmpty(),
            sections = sections,
            loadingSections = HomeSection.entries.filterNot { it in sections }.toSet(),
        )
    } ?: HomeState())
    private var loadJob: Job? = null
    private var cacheOwner: String? = initialSnapshot?.accountKey
    private var cacheRevision = graph.session.accountRevision()

    val state: StateFlow<HomeState> = _state.asStateFlow()

    init {
        load()
        viewModelScope.launch {
            graph.library.changes.collect { change ->
                when (change) {
                    // A finished sync can fill a home page that was still empty.
                    LibraryChange.Library -> if (!_state.value.refreshing) reloadSections()
                    LibraryChange.Playlists -> reloadPinned()
                    LibraryChange.Favorites -> reloadPinned(refreshFromServer = false)
                    else -> Unit
                }
            }
        }
        viewModelScope.launch {
            graph.settings.state.map { it.pinnedHome }.distinctUntilChanged().drop(1).collect {
                reloadPinned()
            }
        }
        viewModelScope.launch {
            // Coming back online fills in what could not be loaded before.
            graph.network.isOnline.drop(1).collect { online ->
                if (online && !_state.value.refreshing) load()
            }
        }
    }

    private fun load() {
        loadJob?.cancel()
        loadJob = viewModelScope.launch {
            fetch(refreshRandom = false)
            _state.update { it.copy(loading = false, refreshing = false) }
        }
    }

    private fun reloadSections() {
        loadJob?.cancel()
        loadJob = viewModelScope.launch {
            fetch(refreshRandom = false)
            _state.update { it.copy(loading = false, refreshing = false) }
        }
    }

    private fun reloadPinned(refreshFromServer: Boolean = true) {
        viewModelScope.launch {
            val owner = accountKey() ?: return@launch
            reloadPinnedNow(owner, refreshFromServer)
        }
    }

    /** Pull to refresh: reload every section and start an incremental sync. */
    fun refresh() {
        if (_state.value.refreshing) return
        _state.update { it.copy(refreshing = true) }
        graph.sync.syncNow()
        loadJob?.cancel()
        loadJob = viewModelScope.launch {
            val started = System.currentTimeMillis()
            fetch(refreshRandom = true)
            // Keep the indicator visible long enough to be noticed.
            delay((MIN_REFRESH_MS - (System.currentTimeMillis() - started)).coerceAtLeast(0))
            _state.update { it.copy(loading = false, refreshing = false) }
        }
    }

    private fun accountKey(): String? = graph.homeAccountKey()

    private fun HomeSnapshot.displaySections(): Map<HomeSection, List<Album>> =
        HomeSection.entries.mapNotNull { section ->
            (sections[section.snapshotKey] ?: sections[section.name])?.let { section to it }
        }.toMap()

    private suspend fun fetch(refreshRandom: Boolean) = coroutineScope {
        // At launch the cached page shows while the core admits the account.
        graph.session.awaitAdmission()
        val owner = accountKey() ?: return@coroutineScope
        val revision = graph.session.accountRevision() ?: return@coroutineScope
        fun isCurrent() = accountKey() == owner && graph.session.accountRevision() == revision
        // A page cached before the admission belongs to the account admitted now.
        if (cacheOwner != owner || cacheRevision != null && cacheRevision != revision) {
            _state.value = HomeState()
        }
        cacheRevision = revision
        cacheOwner = owner
        val online = graph.network.online
        val previous = graph.homeCache.initial(owner)
        val snapshot = runSuspendCatching { graph.homeCache.refresh(owner, refreshRandom, offline = !online) }
            .getOrNull() ?: previous
        if (!isCurrent()) return@coroutineScope
        val sections = snapshot?.displaySections().orEmpty()
        _state.update {
            it.copy(
                loading = false,
                carouselLoading = false,
                carousel = snapshot?.carousel ?: it.carousel,
                sections = it.sections + sections,
                loadingSections = if (online) HomeSection.entries.filterNot { section -> section in sections }.toSet()
                    else emptySet(),
            )
        }
        if (snapshot != null) persist(snapshot, ::isCurrent)
        val tasks = HomeSection.entries.filter { online || it !in sections }.map { section ->
            async {
                val albums = runSuspendCatching { graph.library.homeAlbums(section) }.getOrNull()
                if (isCurrent()) {
                    _state.update {
                        it.copy(
                            sections = if (albums != null) it.sections + (section to albums) else it.sections,
                            loadingSections = it.loadingSections - section,
                        )
                    }
                }
            }
        } + async {
            reloadPinnedNow(owner, refreshFromServer = false, localOnly = true)
            if (online && isCurrent()) reloadPinnedNow(owner)
        }
        tasks.awaitAll()
        if (snapshot != null) persist(snapshot, ::isCurrent)
    }

    private suspend fun persist(snapshot: HomeSnapshot, isCurrent: () -> Boolean) {
        if (!isCurrent()) return
        runSuspendCatching {
            graph.homeCache.write(snapshot.copy(sections = _state.value.sections.mapKeys { it.key.snapshotKey }), isCurrent)
        }
    }

    private suspend fun reloadPinnedNow(
        owner: String, refreshFromServer: Boolean = true, localOnly: Boolean = false,
    ) {
        graph.session.awaitAdmission()
        val revision = graph.session.accountRevision() ?: return
        val pins = runSuspendCatching {
            graph.library.pinnedItems(graph.settings.current.pinnedHome, localOnly, refreshFromServer)
        }.getOrNull() ?: return
        if (accountKey() == owner && graph.session.accountRevision() == revision) {
            _state.update { it.copy(pinned = pins) }
        }
    }

    private companion object {
        const val MIN_REFRESH_MS = 600L
    }
}
