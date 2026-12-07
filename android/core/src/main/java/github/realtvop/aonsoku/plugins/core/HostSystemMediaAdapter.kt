package github.realtvop.aonsoku.plugins.core

import github.realtvop.aonsoku.plugins.AppServices
import github.realtvop.aonsoku.plugins.audio.PlaybackService
import github.realtvop.aonsoku.sdk.generated.HostNowPlayingInfo
import github.realtvop.aonsoku.sdk.generated.HostSystemMediaClearError
import github.realtvop.aonsoku.sdk.generated.HostSystemMediaClearErrorException
import github.realtvop.aonsoku.sdk.generated.HostSystemMediaCommand
import github.realtvop.aonsoku.sdk.generated.HostSystemMediaCommandsError
import github.realtvop.aonsoku.sdk.generated.HostSystemMediaCommandsErrorException
import github.realtvop.aonsoku.sdk.generated.HostSystemMediaPublishNowPlayingError
import github.realtvop.aonsoku.sdk.generated.HostSystemMediaPublishNowPlayingErrorException
import github.realtvop.aonsoku.sdk.generated.HostSystemMediaService
import java.io.Closeable
import java.util.concurrent.atomic.AtomicBoolean
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.channels.awaitClose
import kotlinx.coroutines.flow.Flow
import kotlinx.coroutines.flow.buffer
import kotlinx.coroutines.flow.callbackFlow
import kotlinx.coroutines.flow.flowOn
import kotlinx.coroutines.withContext

internal interface CoreSystemMediaBackend : Closeable {
    suspend fun publishNowPlaying(info: HostNowPlayingInfo)
    suspend fun clear()
    fun commands(): Flow<HostSystemMediaCommand>
    override fun close() {}
}

internal class HostSystemMediaAdapter(internal val backend: CoreSystemMediaBackend) :
    HostSystemMediaService, Closeable by backend {
    override suspend fun publishNowPlaying(payload: HostNowPlayingInfo) = hostPortCall(
        { HostSystemMediaPublishNowPlayingErrorException(HostSystemMediaPublishNowPlayingError.HostError(it)) },
    ) { backend.publishNowPlaying(payload) }

    override suspend fun clear() = hostPortCall(
        { HostSystemMediaClearErrorException(HostSystemMediaClearError.HostError(it)) },
    ) { backend.clear() }

    override suspend fun commands(emit: suspend (List<HostSystemMediaCommand>) -> Unit) = hostPortCall(
        { HostSystemMediaCommandsErrorException(HostSystemMediaCommandsError.HostError(it)) },
    ) { backend.commands().collect { emit(listOf(it)) } }
}

internal class AndroidCoreSystemMedia : CoreSystemMediaBackend {
    private val closed = AtomicBoolean()
    private var finishCommands: (() -> Unit)? = null
    private var localPlayIntent = false

    private var local: HostNowPlayingInfo? = null
    private var remote: HostNowPlayingInfo? = null
    private var forward: ((HostSystemMediaCommand) -> Unit)? = null
    private var emit: ((HostSystemMediaCommand) -> Unit)? = null

    override suspend fun publishNowPlaying(info: HostNowPlayingInfo) = onSession {
        local = info
        render()
    }

    suspend fun projectRemote(info: HostNowPlayingInfo?, route: (HostSystemMediaCommand) -> Unit) = onSession {
        remote = info
        forward = route.takeIf { info != null }
        render()
    }

    fun dispatch(command: HostSystemMediaCommand) {
        (forward ?: emit)?.invoke(command)
    }

    fun setLocalPlayIntent(play: Boolean) {
        if (localPlayIntent == play) return
        localPlayIntent = play
        render()
    }

    fun render() {
        if (closed.get()) return
        val service = AppServices.current()?.audioService() as? PlaybackService
        service?.showCoreMedia(remote ?: local, remote == null && localPlayIntent, remote != null)
    }

    override suspend fun clear() = onSession {
        local = null
        render()
    }

    override fun commands(): Flow<HostSystemMediaCommand> = callbackFlow {
        check(!closed.get())
        val finish: () -> Unit = { close(); Unit }
        finishCommands?.invoke()
        finishCommands = finish
        emit = { trySend(it) }
        try {
            awaitClose()
        } finally {
            if (finishCommands === finish) {
                finishCommands = null
                emit = null
            }
        }
    }.buffer(32).flowOn(Dispatchers.Main.immediate)

    override fun close() {
        if (!closed.compareAndSet(false, true)) return
        onCoreMainThread {
            finishCommands?.invoke()
            finishCommands = null
            emit = null
            forward = null
            (AppServices.current()?.audioService() as? PlaybackService)?.showCoreMedia(null, false)
        }
    }

    private suspend fun onSession(action: () -> Unit) = withContext(Dispatchers.Main.immediate) {
        check(!closed.get())
        action()
    }
}
