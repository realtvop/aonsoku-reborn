package github.realtvop.aonsoku.data.companion

import github.realtvop.aonsoku.data.model.Song
import github.realtvop.aonsoku.data.runSuspendCatching
import github.realtvop.aonsoku.i18n.Translations
import github.realtvop.aonsoku.plugins.data.CompanionPreviewIds
import github.realtvop.aonsoku.sdk.generated.CompanionAcquirePayload
import github.realtvop.aonsoku.sdk.generated.CompanionAcquireSuccess
import github.realtvop.aonsoku.sdk.generated.CompanionAcquireSuccessState
import github.realtvop.aonsoku.sdk.generated.CompanionCancelAcquisitionPayload
import github.realtvop.aonsoku.sdk.generated.CompanionClient
import github.realtvop.aonsoku.sdk.generated.CompanionDiscoveryResult
import github.realtvop.aonsoku.sdk.generated.CompanionDiscoveryType
import github.realtvop.aonsoku.sdk.generated.CompanionItemType
import github.realtvop.aonsoku.sdk.generated.CompanionRetryAcquisitionPayload
import github.realtvop.aonsoku.ui.components.Toaster
import kotlinx.coroutines.CancellationException
import kotlinx.coroutines.CoroutineScope
import kotlinx.coroutines.coroutineScope
import kotlinx.coroutines.delay
import kotlinx.coroutines.flow.MutableStateFlow
import kotlinx.coroutines.flow.StateFlow
import kotlinx.coroutines.flow.asStateFlow
import kotlinx.coroutines.flow.collectLatest
import kotlinx.coroutines.flow.combine
import kotlinx.coroutines.flow.distinctUntilChanged
import kotlinx.coroutines.flow.first
import kotlinx.coroutines.flow.map
import kotlinx.coroutines.flow.update
import kotlinx.coroutines.launch
import java.text.Normalizer

/** A source's song, album or playlist, as far as adding it to the library needs to know it. */
data class CompanionAddItem(
    val provider: String,
    val externalId: String,
    val type: CompanionDiscoveryType,
    val title: String,
    val artist: String?,
    val album: String?,
    val durationSec: Double?,
    /** The library has it, as far as the server knew when it answered. */
    val isInLibrary: Boolean,
) {
    internal val key: String get() = "$provider\n$type\n$externalId"

    internal fun matches(acquisition: CompanionAcquireSuccess): Boolean =
        acquisition.provider == provider && acquisition.externalId == externalId && acquisition.type == type

    companion object {
        /** Null for an artist or a station, which cannot be added. */
        fun of(result: CompanionDiscoveryResult): CompanionAddItem? {
            val type = when (result.type) {
                CompanionItemType.Track -> CompanionDiscoveryType.Track
                CompanionItemType.Album -> CompanionDiscoveryType.Album
                CompanionItemType.Playlist -> CompanionDiscoveryType.Playlist
                CompanionItemType.Artist, CompanionItemType.Station -> return null
            }
            return CompanionAddItem(
                provider = result.provider,
                externalId = result.externalId,
                type = type,
                title = result.title,
                artist = result.artist,
                album = result.album,
                durationSec = result.durationSec,
                isInLibrary = result.inLibrary || !result.librarySongId.isNullOrEmpty(),
            )
        }

        /** The song a preview plays; null for any other song. */
        fun of(preview: Song): CompanionAddItem? {
            val (provider, externalId) = CompanionPreviewIds.item(preview.id) ?: return null
            return CompanionAddItem(
                provider = provider,
                externalId = externalId,
                type = CompanionDiscoveryType.Track,
                title = preview.title,
                artist = preview.artist?.takeIf { it.isNotEmpty() },
                album = preview.album?.takeIf { it.isNotEmpty() },
                durationSec = preview.duration.takeIf { it > 0 }?.toDouble(),
                isInLibrary = false,
            )
        }
    }
}

/**
 * What an Add to Library button shows (`companionAddState` in
 * `packages/core/src/companion/acquisition.ts`).
 */
sealed interface CompanionAddState {
    data object Add : CompanionAddState

    /** From 0 to 1; null before the download started. */
    data class Working(val progress: Float?) : CompanionAddState

    data object Ready : CompanionAddState

    /** The server's run needs a review, which this app has no page for. */
    data object Attention : CompanionAddState

    data object Failed : CompanionAddState
}

