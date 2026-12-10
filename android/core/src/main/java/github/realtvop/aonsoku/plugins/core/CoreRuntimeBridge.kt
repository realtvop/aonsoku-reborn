package github.realtvop.aonsoku.plugins.core

import android.content.Context
import android.content.res.AssetManager
import github.realtvop.aonsoku.plugins.debug.NativeLogger
import github.realtvop.aonsoku.sdk.generated.CoreRpcClient
import github.realtvop.aonsoku.sdk.generated.HostLyricsService
import github.realtvop.aonsoku.sdk.generated.HostRpcDispatcher
import github.realtvop.aonsoku.sdk.generated.HostSecureGetPayload
import github.realtvop.aonsoku.sdk.generated.HostSecureSetPayload
import github.realtvop.aonsoku.sdk.generated.HostService
import github.realtvop.aonsoku.sdk.generated.UnconfiguredPhase3Ports
import github.realtvop.aonsoku.sdk.quickjs.QuickJSHost
import github.realtvop.aonsoku.sdk.rpc.EffectRpcSdk
import github.realtvop.aonsoku.sdk.rpc.RpcFrameTransport
import java.io.Closeable
import kotlinx.coroutines.CompletableDeferred
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.NonCancellable
import kotlinx.coroutines.withContext
import kotlinx.serialization.json.JsonObject
import kotlinx.serialization.json.JsonPrimitive
import kotlinx.serialization.json.longOrNull

