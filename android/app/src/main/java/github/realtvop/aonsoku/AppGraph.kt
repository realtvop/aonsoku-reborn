package github.realtvop.aonsoku

import android.app.Application
import androidx.compose.runtime.staticCompositionLocalOf
import github.realtvop.aonsoku.actions.LibraryActions
import github.realtvop.aonsoku.data.HomeCache
import github.realtvop.aonsoku.data.LibraryChange
import github.realtvop.aonsoku.data.LibraryRepository
import github.realtvop.aonsoku.data.LibrarySyncCoordinator
import github.realtvop.aonsoku.data.NetworkMonitor
import github.realtvop.aonsoku.data.api.ApiException
import github.realtvop.aonsoku.data.api.SubsonicApi
import github.realtvop.aonsoku.data.runSuspendCatching
import github.realtvop.aonsoku.data.coordination.CoordinationManager
import github.realtvop.aonsoku.data.image.ArtworkStore
import github.realtvop.aonsoku.data.lyrics.CoreLyricsHostAdapter
import github.realtvop.aonsoku.data.lyrics.LyricsRepository
import github.realtvop.aonsoku.data.lyrics.LyricsSources
import github.realtvop.aonsoku.data.lyrics.LyricsStore
import github.realtvop.aonsoku.data.offline.OfflineManager
import github.realtvop.aonsoku.i18n.I18n
import github.realtvop.aonsoku.i18n.Translations
import github.realtvop.aonsoku.player.PlayerController
import github.realtvop.aonsoku.plugins.AppServices
import github.realtvop.aonsoku.plugins.coordination.CoordinationRuntime
import github.realtvop.aonsoku.sdk.generated.CoreRpcClient
import github.realtvop.aonsoku.session.SessionManager
import github.realtvop.aonsoku.session.SessionState
import github.realtvop.aonsoku.settings.SettingsRepository
import github.realtvop.aonsoku.ui.components.Toaster
import kotlinx.coroutines.CoroutineScope
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.SupervisorJob
import kotlinx.coroutines.flow.MutableStateFlow
import kotlinx.coroutines.flow.asStateFlow
import kotlinx.coroutines.launch
import okhttp3.OkHttpClient
import java.io.File
import java.util.concurrent.TimeUnit

/**
 * Application-scoped object graph of the native app. It sits on top of the
 * long-lived native services in `:core` and outlives every Activity.
 */