private val CompanionAcquireSuccessState.isActive: Boolean
    get() = when (this) {
        CompanionAcquireSuccessState.Queued,
        CompanionAcquireSuccessState.Downloading,
        CompanionAcquireSuccessState.Importing,
        CompanionAcquireSuccessState.Indexing,
        -> true
        else -> false
    }

/** Songs of a finished one that are still to be found in the library. */
private val CompanionAcquireSuccess.titlesLeft: Int
    get() = if (state == CompanionAcquireSuccessState.Ready) pendingTitles.orEmpty().size else 0

/** What of the sources is in the library or on its way there. */
data class CompanionLibraryState(
    /** Whether the server can add to the library; older ones cannot. */
    val canAdd: Boolean = false,
    /** The library's own songs that sources named, by ID. */
    val songs: Map<String, Song> = emptyMap(),
    /** Null until the server listed them. */
    internal val acquisitions: List<CompanionAcquireSuccess>? = null,
    /** Items with a request under way. */
    internal val requests: Set<String> = emptySet(),
    /** Goes up when something added here or elsewhere arrives in the library. */
    val arrivals: Int = 0,
) {
    internal val isWorking: Boolean get() = acquisitions.orEmpty().any { it.state.isActive }

    /** Added files whose library songs the server cannot look up, with how many are left. */
    internal val pending: Map<String, Int>
        get() = acquisitions.orEmpty().filter { it.titlesLeft > 0 }.associate { it.id to it.titlesLeft }

    internal fun acquisition(item: CompanionAddItem): CompanionAcquireSuccess? =
        acquisitions?.firstOrNull(item::matches)

    fun addState(item: CompanionAddItem): CompanionAddState {
        // The ring shows from the press on, not from the server's answer.
        if (item.key in requests) return CompanionAddState.Working(null)
        val acquisition = acquisition(item)
        val state = acquisition?.state
        return when {
            acquisition != null && acquisition.state.isActive ->
                CompanionAddState.Working(acquisition.progress?.let { (it / 100).toFloat().coerceIn(0f, 1f) })
            state == CompanionAcquireSuccessState.NeedsAttention -> CompanionAddState.Attention
            item.isInLibrary || state == CompanionAcquireSuccessState.Ready -> CompanionAddState.Ready
            state == CompanionAcquireSuccessState.Failed -> CompanionAddState.Failed
            else -> CompanionAddState.Add
        }
    }

    internal fun librarySongId(result: CompanionDiscoveryResult): String? {
        if (result.type != CompanionItemType.Track) return null
        result.librarySongId?.takeIf { it.isNotEmpty() }?.let { return it }
        // It arrived after the page did.
        val acquisition = CompanionAddItem.of(result)?.let(::acquisition) ?: return null
        return acquisition.librarySongIds.firstOrNull()
            .takeIf { acquisition.state == CompanionAcquireSuccessState.Ready }
    }

    /** The library's own copy of what a preview plays, once it was added. */
    fun librarySong(item: CompanionAddItem): Song? {
        val acquisition = acquisition(item)
            ?.takeIf { it.state == CompanionAcquireSuccessState.Ready } ?: return null
        return acquisition.librarySongIds.firstOrNull()?.let(songs::get)
    }

    /** The library's own copy of a source's song, once it was looked up. */
    fun librarySong(result: CompanionDiscoveryResult): Song? = librarySongId(result)?.let(songs::get)

    /** What plays for [result]: the library's copy, else its preview; null when it cannot play. */
    fun song(result: CompanionDiscoveryResult): Song? = librarySong(result) ?: result.previewSong

    /** What of [results] can play, as a queue named [title]. */
    fun list(results: List<CompanionDiscoveryResult>, title: String?): CompanionPreviewList =
        CompanionPreviewList(results.mapNotNull(::song).distinctBy { it.id }, title)
}

/**
 * Adds what the Companion Server's sources offer to the library, and finds
 * the library's own copies of their songs, so that they play their own
 * files. Mirrors iOS's `CompanionStore+Library`. While something is on its
 * way its state is read every two seconds; when it arrives [onArrived] syncs
 * the library.
 */