/** Owns both directions of a core connection for the lifetime of the bridge. */
class CoreRuntimeBridge private constructor(
    transport: RpcFrameTransport,
    private val host: HostService,
    hostLyrics: HostLyricsService,
    private val ownedRuntime: QuickJSHost?,
    private val ownedHost: Closeable? = null,
) : Closeable {
    /** The caller owns an injected transport, including a preconfigured QuickJS host. */
    constructor(
        transport: RpcFrameTransport,
        host: HostService,
        hostLyrics: HostLyricsService,
    ) : this(transport, host, hostLyrics, ownedRuntime = null)

    private val runtimeLease = (host as? NativeCoreHost)?.claimRuntime()
    private val sdk = try {
        EffectRpcSdk(transport)
    } catch (error: Throwable) {
        runtimeLease?.close()
        throw error
    }
    private val closingLock = Any()
    private var closing: CompletableDeferred<Unit>? = null
    val client = CoreRpcClient(sdk.client)

    init {
        val ports = UnconfiguredPhase3Ports
        val native = host as? NativeCoreHost
        HostRpcDispatcher.register(
            sdk.host, host, native?.audioPlayer ?: ports.audioPlayer, native?.fileSystem ?: ports.fileSystem,
            native?.lifecycle ?: ports.lifecycle, hostLyrics, native?.systemMedia ?: ports.systemMedia,
        )
        NativeLogger.info("Runtime started", "core-bridge")
    }

    /** Reports terminal Subsonic connectivity failures from Core account requests. */
    fun observeSubsonicTransportFailures(onUnreachable: () -> Unit) {
        sdk.client.onDomainFailure = observe@{ tag, failure ->
            // The probe updates reachability itself. Session negotiation can run
            // for unadmitted servers and must not affect the current account.
            if (tag == "Subsonic.ping" || tag == "Subsonic.probeServer" || tag.startsWith("Session.")) {
                return@observe
            }
            val error = failure as? JsonObject ?: return@observe
            if ((error["_tag"] as? JsonPrimitive)?.content != "SubsonicError") return@observe
            val unreachable = when ((error["kind"] as? JsonPrimitive)?.content) {
                "connection", "network", "timeout", "transport" -> true
                "http" -> (error["code"] as? JsonPrimitive)?.longOrNull in listOf(502L, 503L, 504L)
                else -> false
            }
            if (unreachable) onUnreachable()
        }
    }

    suspend fun readSessionRecord(): String? = if (host is NativeCoreHost) {
        host.readSessionRecord()
    } else {
        host.secureGet(HostSecureGetPayload(SESSION_KEY))
    }

    /** Only used before SessionScope first restores its encrypted record. */
    suspend fun seedSessionRecord(record: String) {
        check(readSessionRecord() == null)
        host.secureSet(HostSecureSetPayload(SESSION_KEY, record))
    }

    /** Seeds a legacy device registration before its first core connection. */
    suspend fun seedCoordinationRegistration(accountParts: String, record: String) {
        val key = "coordination.registration.v1:$accountParts"
        if (host.secureGet(HostSecureGetPayload(key)) == null) {
            host.secureSet(HostSecureSetPayload(key, record))
        }
    }

    /**
     * The device's Companion connection record (`{ url, token }` JSON) under
     * the key `Companion.connection` names, read through the same secure
     * storage the core uses. Only Companion connection keys are readable; the
     * app builds media URLs from it at load time and keeps it nowhere else.
     */
    suspend fun readCompanionConnection(key: String): String? {
        require(key.startsWith(COMPANION_CONNECTION_KEY_PREFIX)) { "Not a Companion connection key" }
        return host.secureGet(HostSecureGetPayload(key))
    }

    private val systemMedia: AndroidCoreSystemMedia?
        get() = (host as? NativeCoreHost)?.systemMedia?.backend as? AndroidCoreSystemMedia

    suspend fun projectRemoteMedia(
        info: github.realtvop.aonsoku.sdk.generated.HostNowPlayingInfo?,
        route: (github.realtvop.aonsoku.sdk.generated.HostSystemMediaCommand) -> Unit,
    ) {
        systemMedia?.projectRemote(info, route)
    }

    internal fun debugBufferedPosition(): Double? = (host as? NativeCoreHost)?.audioPlayer?.debugBufferedPosition()

    internal fun refreshSystemMedia() = systemMedia?.render()
    internal fun dispatchSystemMedia(command: github.realtvop.aonsoku.sdk.generated.HostSystemMediaCommand) =
        systemMedia?.dispatch(command)

    internal suspend fun stageLegacyLibrary(path: String) =
        checkNotNull(host as? NativeCoreHost).stageLegacyLibrary(path)

    /** Finishes the Effect account scope while reverse RPCs are still available. */
    suspend fun shutdown() {
        val (completion, started) = beginClose()
        if (started) {
            NativeLogger.info("Runtime shutting down", "core-bridge")
            withContext(NonCancellable) {
                completeClose(completion) {
                    try {
                        client.session.shutdown()
                    } finally {
                        try {
                            sdk.host.shutdown()
                        } finally {
                            try {
                                if (ownedHost is NativeCoreHost) ownedHost.shutdown()
                                else ownedHost?.close()
                            } finally {
                                withContext(Dispatchers.IO) { disposeTransport() }
                            }
                        }
                    }
                }
            }
        }
        completion.await()
    }

    override fun close() {
        val (completion, started) = beginClose()
        if (!started) return
        try {
            try {
                try {
                    disposeTransport()
                } finally {
                    ownedHost?.close()
                }
            } finally {
                runtimeLease?.close()
            }
            completion.complete(Unit)
        } catch (error: Throwable) {
            completion.completeExceptionally(error)
            throw error
        }
    }

    private fun beginClose(): Pair<CompletableDeferred<Unit>, Boolean> = synchronized(closingLock) {
        val existing = closing
        if (existing != null) existing to false
        else CompletableDeferred<Unit>().also { closing = it } to true
    }

    private suspend fun completeClose(completion: CompletableDeferred<Unit>, operation: suspend () -> Unit) {
        try {
            try {
                operation()
            } finally {
                withContext(Dispatchers.IO) { runtimeLease?.close() }
            }
            completion.complete(Unit)
        } catch (error: Throwable) {
            completion.completeExceptionally(error)
        }
    }

    private fun disposeTransport() {
        try {
            sdk.close()
        } finally {
            ownedRuntime?.close()
            NativeLogger.info("Runtime stopped", "core-bridge")
        }
    }

    companion object {
        internal const val SESSION_KEY = "session.state.v1"
        private const val COMPANION_CONNECTION_KEY_PREFIX = "companion.connection."
        private const val CORE_BUNDLE = "aonsoku-core.bundle.js"

        fun fromContext(
            context: Context, hostLyrics: HostLyricsService, audioBackend: CoreAudioPlayerBackend? = null,
            platform: CoreHostPlatform = CoreHostPlatform.android,
        ): CoreRuntimeBridge {
            val host = NativeCoreHost.create(context, audioBackend, platform)
            return try {
                fromAssets(context.assets, host, hostLyrics, ownedHost = host)
            } catch (failure: Throwable) {
                host.close()
                throw failure
            }
        }

        fun fromAssets(
            assets: AssetManager,
            host: HostService,
            hostLyrics: HostLyricsService,
            ownedHost: Closeable? = null,
        ): CoreRuntimeBridge {
            val source = assets.open(CORE_BUNDLE).bufferedReader().use { it.readText() }
            val runtime = QuickJSHost()
            val bridge = try {
                CoreRuntimeBridge(runtime, host, hostLyrics, ownedRuntime = runtime, ownedHost = ownedHost)
            } catch (failure: Throwable) {
                runtime.close()
                throw failure
            }
            try {
                runtime.evalModule(source, CORE_BUNDLE)
                return bridge
            } catch (failure: Throwable) {
                bridge.close()
                throw failure
            }
        }
    }
}
