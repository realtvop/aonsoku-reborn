package github.realtvop.aonsoku.plugins

import android.content.Context
import android.content.res.AssetManager
import github.realtvop.aonsoku.plugins.audio.AudioCacheService
import github.realtvop.aonsoku.plugins.audio.AudioService
import github.realtvop.aonsoku.plugins.bridge.AuthenticationService
import github.realtvop.aonsoku.plugins.coordination.CoordinationService
import github.realtvop.aonsoku.plugins.core.CoreAudioPlayerBackend
import github.realtvop.aonsoku.plugins.core.CoreRuntimeBridge
import github.realtvop.aonsoku.plugins.core.CoreKeystoreStorage
import github.realtvop.aonsoku.plugins.core.HostFileSystemAdapter
import github.realtvop.aonsoku.plugins.core.HostSqlAdapter
import github.realtvop.aonsoku.plugins.data.LibraryService
import github.realtvop.aonsoku.plugins.preferences.PreferencesService
import github.realtvop.aonsoku.sdk.generated.HostLyricsService
import github.realtvop.aonsoku.sdk.generated.HostService
import java.util.concurrent.atomic.AtomicReference
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.sync.Mutex
import kotlinx.coroutines.sync.withLock
import kotlinx.coroutines.withContext

/**
 * Application-scoped graph for native services shared by UI, plugins, and
 * Android foreground services. Registrations are replace-safe so service
 * recreation cannot leave a stale consumer in the graph.
 */
class AppServices internal constructor(
    val authentication: AuthenticationService,
    val preferences: PreferencesService,
    val library: LibraryService,
    val audioCache: AudioCacheService,
    private val context: Context? = null,
) {
    private constructor(context: Context) : this(
        authentication = AuthenticationService.getInstance(context.applicationContext),
        preferences = PreferencesService.getInstance(context.applicationContext),
        library = LibraryService.getInstance(context.applicationContext),
        audioCache = AudioCacheService.getInstance(context.applicationContext),
        context = context.applicationContext,
    )

    private val audio = AtomicReference<AudioService?>(null)
    private val coordination = AtomicReference<CoordinationService?>(null)
    private val coreBridgeLock = Mutex()
    @Volatile private var bridge: CoreRuntimeBridge? = null

    internal fun currentCoreBridge(): CoreRuntimeBridge? = bridge

    /** Opens the process runtime off the UI thread and waits for any preceding shutdown. */
    suspend fun coreBridge(
        hostLyrics: HostLyricsService,
        audioBackend: CoreAudioPlayerBackend? = null,
    ): CoreRuntimeBridge = withContext(Dispatchers.IO) {
        coreBridgeLock.withLock {
            bridge ?: makeCoreBridge(checkNotNull(context), hostLyrics, audioBackend).also { bridge = it }
        }
    }

    suspend fun stageLegacyCoreLibrary(bridge: CoreRuntimeBridge) {
        val database = checkNotNull(context).getDatabasePath("aonsoku_library.db")
        if (database.isFile) {
            library.initialize()
            bridge.stageLegacyLibrary(database.path)
        }
    }

    suspend fun shutdownCoreBridge() = coreBridgeLock.withLock {
        try {
            bridge?.shutdown()
        } finally {
            bridge = null
        }
    }

    suspend fun resetUnreadableCoreData() = withContext(Dispatchers.IO) {
        coreBridgeLock.withLock {
            check(bridge == null)
            val app = checkNotNull(context)
            val name = HostSqlAdapter.DATABASE_NAME
            app.deleteDatabase(name)
            val db = app.getDatabasePath(name)
            check(listOf("", "-wal", "-shm", "-journal").none { java.io.File(db.path + it).exists() })
            val (media, cache) = HostFileSystemAdapter.roots(app)
            check(media.deleteRecursively() && cache.deleteRecursively())
            CoreKeystoreStorage(app).reset()
        }
    }

    suspend fun projectCoreRemoteMedia(
        info: github.realtvop.aonsoku.sdk.generated.HostNowPlayingInfo?,
        route: (github.realtvop.aonsoku.sdk.generated.HostSystemMediaCommand) -> Unit,
    ) {
        bridge?.projectRemoteMedia(info, route)
    }

    fun audioService(): AudioService? = audio.get()

    fun coordinationService(): CoordinationService? = coordination.get()

    fun registerAudioService(service: AudioService) {
        audio.set(service)
    }

    fun unregisterAudioService(service: AudioService) {
        audio.compareAndSet(service, null)
    }

    fun registerCoordinationService(service: CoordinationService) {
        coordination.set(service)
    }

    fun unregisterCoordinationService(service: CoordinationService) {
        coordination.compareAndSet(service, null)
    }

    companion object {
        @Volatile
        private var instance: AppServices? = null

        fun getInstance(context: Context): AppServices = instance ?: synchronized(this) {
            instance ?: AppServices(context.applicationContext).also { instance = it }
        }

        fun current(): AppServices? = instance

        internal fun makeCoreBridge(
            context: Context, hostLyrics: HostLyricsService, audioBackend: CoreAudioPlayerBackend? = null,
        ): CoreRuntimeBridge = CoreRuntimeBridge.fromContext(context, hostLyrics, audioBackend)

        internal fun makeCoreBridge(
            assets: AssetManager,
            host: HostService,
            hostLyrics: HostLyricsService,
        ): CoreRuntimeBridge = CoreRuntimeBridge.fromAssets(assets, host, hostLyrics)
    }
}