class CompanionLibrary(
    private val companion: CompanionRepository,
    private val loadSongs: suspend (List<String>) -> Collection<Song>,
    private val toaster: Toaster,
    private val strings: () -> Translations,
    private val onArrived: () -> Unit,
    private val scope: CoroutineScope,
) {
    private val _state = MutableStateFlow(CompanionLibraryState())
    val state: StateFlow<CompanionLibraryState> = _state.asStateFlow()

    private var generation = companion.generation.value

    /** Acquisitions started here, whose failures are announced here. */
    private val startedHere = mutableSetOf<String>()

    /** Goes up when a request changed the list, which an older poll must not undo. */
    private var edits = 0

    init {
        companion.onResults = ::findSongs
        scope.launch {
            combine(companion.generation, companion.state.map(::canAdd)) { generation, canAdd -> generation to canAdd }
                .distinctUntilChanged()
                .collectLatest { (current, canAdd) ->
                    if (current != generation) {
                        generation = current
                        startedHere.clear()
                        copiesAskedFor = emptyMap()
                        _state.value = CompanionLibraryState(arrivals = _state.value.arrivals)
                    }
                    _state.update { it.copy(canAdd = canAdd) }
                    if (canAdd) {
                        coroutineScope {
                            launch { findAddedSongs() }
                            follow()
                        }
                    }
                }
        }
    }

    /** Library songs last looked up for the play history, with their titles. */
    private var copiesAskedFor = emptyMap<String, String>()

    /**
     * The library's own copies of the previews among [songs] that were added,
     * by the previews' IDs. Looks up the ones it does not know yet; [state]
     * tells when they are there.
     */
    fun libraryCopies(songs: List<Song>): Map<String, Song> {
        val state = _state.value
        val copies = mutableMapOf<String, Song>()
        val unknown = mutableMapOf<String, String>()
        for (song in songs) {
            val acquisition = CompanionAddItem.of(song)?.let(state::acquisition)
                ?.takeIf { it.state == CompanionAcquireSuccessState.Ready } ?: continue
            val id = acquisition.librarySongIds.firstOrNull() ?: continue
            val copy = state.songs[id]
            if (copy != null) copies[song.id] = copy else unknown[id] = acquisition.title
        }
        // The list is read every two seconds while something is on its way.
        if (unknown != copiesAskedFor) {
            copiesAskedFor = unknown
            lookUp(unknown.toList())
        }
        return copies
    }

    private fun canAdd(state: CompanionState): Boolean =
        state.isConnected && state.capabilities?.modules?.acquisition?.enabled == true

    /** Reads the list once, then every two seconds while something is on its way. */
    private suspend fun follow() {
        while (true) {
            val before = edits
            runSuspendCatching { companion.call { it.acquisitions() } }
                .onSuccess { if (before == edits) show(it.acquisitions) }
            _state.first { it.isWorking }
            delay(POLL_MS)
        }
    }

    /**
     * A server without a Navidrome account leaves finding the songs it added
     * to the clients: the core looks with this device's sign-in, now and
     * every few minutes until all are there.
     */
    private suspend fun findAddedSongs() {
        _state.map { it.pending }.distinctUntilChanged().collectLatest { pending ->
            if (pending.isEmpty()) return@collectLatest
            while (true) {
                runSuspendCatching { companion.call { it.findAddedSongs() } }
                    .onSuccess {
                        edits++
                        show(it.acquisitions)
                    }
                delay(FIND_AGAIN_MS)
            }
        }
    }

    /** Why the server cannot add to the library; null when it can. */
    private fun unavailableReason(t: Translations): String? {
        val state = companion.state.value
        if (canAdd(state)) return null
        val capabilities = state.capabilities.takeIf { state.isConnected } ?: return t.t("companion.unreachable")
        val acquisition = capabilities.modules.acquisition ?: return t.t("companion.add.unsupported")
        return t.t("companion.add.unavailable", "reason" to (acquisition.reason ?: "—"))
    }

    /**
     * Adds [item] to the library, or tries a failed one again. Where the
     * server cannot add, it says why.
     */
    fun add(item: CompanionAddItem) {
        unavailableReason(strings())?.let { return toaster.info(it) }
        val failed = _state.value.acquisition(item)?.takeIf { it.state == CompanionAcquireSuccessState.Failed }
        send(item, onDone = { startedHere += it.id }) { client ->
            if (failed != null) {
                client.retryAcquisition(CompanionRetryAcquisitionPayload(failed.id))
            } else {
                client.acquire(
                    CompanionAcquirePayload(
                        album = item.album,
                        artist = item.artist,
                        durationSec = item.durationSec,
                        externalId = item.externalId,
                        provider = item.provider,
                        title = item.title,
                        type = item.type,
                    ),
                )
            }
        }
    }

    fun stop(item: CompanionAddItem) {
        val id = _state.value.acquisition(item)?.id ?: return
        startedHere -= id
        send(item) { it.cancelAcquisition(CompanionCancelAcquisitionPayload(id)) }
    }

    /** Tells that [item] waits for a review on the server. */
    fun explainAttention(item: CompanionAddItem) =
        toaster.info(strings().t("companion.add.needsAttention", "title" to item.title))

    /** Sends a request and puts its answer straight into the list. */
    private fun send(
        item: CompanionAddItem,
        onDone: (CompanionAcquireSuccess) -> Unit = {},
        operation: suspend (CompanionClient) -> CompanionAcquireSuccess,
    ) {
        if (item.key in _state.value.requests) return
        _state.update { it.copy(requests = it.requests + item.key) }
        scope.launch {
            try {
                val acquisition = companion.call(operation)
                onDone(acquisition)
                edits++
                show(listOf(acquisition) + _state.value.acquisitions.orEmpty().filter { it.id != acquisition.id })
            } catch (cancelled: CancellationException) {
                throw cancelled
            } catch (error: Exception) {
                toaster.error(CompanionFailure.from(error).message(strings()))
            } finally {
                _state.update { it.copy(requests = it.requests - item.key) }
            }
        }
    }

    private fun show(list: List<CompanionAcquireSuccess>) {
        val known = _state.value.acquisitions?.associateBy { it.id }
        _state.update { it.copy(acquisitions = list) }
        // The first list of a connection is where it starts from.
        if (known == null) return
        val arrived = mutableListOf<CompanionAcquireSuccess>()
        for (item in list) {
            val last = known[item.id]
            // One that was never seen working had nothing to wait for, and one
            // with songs to be found arrives with each that is.
            if (item.state == CompanionAcquireSuccessState.Ready && last != null) {
                val isNew = if (last.state == item.state) item.titlesLeft < last.titlesLeft else item.titlesLeft == 0
                if (isNew) arrived += item
            }
            if (item.state.isActive || last?.state == item.state) continue
            if (item.id !in startedHere) continue
            if (item.state == CompanionAcquireSuccessState.NeedsAttention) {
                toaster.info(strings().t("companion.add.needsAttention", "title" to item.title))
            } else if (item.state == CompanionAcquireSuccessState.Failed) {
                toaster.error(
                    strings().t(
                        "companion.add.failed",
                        "title" to item.title,
                        "message" to item.error?.message.orEmpty(),
                    ),
                )
            }
        }
        if (arrived.isEmpty()) return
        companion.expireExplore()
        onArrived()
        lookUp(
            arrived.filter { it.type == CompanionDiscoveryType.Track }
                .mapNotNull { item -> item.librarySongIds.firstOrNull()?.let { it to item.title } },
        )
        _state.update { it.copy(arrivals = it.arrivals + 1) }
    }

    private fun findSongs(results: List<CompanionDiscoveryResult>) {
        val state = _state.value
        lookUp(results.mapNotNull { result -> state.librarySongId(result)?.let { it to result.title } })
    }

    private fun lookUp(titles: List<Pair<String, String>>) {
        val wanted = titles.filter { it.first !in _state.value.songs }.toMap()
        if (wanted.isEmpty()) return
        val current = companion.generation.value
        scope.launch {
            // Not there, or no answer: the source's copy plays.
            val songs = runSuspendCatching { loadSongs(wanted.keys.toList()) }.getOrNull() ?: return@launch
            if (current != companion.generation.value) return@launch
            val found = songs.filter { song -> wanted[song.id]?.let { isSameCompanionTitle(it, song.title) } == true }
            if (found.isNotEmpty()) _state.update { it.copy(songs = it.songs + found.associateBy(Song::id)) }
        }
    }

    private companion object {
        const val POLL_MS = 2_000L
        const val FIND_AGAIN_MS = 5 * 60_000L
    }
}

/**
 * Whether a library song can be the one a source names. This device's
 * Navidrome may be another than the Companion Server's, where the ID could
 * name any song. A source often adds words to a title, so one title only has
 * to hold the other (`isSameTitle` in the core's `acquisition.ts`).
 */
internal fun isSameCompanionTitle(source: String, library: String): Boolean {
    fun plain(title: String) = Normalizer.normalize(title, Normalizer.Form.NFKC).lowercase()
        .codePoints().filter { Character.isLetterOrDigit(it) || Character.getType(it) == Character.OTHER_NUMBER.toInt() }
        .collect(::StringBuilder, StringBuilder::appendCodePoint, StringBuilder::append).toString()
    val a = plain(source)
    val b = plain(library)
    if (a.isEmpty() || b.isEmpty()) return source.trim() == library.trim()
    return b in a || a in b
}
