package github.realtvop.aonsoku.data.companion

import android.os.SystemClock
import android.util.LruCache
import github.realtvop.aonsoku.data.runSuspendCatching
import github.realtvop.aonsoku.i18n.Translations
import github.realtvop.aonsoku.plugins.core.CoreRuntimeBridge
import github.realtvop.aonsoku.plugins.data.CompanionPreviewIds
import github.realtvop.aonsoku.sdk.generated.CompanionCapabilities
import github.realtvop.aonsoku.sdk.generated.CompanionClient
import github.realtvop.aonsoku.sdk.generated.CompanionConnectionInfo
import github.realtvop.aonsoku.sdk.generated.CompanionDiscoveryResult
import github.realtvop.aonsoku.sdk.generated.CompanionDiscoveryType
import github.realtvop.aonsoku.sdk.generated.CompanionExplore
import github.realtvop.aonsoku.sdk.generated.CompanionExplorePayload
import github.realtvop.aonsoku.sdk.generated.CompanionFeedPage
import github.realtvop.aonsoku.sdk.generated.CompanionFeedPayload
import github.realtvop.aonsoku.sdk.generated.CompanionItemPage
import github.realtvop.aonsoku.sdk.generated.CompanionItemPayload
import github.realtvop.aonsoku.sdk.generated.CompanionItemType
import github.realtvop.aonsoku.sdk.generated.CompanionLookupKind
import github.realtvop.aonsoku.sdk.generated.CompanionProvider
import github.realtvop.aonsoku.sdk.generated.CompanionProviderStatus
import github.realtvop.aonsoku.sdk.generated.CompanionSearch
import github.realtvop.aonsoku.sdk.generated.CompanionSearchPayload
import github.realtvop.aonsoku.sdk.generated.CompanionSectionMore
import github.realtvop.aonsoku.sdk.generated.CompanionSetConnectionPayload
import github.realtvop.aonsoku.sdk.generated.CompanionStationNext
import github.realtvop.aonsoku.sdk.generated.CompanionStationNextPayload
import github.realtvop.aonsoku.sdk.generated.CompanionStations
import github.realtvop.aonsoku.sdk.generated.CompanionStationsPayload
import kotlinx.coroutines.CancellationException
import kotlinx.coroutines.CoroutineScope
import kotlinx.coroutines.CoroutineStart
import kotlinx.coroutines.Deferred
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.async
import kotlinx.coroutines.flow.MutableStateFlow
import kotlinx.coroutines.flow.SharingStarted
import kotlinx.coroutines.flow.StateFlow
import kotlinx.coroutines.flow.asStateFlow
import kotlinx.coroutines.flow.map
import kotlinx.coroutines.flow.stateIn
import kotlinx.coroutines.flow.update
import kotlinx.coroutines.launch
import kotlinx.coroutines.sync.Mutex
import kotlinx.coroutines.sync.withLock
import kotlinx.coroutines.withContext
import okhttp3.HttpUrl
import okhttp3.HttpUrl.Companion.toHttpUrlOrNull
import okhttp3.OkHttpClient
import okhttp3.Request
import org.json.JSONObject
import java.util.concurrent.ConcurrentHashMap
import java.util.concurrent.TimeUnit

/** Something the Companion screens load: its value, whether a load is under way, and why the last one failed. */
data class CompanionLoad<T>(
    val value: T? = null,
    val isLoading: Boolean = false,
    val failure: CompanionFailure? = null,
)

/** How the saved Companion Server answers. */
sealed interface CompanionStatus {
    /** No server is saved on this device. */
    data object NotConfigured : CompanionStatus

    /** The server is being asked for its capabilities. */
    data object Checking : CompanionStatus

    data object Connected : CompanionStatus

    /** No answer from the server. */
    data object Unreachable : CompanionStatus

    /** The server rejected this device's token. */
    data object Unauthorized : CompanionStatus

    /** Any other failure. */
    data class Failed(val failure: CompanionFailure) : CompanionStatus

    /** The line to show for a failed status; null otherwise. */
    fun message(strings: Translations): String? = when (this) {
        Unreachable -> strings.t("companion.unreachable")
        Unauthorized -> strings.t("companion.unauthorized")
        is Failed -> failure.message(strings)
        NotConfigured, Checking, Connected -> null
    }
}

/** A provider's album, artist or playlist page (`Companion.item`). */
data class CompanionPageRef(
    val provider: String,
    val kind: CompanionLookupKind,
    val externalId: String,
)

