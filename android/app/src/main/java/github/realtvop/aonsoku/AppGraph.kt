package github.realtvop.aonsoku

import android.app.Application
import android.os.SystemClock
import androidx.compose.runtime.staticCompositionLocalOf
import github.realtvop.aonsoku.actions.LibraryActions
import github.realtvop.aonsoku.data.AlbumTrackCovers
import github.realtvop.aonsoku.data.HomeCache
import github.realtvop.aonsoku.data.LibraryChange
import github.realtvop.aonsoku.data.LibraryRepository
import github.realtvop.aonsoku.data.LibrarySyncCoordinator
import github.realtvop.aonsoku.data.NetworkMonitor
import github.realtvop.aonsoku.data.PlayHistory
import github.realtvop.aonsoku.data.ShuffleExclusions
import github.realtvop.aonsoku.data.api.ApiException
import github.realtvop.aonsoku.data.companion.CompanionLibrary
import github.realtvop.aonsoku.data.companion.CompanionRepository
import github.realtvop.aonsoku.data.companion.CompanionStationPlayer
import github.realtvop.aonsoku.data.coordination.COORDINATION_CAPABILITIES
import github.realtvop.aonsoku.data.coordination.CoordinationManager
import github.realtvop.aonsoku.data.coordination.DeviceSnapshot
import github.realtvop.aonsoku.data.image.ArtworkStore
import github.realtvop.aonsoku.data.lyrics.CoreLyricsHostAdapter
import github.realtvop.aonsoku.data.lyrics.LyricsRepository
import github.realtvop.aonsoku.data.lyrics.LyricsStore
import github.realtvop.aonsoku.data.offline.OfflineManager
import github.realtvop.aonsoku.data.runSuspendCatching
import github.realtvop.aonsoku.i18n.I18n
import github.realtvop.aonsoku.i18n.Translations
import github.realtvop.aonsoku.player.PlayerController
import github.realtvop.aonsoku.plugins.AppServices
import github.realtvop.aonsoku.plugins.coordination.LegacyCoordinationRegistration
import github.realtvop.aonsoku.plugins.core.CoreHostPlatform
import github.realtvop.aonsoku.plugins.core.CoreRuntimeBridge
import github.realtvop.aonsoku.plugins.core.StreamCache
import github.realtvop.aonsoku.sdk.generated.AccountScope
import github.realtvop.aonsoku.sdk.generated.CoordinationConnectInput
import github.realtvop.aonsoku.sdk.generated.CoreRpcClient
import github.realtvop.aonsoku.sdk.generated.HostNowPlayingInfo
import github.realtvop.aonsoku.sdk.generated.HostSystemMediaCommand
import github.realtvop.aonsoku.session.SessionManager
import github.realtvop.aonsoku.session.SessionState
import github.realtvop.aonsoku.settings.SettingsRepository
import github.realtvop.aonsoku.ui.components.Toaster
import java.io.File
import java.util.concurrent.TimeUnit
import kotlinx.coroutines.CoroutineScope
import kotlinx.coroutines.CoroutineStart
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.Job
import kotlinx.coroutines.SupervisorJob
import kotlinx.coroutines.flow.MutableStateFlow
import kotlinx.coroutines.flow.asStateFlow
import kotlinx.coroutines.flow.collectLatest
import kotlinx.coroutines.flow.combine
import kotlinx.coroutines.flow.distinctUntilChanged
import kotlinx.coroutines.flow.distinctUntilChangedBy
import kotlinx.coroutines.flow.map
import kotlinx.coroutines.flow.mapNotNull
import kotlinx.coroutines.launch
import okhttp3.OkHttpClient
import org.json.JSONObject

/**
 * Application-scoped object graph of the native app. It sits on top of the
 * long-lived native services in `:core` and outlives every Activity.
 */
