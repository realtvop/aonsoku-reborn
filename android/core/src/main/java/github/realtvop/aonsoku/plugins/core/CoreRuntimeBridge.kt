package github.realtvop.aonsoku.plugins.core

import android.content.Context
import android.content.res.AssetManager
import github.realtvop.aonsoku.sdk.generated.CoreRpcClient
import github.realtvop.aonsoku.sdk.generated.HostLyricsService
import github.realtvop.aonsoku.sdk.generated.HostRpcDispatcher
import github.realtvop.aonsoku.sdk.generated.HostService
import github.realtvop.aonsoku.sdk.generated.UnconfiguredPhase3Ports
import github.realtvop.aonsoku.sdk.quickjs.QuickJSHost
import github.realtvop.aonsoku.sdk.rpc.EffectRpcSdk
import github.realtvop.aonsoku.sdk.rpc.RpcFrameTransport
import java.io.Closeable

/** Owns both directions of a core connection for the lifetime of the bridge. */
internal class CoreRuntimeBridge private constructor(
    transport: RpcFrameTransport,
    host: HostService,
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
    private var closed = false
    val client = CoreRpcClient(sdk.client)

    init {
        val ports = UnconfiguredPhase3Ports
        val native = host as? NativeCoreHost
        HostRpcDispatcher.register(
            sdk.host, host, native?.audioPlayer ?: ports.audioPlayer, native?.fileSystem ?: ports.fileSystem,
            native?.lifecycle ?: ports.lifecycle, hostLyrics, native?.systemMedia ?: ports.systemMedia,
        )
    }

    @Synchronized
    override fun close() {
        if (closed) return
        closed = true
        try {
            sdk.close()
        } finally {
            try {
                ownedRuntime?.close()
            } finally {
                try {
                    ownedHost?.close()
                } finally {
                    runtimeLease?.close()
                }
            }
        }
    }

    companion object {
        private const val CORE_BUNDLE = "aonsoku-core.bundle.js"

        fun fromContext(
            context: Context, hostLyrics: HostLyricsService, audioBackend: CoreAudioPlayerBackend? = null,
        ): CoreRuntimeBridge {
            val host = NativeCoreHost.production(context, audioBackend)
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