/**
 * The device's Companion connection as the screens see it. The address and
 * whether a token is saved come from `Companion.connection`; the token itself
 * never leaves secure storage.
 */
data class CompanionState(
    /** The saved server address; null when none is saved. */
    val address: String? = null,
    val hasToken: Boolean = false,
    val status: CompanionStatus = CompanionStatus.NotConfigured,
    /** What the server offers, from its last capabilities check. */
    val capabilities: CompanionCapabilities? = null,
) {
    val isConfigured: Boolean get() = address != null
    val isConnected: Boolean get() = status == CompanionStatus.Connected
    val providers: List<CompanionProvider> get() = capabilities?.providers.orEmpty()

    /** The server's Discover module is on. */
    val discoverEnabled: Boolean get() = capabilities?.modules?.discovery?.enabled == true

    /** Providers a search can ask; each searches tracks, albums and playlists. */
    val searchProviders: List<CompanionProvider> get() = providers.filter { it.supportsSearch }

    /** Whether a provider fills Explore's landing with feeds. */
    val hasFeeds: Boolean get() = providers.any { !it.feeds.isNullOrEmpty() }

    /** Whether a provider has stations, for Explore's Stations shelf. */
    val hasStations: Boolean
        get() = providers.any { it.stations == true && it.status != CompanionProviderStatus.Unavailable }

    fun providerName(id: String): String = providers.firstOrNull { it.id == id }?.rpcName ?: id

    /** Whether [provider] has [kind] pages (`lookup`). */
    fun hasPages(provider: String, kind: CompanionLookupKind): Boolean =
        providers.firstOrNull { it.id == provider }?.lookup?.contains(kind.wireName) == true

    /** The page a result opens (an album, artist or playlist), when its provider has one. */
    fun pageOf(result: CompanionDiscoveryResult): CompanionPageRef? {
        val kind = when (result.type) {
            CompanionItemType.Album -> CompanionLookupKind.Album
            CompanionItemType.Artist -> CompanionLookupKind.Artist
            CompanionItemType.Playlist -> CompanionLookupKind.Playlist
            CompanionItemType.Station, CompanionItemType.Track -> return null
        }
        return CompanionPageRef(result.provider, kind, result.externalId).takeIf { hasPages(it.provider, kind) }
    }

    /** The artist page of a result (from its `artistId`), when there is one. */
    fun artistPageOf(result: CompanionDiscoveryResult): CompanionPageRef? {
        val id = result.artistId?.takeIf { it.isNotEmpty() } ?: return null
        return CompanionPageRef(result.provider, CompanionLookupKind.Artist, id)
            .takeIf { hasPages(it.provider, CompanionLookupKind.Artist) }
    }

    /** The album page of a track (from its `albumId`), when there is one. */
    fun albumPageOf(result: CompanionDiscoveryResult): CompanionPageRef? {
        val id = result.albumId?.takeIf { it.isNotEmpty() } ?: return null
        return CompanionPageRef(result.provider, CompanionLookupKind.Album, id)
            .takeIf { hasPages(it.provider, CompanionLookupKind.Album) }
    }
}

/** The wire value of a page kind: `album`, `artist` or `playlist`. */
val CompanionLookupKind.wireName: String get() = name.lowercase()

/**
 * The optional Companion Server, over the core's `Companion.*` RPCs: the
 * connection, what the server offers, and Discover (search, Explore, See all,
 * provider pages and stations). The core owns every request and the token;
 * this repository only reads the token from the core's secure storage to load
 * artwork, keeps it in memory, and never logs or persists it.
 *
 * The connection belongs to the device, not to the signed-in account: it
 * survives sign-out and account switches; [reset] only drops what was
 * loaded. Answers are guarded by [generation], so a late answer for an old
 * connection is dropped.
 */