class AppGraph(
    val application: Application,
    /** Where LRCLIB is asked for lyrics; tests point it at a server of their own. */
    lrcLibUrl: String = LyricsSources.LRCLIB_URL,
) {
    val scope = CoroutineScope(SupervisorJob() + Dispatchers.Main.immediate)
    val services: AppServices = AppServices.getInstance(application)
    val settings = SettingsRepository(services.preferences, scope)
    private var needsServerRestart = false
    private val lyricsHost = CoreLyricsHostAdapter(
        library = services.library,
        settings = settings,
        store = LyricsStore(
            choices = File(application.filesDir, "lyrics"),
            cache = File(application.cacheDir, "lyrics"),
        ),
    )

    internal suspend fun coreBridge() = services.coreBridge(lyricsHost)

    private suspend fun accountClient(): CoreRpcClient {
        val admitted = session.accountRevision() ?: throw ApiException.NotSignedIn()
        val client = coreBridge().client
        if (session.accountRevision() != admitted) throw ApiException.NotSignedIn()
        return client
    }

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
        clearAccountData = ::clearAccountData,
    )
    val toaster = Toaster()

    val httpClient: OkHttpClient = OkHttpClient.Builder()
        .connectTimeout(15, TimeUnit.SECONDS)
        .readTimeout(60, TimeUnit.SECONDS)
        .build()
    val network = NetworkMonitor(application, scope) {
        session.credentials != null && session.isServerReachable()
    }
    val api = SubsonicApi(
        credentials = { session.credentials },
        client = httpClient,
        onUnreachable = network::markServerUnreachable,
        core = { accountClient().subsonic },
    )
    val artwork = ArtworkStore(services.library, network, scope)
    val library = LibraryRepository(
        api = api, core = ::accountClient, network = network,
        hasSynced = { settings.current.cache.lastSyncedAt != null },
        favoritePlaylistTitle = { strings().t("favorites.playlistTitle") },
    )
    val homeCache = HomeCache(services.preferences) { accountClient().library }
    val lyrics = LyricsRepository(
        services = services,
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
        network = network,
        artwork = artwork,
        lyrics = lyrics,
        toaster = toaster,
        strings = ::strings,
        scope = scope,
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
    val player = PlayerController(
        context = application,
        scope = scope,
        settings = settings,
        library = library,
        preferences = services.preferences,
        toaster = toaster,
        strings = ::strings,
    )
    val actions = LibraryActions(
        scope = scope,
        library = library,
        player = player,
        settings = settings,
        toaster = toaster,
        strings = ::strings,
    )
    val coordination = CoordinationManager(
        context = application,
        runtime = CoordinationRuntime.getInstance(application),
        client = httpClient,
        credentials = { session.credentials },
        accountKey = {
            session.credentials?.let {
                "${settings.current.server.primaryUrl.ifEmpty { it.serverUrl }.trimEnd('/')}\u001f${it.username}"
            }
        },
        player = player,
        network = network,
        toaster = toaster,
        strings = ::strings,
        scope = scope,
    )

    /** Strings for the current language, for code that runs outside composition. */
    fun strings(): Translations = I18n.load(application, settings.current.language)

    private val _initialized = MutableStateFlow(false)
    val initialized = _initialized.asStateFlow()

    /** The splash screen stays up until settings, the account and its Home mirror are ready. */
    fun initialize() {
        scope.launch {
            try {
                settings.load()
                session.restore()
                homeAccountKey()?.let { homeCache.prime(it) }
                if (session.state.value is SessionState.SignedIn) startSession()
            } catch (error: kotlinx.coroutines.CancellationException) {
                throw error
            } catch (error: Exception) {
                android.util.Log.w("AppGraph", "Core session restore failed", error)
            } finally {
                _initialized.value = true
            }
        }
    }

    internal fun homeAccountKey(): String? {
        val credentials = session.credentials ?: return null
        val server = settings.current.server.primaryUrl.ifEmpty { credentials.serverUrl }
        return "${server.length}:$server${credentials.username}"
    }

    /** Starts everything that only runs while signed in. */
    fun startSession() {
        needsServerRestart = false
        network.start()
        network.scheduleCheck(0)
        sync.onSessionStarted()
        offline.start()
        player.connect()
        coordination.start()
    }

    /** The session moved to another address of the server: look at it afresh. */
    fun onServerChanged() {
        if (needsServerRestart) startSession()
        network.scheduleCheck(0)
        library.notifyChanged(LibraryChange.Library)
    }

    /** The app came back to the foreground. */
    fun onForeground() {
        if (session.state.value !is SessionState.SignedIn) return
        network.onForeground()
        sync.onForeground()
        coordination.onForeground()
    }

    fun onBackground() {
        settings.flush()
    }

    /** Ends the session and drops everything tied to the signed-in account. */
    suspend fun signOut() = session.logout()

    private suspend fun clearAccountData(switching: Boolean) {
        needsServerRestart = true
        network.clearReachability()
        if (switching) coordination.forgetRegistration() else coordination.end()
        sync.onSessionEnded()
        library.resetAccount()
        player.shutdown()
        artwork.reset()
        offline.end()
        homeCache.clear()
        services.library.clearLibraryData()
        lyrics.clearAccount()
        settings.updateAndPersist {
            it.copy(pinnedHome = emptyList(), cache = it.cache.copy(lastSyncedAt = null))
        }
    }
}

val LocalAppGraph = staticCompositionLocalOf<AppGraph> {
    error("AppGraph is not provided")
}