class AppGraph(
    val application: Application,
    /** Where LRCLIB is asked for lyrics; tests point it at a server of their own. */
    lrcLibUrl: String = LyricsRepository.LRCLIB_URL,
    private val corePlatform: CoreHostPlatform? = null,
) {
    val scope = CoroutineScope(SupervisorJob() + Dispatchers.Main.immediate)
    val services: AppServices = AppServices.getInstance(application)
    val settings = SettingsRepository(services.preferences, scope)
    private var needsServerRestart = false
    private val lyricsHost = CoreLyricsHostAdapter(
        library = services.library,
        settings = settings,
        owner = ::lyricsOwner,
        store = LyricsStore(
            choices = File(application.filesDir, "lyrics"),
            cache = File(application.cacheDir, "lyrics"),
        ),
    )

    internal suspend fun coreBridge(): CoreRuntimeBridge = (
        corePlatform?.let { services.coreBridge(lyricsHost, platform = it) } ?: services.coreBridge(lyricsHost)
    ).also { bridge ->
        bridge.observeSubsonicTransportFailures {
            scope.launch {
                if (session.admittedBridge === bridge) network.onRequestFailed()
            }
        }
    }

    /** The admitted account's runtime; at launch, once the core has admitted it. */
    private suspend fun accountBridge(): CoreRuntimeBridge {
        session.awaitAdmission()
        return session.admittedBridge ?: throw ApiException.NotSignedIn()
    }

    internal suspend fun accountClient(): CoreRpcClient = accountBridge().client

    val session = SessionManager(
        authentication = services.authentication,
        preferences = services.preferences,
        settings = settings,
        scope = scope,
        bridge = ::coreBridge,
        stageLegacyLibrary = services::stageLegacyCoreLibrary,
        hasLegacyLibrary = {
            settings.current.pinnedHome.isNotEmpty() ||
                services.preferences.getQueueState() != null ||
                services.preferences.getPlayHistory(1).isNotEmpty() ||
                services.library.hasLegacyAccountData()
        },
        shutdownBridge = { services.shutdownCoreBridge() },
        resetUnreadableCoreData = services::resetUnreadableCoreData,
        audioCache = services.audioCache,
        clearAccountData = ::clearAccountData,
        stopAccountServices = ::stopSessionServices,
    )
    private fun lyricsOwner() = session.accountRevision()

    val toaster = Toaster()

    val httpClient: OkHttpClient = OkHttpClient.Builder()
        .connectTimeout(15, TimeUnit.SECONDS)
        .readTimeout(60, TimeUnit.SECONDS)
        .build()
    val network = NetworkMonitor(application, scope) {
        session.credentials != null && session.isServerReachable()
    }

    /** The optional Companion Server; its connection belongs to the device, not to the account. */
    val companion = CompanionRepository(
        client = { accountClient().rpcCompanion },
        bridge = { accountBridge() },
        http = httpClient,
        scope = scope,
    )
    val artwork = ArtworkStore(services.library, network, scope, previewArtwork = companion::previewArtwork)

    /** Albums of the account whose songs keep their own covers. */
    val trackCovers = AlbumTrackCovers(client = ::accountClient, scope = scope)

    /** Songs and albums of the account left out of shuffles. */
    val shuffleExclusions = ShuffleExclusions(client = ::accountClient, scope = scope)
    val playHistory = PlayHistory(
        client = ::accountClient,
        preferences = services.preferences,
        settings = settings,
        scope = scope,
    )
    val library = LibraryRepository(
        core = ::accountClient, network = network,
        hasSynced = { settings.current.cache.lastSyncedAt != null },
        favoritePlaylistTitle = { strings().t("favorites.playlistTitle") },
    )
    val homeCache = HomeCache(services.preferences) { accountClient().library }
    val lyrics = LyricsRepository(
        admittedClient = { session.admittedBridge?.client?.lyrics },
        owner = ::lyricsOwner,
        songs = library,
        settings = settings,
        network = network,
        host = lyricsHost,
        credentials = { session.credentials },
        lrcLibUrl = lrcLibUrl,
    )
    val offline = OfflineManager(
        cache = services.audioCache,
        library = services.library,
        repository = library,
        settings = settings,
        trackCoverAlbumIds = trackCovers.albumIds,
        network = network,
        artwork = artwork,
        lyrics = lyrics,
        toaster = toaster,
        strings = ::strings,
        scope = scope,
        offline = { accountClient().offline },
        clearStreams = { StreamCache.clear(application) },
    )
    val sync = LibrarySyncCoordinator(
        core = { accountClient().sync },
        network = network,
        settings = settings,
        scope = scope,
        onSynced = {
            library.notifyChanged(LibraryChange.Library)
            offline.onLibrarySynced()
        },
    )

    /** Adds the Companion sources' songs to the library and finds the library's own copies. */
    val companionLibrary = CompanionLibrary(
        companion = companion,
        loadSongs = { library.songsByIds(it).values },
        toaster = toaster,
        strings = ::strings,
        onArrived = sync::syncArrivals,
        scope = scope,
    )
    val player = PlayerController(
        context = application,
        scope = scope,
        settings = settings,
        library = library,
        preferences = services.preferences,
        toaster = toaster,
        strings = ::strings,
        client = ::accountClient,
        trackCoverAlbumIds = trackCovers.albumIds,
        shuffleExclusions = shuffleExclusions,
        history = playHistory,
        network = network,
        offline = offline,
    )
    val actions = LibraryActions(
        scope = scope,
        library = library,
        player = player,
        offline = offline,
        settings = settings,
        toaster = toaster,
        strings = ::strings,
    )

    /** A Companion station playing on this device. */
    val companionStation = CompanionStationPlayer(
        companion = companion,
        player = player,
        toaster = toaster,
        strings = ::strings,
        scope = scope,
    )
    val coordination = CoordinationManager(
        context = application,
        bridge = ::accountBridge,
        importLegacy = ::importLegacyCoordination,
        retireLegacy = ::retireLegacyCoordination,
        showSystemMedia = ::projectRemoteMedia,
        player = player,
        network = network,
        toaster = toaster,
        strings = ::strings,
        scope = scope,
    )

    /** Strings for the current language, for code that runs outside composition. */
    fun strings(): Translations = I18n.load(application, settings.current.language)

    init {
        // The notification and media session load preview covers with the
        // device's Companion connection, never from the Subsonic server.
        services.companionPreviewArtwork = companion::previewArtwork
        keepCopiesInHistory()
    }

    /**
     * Puts the library's own copy in the place of a source's song in the play
     * history, once the song was added and its copy is known. It is saved
     * there, as the server lists only its latest requests.
     */
    private fun keepCopiesInHistory() {
        scope.launch {
            combine(
                companionLibrary.state.distinctUntilChangedBy { it.acquisitions to it.songs },
                playHistory.songs,
                player.local.map { it.current?.id }.distinctUntilChanged(),
            ) { library, songs, currentId -> Triple(library, songs, currentId) }.collectLatest { (library, songs, currentId) ->
                if (library.acquisitions.isNullOrEmpty()) return@collectLatest
                // The queue hides the playing song's entry by its ID.
                val past = if (songs.firstOrNull()?.id == currentId) songs.drop(1) else songs
                playHistory.replace(companionLibrary.libraryCopies(past) - setOfNotNull(currentId))
            }
        }
    }

    private val _initialized = MutableStateFlow(false)
    val initialized = _initialized.asStateFlow()

    /**
     * Holds the splash only for what the device has at hand: settings, the
     * account the native mirror remembers, and its cached Home and player.
     * The core starts behind the first frame, as on iOS; account calls wait
     * for it to admit the account.
     */
    fun initialize() {
        scope.launch {
            try {
                settings.load()
                session.restoreLocal()
                homeAccountKey()?.let {
                    homeCache.prime(it)
                    player.restoreDisplay(it)
                }
            } catch (error: kotlinx.coroutines.CancellationException) {
                throw error
            } catch (error: Exception) {
                android.util.Log.w("AppGraph", "Local session restore failed", error)
            } finally {
                _initialized.value = true
            }
            try {
                session.restore()
                if (session.state.value is SessionState.SignedIn) {
                    player.primePlayback()
                    startSession()
                }
            } catch (error: kotlinx.coroutines.CancellationException) {
                throw error
            } catch (error: Exception) {
                android.util.Log.w("AppGraph", "Core session restore failed", error)
            }
        }
    }

    /** The shown account's Home cache key, also before the core admits it. */
    internal fun homeAccountKey(): String? {
        val credentials = (session.state.value as? SessionState.SignedIn)?.credentials ?: return null
        val server = settings.current.server.primaryUrl.ifEmpty { credentials.serverUrl }
        return "${server.length}:$server${credentials.username}"
    }

    /** Starts everything that only runs while signed in. */
    fun startSession() {
        needsServerRestart = false
        network.start()
        network.scheduleCheck(0)
        sync.onSessionStarted()
        trackCovers.start()
        shuffleExclusions.start()
        playHistory.start()
        offline.start()
        player.connect()
        coordination.start()
        companion.start()
    }

    /** The session moved to another address of the server: look at it afresh. */
    fun onServerChanged() {
        if (needsServerRestart) startSession()
        network.scheduleCheck(0)
        library.notifyChanged(LibraryChange.Library)
    }

    /** The app came back to the foreground. */
    fun onForeground() {
        network.onForeground(signedIn = session.credentials != null)
        // Before the admission at launch, startSession starts these itself.
        if (session.credentials == null) return
        sync.onForeground()
        coordination.onForeground()
    }

    fun onBackground() {
        network.onBackground()
        settings.flush()
        homeAccountKey()?.let(player::saveDisplay)
    }

    /** Ends the session and drops everything tied to the signed-in account. */
    suspend fun signOut() = session.logout()

    private var remoteMediaJob: Job? = null

    private suspend fun projectRemoteMedia(
        entry: DeviceSnapshot?,
        route: (HostSystemMediaCommand) -> Unit,
    ) {
        remoteMediaJob?.cancel()
        remoteMediaJob = null
        if (entry == null) {
            services.projectCoreRemoteMedia(null, route)
            return
        }
        val snapshot = entry.snapshot
        // The remote snapshot names the song by ID. Watch its metadata as
        // the player resolves it from the library or server.
        remoteMediaJob = scope.launch(start = CoroutineStart.UNDISPATCHED) {
            player.state
                .mapNotNull { state -> state.current?.takeIf { state.remoteDevice != null && it.id == snapshot.songId } }
                .distinctUntilChanged()
                .collect { song ->
                    services.projectCoreRemoteMedia(
                        HostNowPlayingInfo(
                            album = song.album, artist = song.artist,
                            artworkUrl = song.coverArtId?.takeIf { it.isNotBlank() }?.let {
                                "aonsoku-media://getCoverArt?id=${android.net.Uri.encode(it)}&size=800"
                            },
                            canNext = true, canPause = true, canPlay = true, canPrevious = true, canSeek = true,
                            durationSec = snapshot.durationSeconds, isPlaying = snapshot.isPlaying,
                            playbackRate = if (snapshot.isPlaying && !snapshot.isWaiting) 1.0 else 0.0,
                            positionSec = entry.progressAt(SystemClock.elapsedRealtime()), songId = snapshot.songId,
                            title = song.title,
                        ), route,
                    )
                }
        }
    }

    private suspend fun importLegacyCoordination(runtime: CoreRuntimeBridge, account: AccountScope): CoordinationConnectInput? {
        val prefs = application.getSharedPreferences("coordination_account_owner", 0)
        val owner = "${account.primaryServerUrl.trimEnd('/')}\u001f${account.username}"
        if (prefs.getString("owner", null) != owner) return null
        val legacy = LegacyCoordinationRegistration(application)
        val config = legacy.loadConfig() ?: return null
        val tokens = legacy.loadTokens() ?: return null
        val server = CoordinationManager.canonicalAddress(config.first) ?: return null
        val identity = CoordinationManager.canonicalAddress(config.second) ?: return null
        val parts = mutableListOf(server, account.primaryServerUrl, account.username)
        if (identity != account.primaryServerUrl) parts += identity
        runtime.seedCoordinationRegistration(
            CoordinationManager.accountParts(*parts.toTypedArray()),
            JSONObject().put("deviceId", tokens.deviceId).put("accountId", tokens.accountId)
                .put("accessToken", tokens.accessToken).put("refreshToken", tokens.refreshToken)
                .put("expiresAt", tokens.accessTokenExpiresAt).toString(),
        )
        return CoordinationConnectInput(
            capabilities = COORDINATION_CAPABILITIES.toLong(), clientVersion = BuildConfig.APP_VERSION,
            deviceName = coordination.defaultDeviceName(), identityUrl = identity, platform = CoordinationManager.PLATFORM,
            serverUrl = server,
        )
    }

    private fun retireLegacyCoordination(account: AccountScope) {
        val prefs = application.getSharedPreferences("coordination_account_owner", 0)
        val owner = "${account.primaryServerUrl.trimEnd('/')}\u001f${account.username}"
        if (prefs.getString("owner", null) == owner) clearLegacyCoordination()
    }

    private fun clearLegacyCoordination() {
        val prefs = application.getSharedPreferences("coordination_account_owner", 0)
        val legacy = LegacyCoordinationRegistration(application)
        legacy.clear()
        check(prefs.edit().remove("owner").commit())
    }

    private suspend fun stopSessionServices() {
        needsServerRestart = true
        lyrics.stopAccount()
        sync.onSessionEnded()
        coordination.end()
        trackCovers.stop()
        shuffleExclusions.stop()
        offline.stop()
        companionStation.stop()
        companion.reset()
        player.shutdown()
        playHistory.stop()
    }

    private suspend fun clearAccountData() {
        needsServerRestart = true
        network.clearReachability()
        clearLegacyCoordination()
        playHistory.erase()
        library.resetAccount()
        artwork.reset()
        offline.end()
        homeCache.clear()
        services.library.clearLibraryData()
        lyrics.clearAccount()
        runSuspendCatching { StreamCache.clear(application) }
        settings.updateAndPersist {
            it.copy(pinnedHome = emptyList(), cache = it.cache.copy(lastSyncedAt = null))
        }
    }
}

val LocalAppGraph = staticCompositionLocalOf<AppGraph> {
    error("AppGraph is not provided")
}