class CompanionRepository(
    private val client: suspend () -> CompanionClient,
    private val bridge: suspend () -> CoreRuntimeBridge,
    http: OkHttpClient,
    private val scope: CoroutineScope,
) {
    private val _state = MutableStateFlow(CompanionState())
    private val _explore = MutableStateFlow(CompanionLoad<CompanionExplore>())
    private val _stations = MutableStateFlow(CompanionLoad<CompanionStations>())
    private val _generation = MutableStateFlow(0L)

    /** The connection, its status and capabilities. */
    val state: StateFlow<CompanionState> = _state.asStateFlow()

    /** A server address is saved on this device. */
    val configured: StateFlow<Boolean> = derived(false) { it.isConfigured }

    /** The saved server address. */
    val address: StateFlow<String?> = derived(null) { it.address }

    val status: StateFlow<CompanionStatus> = derived(CompanionStatus.NotConfigured) { it.status }

    val capabilities: StateFlow<CompanionCapabilities?> = derived(null) { it.capabilities }

    /** Explore's landing: every provider's feeds as sections. */
    val explore: StateFlow<CompanionLoad<CompanionExplore>> = _explore.asStateFlow()

    /** Every provider's stations, for Explore's Stations shelf. */
    val stations: StateFlow<CompanionLoad<CompanionStations>> = _stations.asStateFlow()

    /**
     * Bumped when the connection changes or the account's loaded data is
     * dropped. Pages reload when it changes; calls that were under way when
     * it changed end with a [CancellationException] instead of answering.
     */
    val generation: StateFlow<Long> = _generation.asStateFlow()

    /** Gets the results of every answer; [CompanionLibrary] looks for the library's copies. */
    internal var onResults: ((List<CompanionDiscoveryResult>) -> Unit)? = null

    private var exploreLoadedAt: Long? = null

    /** The server address and token, for artwork URLs only. */
    @Volatile private var credential: Credential? = null
    @Volatile private var credentialRead = false
    private val credentialLock = Mutex()

    private val artworkClient = http.newBuilder().callTimeout(30, TimeUnit.SECONDS).build()
    private val artwork = object : LruCache<String, ByteArray>(ARTWORK_CACHE_BYTES) {
        override fun sizeOf(key: String, value: ByteArray): Int = value.size
    }
    private val artworkLoads = ConcurrentHashMap<String, Deferred<ByteArray?>>()

    private class Credential(val base: HttpUrl, val token: String?)

    private fun <T> derived(initial: T, select: (CompanionState) -> T): StateFlow<T> =
        _state.map(select).stateIn(scope, SharingStarted.Eagerly, initial)

    // region Connection

    /** Reads the saved connection and checks the server; called when an account starts. */
    fun start() {
        scope.launch { refresh() }
    }

    /**
     * Drops what was loaded for the account (the connection stays: it
     * belongs to the device), when the account ends or changes.
     */
    fun reset() {
        _generation.update { it + 1 }
        clearLoaded()
    }

    /** Reads the saved connection again and checks the server. */
    suspend fun refresh() {
        val current = _generation.value
        try {
            val info = client().connection()
            if (current != _generation.value) return
            loadCredential(info)
            _state.update { it.copy(address = info.url, hasToken = info.hasToken) }
            if (info.url == null) {
                _state.update { it.copy(status = CompanionStatus.NotConfigured, capabilities = null) }
                return
            }
            if (_state.value.capabilities == null) _state.update { it.copy(status = CompanionStatus.Checking) }
            val capabilities = client().capabilities()
            if (current != _generation.value) return
            val unauthorized = capabilities.auth.required && capabilities.auth.authenticated == false
            _state.update {
                it.copy(
                    capabilities = capabilities,
                    status = if (unauthorized) CompanionStatus.Unauthorized else CompanionStatus.Connected,
                )
            }
        } catch (cancelled: CancellationException) {
            throw cancelled
        } catch (error: Exception) {
            if (current != _generation.value) return
            val failure = CompanionFailure.from(error)
            _state.update {
                it.copy(status = if (it.isConfigured) failure.toStatus() else CompanionStatus.NotConfigured)
            }
        }
    }

    /**
     * Saves a server and checks it. A blank [token] keeps the token already
     * saved. Throws a [CompanionFailure] when the address cannot be saved;
     * a server that does not answer shows in [status] instead.
     */
    suspend fun connect(url: String, token: String = ""): CompanionStatus {
        _generation.update { it + 1 }
        clearLoaded()
        try {
            val info = client().setConnection(
                CompanionSetConnectionPayload(token = token.trim().ifEmpty { null }, url = url.trim()),
            )
            loadCredential(info)
            _state.value = CompanionState(
                address = info.url,
                hasToken = info.hasToken,
                status = if (info.url == null) CompanionStatus.NotConfigured else CompanionStatus.Checking,
            )
        } catch (cancelled: CancellationException) {
            throw cancelled
        } catch (error: Exception) {
            throw CompanionFailure.from(error)
        }
        refresh()
        return _state.value.status
    }

    /** Forgets the server and its token on this device. */
    suspend fun disconnect() {
        _generation.update { it + 1 }
        try {
            client().clearConnection()
        } catch (cancelled: CancellationException) {
            throw cancelled
        } catch (error: Exception) {
            throw CompanionFailure.from(error)
        }
        credential = null
        credentialRead = true
        _state.value = CompanionState()
        clearLoaded()
    }

    private fun clearLoaded() {
        _explore.value = CompanionLoad()
        _stations.value = CompanionLoad()
        exploreLoadedAt = null
        artworkLoads.values.forEach { it.cancel() }
        artworkLoads.clear()
        artwork.evictAll()
    }

    private suspend fun loadCredential(info: CompanionConnectionInfo) {
        credentialLock.withLock {
            credential = if (info.url == null) null else readCredential(info.credentialKey)
            credentialRead = true
        }
    }

    private suspend fun readCredential(key: String): Credential? {
        val text = runSuspendCatching { bridge().readCompanionConnection(key) }.getOrNull() ?: return null
        val record = runCatching { JSONObject(text) }.getOrNull() ?: return null
        val url = record.optString("url").takeIf { it.isNotEmpty() } ?: return null
        val base = (if (url.endsWith("/")) url else "$url/").toHttpUrlOrNull() ?: return null
        return Credential(base, record.optString("token").takeIf { it.isNotEmpty() })
    }

    /** A preview queue restored at launch can ask for artwork before [refresh] ran. */
    private suspend fun ensureCredential() {
        if (credentialRead) return
        val info = runSuspendCatching { client().connection() }.getOrNull() ?: return
        if (!credentialRead) loadCredential(info)
    }

    /**
     * An absolute URL for a media or artwork path the server returned. Image
     * loaders cannot send headers, so the token rides in `?token=` (the
     * server redacts it from its logs), and only on the server's own origin;
     * provider URLs stay as they are. Built only to load, never kept.
     */
    private fun mediaUrl(path: String): HttpUrl? {
        val credential = credential ?: return null
        val base = credential.base
        val resolved = base.resolve(path) ?: return null
        val sameOrigin = resolved.scheme == base.scheme && resolved.host == base.host && resolved.port == base.port
        val token = credential.token
        if (!sameOrigin || token.isNullOrEmpty()) return resolved
        return resolved.newBuilder().removeAllQueryParameters("token").addQueryParameter("token", token).build()
    }

    // endregion

    // region Artwork

    /**
     * Cover art for a result or preview song, by its path (a result's
     * `artworkUrl`). Kept in memory, keyed by the path, never by the URL with
     * its token; null without a connection or when the server has none.
     */
    suspend fun artworkData(path: String): ByteArray? {
        if (path.isEmpty()) return null
        artwork.get(path)?.let { return it }
        val created = scope.async(Dispatchers.IO, start = CoroutineStart.LAZY) { downloadArtwork(path) }
        val existing = artworkLoads.putIfAbsent(path, created)
        if (existing != null) {
            created.cancel()
            return existing.await()
        }
        created.invokeOnCompletion { artworkLoads.remove(path, created) }
        created.start()
        return created.await()
    }

    /** The artwork of a preview cover ID (`companion-preview:<path>`); null for any other ID. */
    suspend fun previewArtwork(coverArtId: String): ByteArray? =
        CompanionPreviewIds.path(coverArtId)?.let { artworkData(it) }

    private suspend fun downloadArtwork(path: String): ByteArray? {
        val generation = _generation.value
        ensureCredential()
        val url = mediaUrl(path) ?: return null
        val data = withContext(Dispatchers.IO) {
            runSuspendCatching {
                artworkClient.newCall(Request.Builder().url(url).get().build()).execute().use { response ->
                    val body = response.body
                    if (response.code != 200 || body == null) return@use null
                    if (body.contentLength() > MAX_ARTWORK_BYTES) return@use null
                    body.bytes().takeIf { it.isNotEmpty() && it.size <= MAX_ARTWORK_BYTES }
                }
            }.getOrNull()
        } ?: return null
        if (generation == _generation.value) artwork.put(path, data)
        return data
    }

    // endregion

    // region Discover

    /**
     * Searches [providers] (all of them when empty) for [query]. A blank
     * query answers with no results without asking the server.
     */
    suspend fun search(
        query: String,
        type: CompanionDiscoveryType = CompanionDiscoveryType.Track,
        providers: List<String> = emptyList(),
    ): CompanionSearch {
        val trimmed = query.trim()
        if (trimmed.isEmpty()) return CompanionSearch(providerErrors = emptyList(), query = "", results = emptyList())
        return call { it.search(CompanionSearchPayload(limit = null, providers = providers, query = trimmed, type = type)) }
            .also { onResults?.invoke(it.results) }
    }

    /**
     * Loads Explore's landing into [explore] unless it is under 15 minutes
     * old, or whatever its age with [refresh], which also skips the server's
     * cache.
     */
    suspend fun loadExplore(refresh: Boolean = false) {
        val loadedAt = exploreLoadedAt
        if (!refresh && _explore.value.value != null && loadedAt != null &&
            SystemClock.elapsedRealtime() - loadedAt < EXPLORE_MAX_AGE_MS
        ) {
            return
        }
        if (load(_explore) { it.explore(CompanionExplorePayload(refresh = refresh.takeIf { it })) }) {
            exploreLoadedAt = SystemClock.elapsedRealtime()
            _explore.value.value?.let { explore -> onResults?.invoke(explore.sections.flatMap { it.items }) }
        }
    }

    /** Loads Explore again at its next visit: the library has something new. */
    internal fun expireExplore() {
        exploreLoadedAt = null
    }

    /** Loads the stations into [stations] unless they are loaded, or again with [refresh]. */
    suspend fun loadStations(refresh: Boolean = false) {
        if (!refresh && _stations.value.value != null) return
        load(_stations) { it.stations(CompanionStationsPayload(refresh = refresh.takeIf { it })) }
    }

    /** A page of a section's See all: [cursor] is its `more.cursor`, then the page's `nextCursor`. */
    suspend fun feed(provider: String, feed: String, cursor: String): CompanionFeedPage =
        call { it.feed(CompanionFeedPayload(cursor = cursor, feed = feed, limit = null, provider = provider)) }
            .also { page -> onResults?.invoke(page.sections.flatMap { it.items }) }

    /** The first page of a section's See all, or a later one with [cursor]. */
    suspend fun feed(more: CompanionSectionMore, cursor: String? = null): CompanionFeedPage =
        feed(more.provider, more.feed, cursor ?: more.cursor)

    /** A provider's album, artist or playlist page. */
    suspend fun item(provider: String, kind: CompanionLookupKind, externalId: String): CompanionItemPage =
        call { it.item(CompanionItemPayload(externalId = externalId, kind = kind, provider = provider)) }
            .also { page -> onResults?.invoke(page.sections.flatMap { it.items }) }

    suspend fun item(page: CompanionPageRef): CompanionItemPage = item(page.provider, page.kind, page.externalId)

    /** Every provider's stations, without keeping them in [stations]. */
    suspend fun stations(refresh: Boolean = false): CompanionStations =
        call { it.stations(CompanionStationsPayload(refresh = refresh.takeIf { it })) }

    /** The next tracks of a station; [CompanionStationPlayer] plays them. */
    suspend fun stationNext(payload: CompanionStationNextPayload): CompanionStationNext =
        call { it.stationNext(payload) }

    // endregion

    /**
     * Runs a Companion RPC: failures become [CompanionFailure]s, and an
     * answer for a connection that changed meanwhile is dropped.
     */
    internal suspend fun <T> call(operation: suspend (CompanionClient) -> T): T {
        val current = _generation.value
        val value = try {
            operation(client())
        } catch (cancelled: CancellationException) {
            throw cancelled
        } catch (error: Exception) {
            if (current != _generation.value) throw CancellationException("The Companion connection changed")
            throw CompanionFailure.from(error)
        }
        if (current != _generation.value) throw CancellationException("The Companion connection changed")
        return value
    }

    /** Loads into [target]; true when it succeeded for the current connection. */
    private suspend fun <T> load(
        target: MutableStateFlow<CompanionLoad<T>>,
        operation: suspend (CompanionClient) -> T,
    ): Boolean {
        val current = _generation.value
        target.update { it.copy(isLoading = true) }
        return try {
            val value = call(operation)
            target.value = CompanionLoad(value = value)
            true
        } catch (cancelled: CancellationException) {
            if (current == _generation.value) target.update { it.copy(isLoading = false) }
            throw cancelled
        } catch (error: Exception) {
            if (current == _generation.value) {
                target.update { it.copy(isLoading = false, failure = CompanionFailure.from(error)) }
            }
            false
        }
    }

    private fun CompanionFailure.toStatus(): CompanionStatus = when {
        isUnauthorized -> CompanionStatus.Unauthorized
        isUnreachable -> CompanionStatus.Unreachable
        else -> CompanionStatus.Failed(this)
    }

    private companion object {
        const val EXPLORE_MAX_AGE_MS = 15 * 60 * 1000L
        const val ARTWORK_CACHE_BYTES = 16 * 1024 * 1024
        const val MAX_ARTWORK_BYTES = 8 * 1024 * 1024
    }
}
