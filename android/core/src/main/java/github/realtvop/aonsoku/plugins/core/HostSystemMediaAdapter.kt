package github.realtvop.aonsoku.plugins.core

import android.content.Context
import github.realtvop.aonsoku.plugins.AppServices
import github.realtvop.aonsoku.plugins.audio.PlaybackService
import android.os.Handler
import android.os.Looper
import android.support.v4.media.MediaMetadataCompat
import android.support.v4.media.session.MediaSessionCompat
import android.support.v4.media.session.PlaybackStateCompat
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

internal class AndroidCoreMediaSession(private val context: Context) : CoreSystemMediaBackend {
    private val closed = AtomicBoolean()
    private val session = lazy { MediaSessionCompat(context, "AonsokuUnifiedCore") }
    private var finishCommands: (() -> Unit)? = null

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

    fun render() {
        if (closed.get()) return
        val info = remote ?: local
        val service = AppServices.current()?.audioService() as? PlaybackService
        if (info == null) {
            if (session.isInitialized()) session.value.run {
                isActive = false
                setPlaybackState(null)
                setMetadata(null)
            }
            service?.showCoreMedia(null, null, false)
            return
        }
        val media = session.value
        val metadata = MediaMetadataCompat.Builder()
            .putString(MediaMetadataCompat.METADATA_KEY_MEDIA_ID, info.songId)
            .putString(MediaMetadataCompat.METADATA_KEY_TITLE, info.title)
            .putString(MediaMetadataCompat.METADATA_KEY_ARTIST, info.artist)
            .putString(MediaMetadataCompat.METADATA_KEY_ALBUM, info.album)
            .putLong(MediaMetadataCompat.METADATA_KEY_DURATION, millis(info.durationSec))
            .build()
        var actions = PlaybackStateCompat.ACTION_STOP
        if (info.canPlay) actions = actions or PlaybackStateCompat.ACTION_PLAY
        if (info.canPause) actions = actions or PlaybackStateCompat.ACTION_PAUSE
        if (info.canPlay || info.canPause) actions = actions or PlaybackStateCompat.ACTION_PLAY_PAUSE
        if (info.canNext) actions = actions or PlaybackStateCompat.ACTION_SKIP_TO_NEXT
        if (info.canPrevious) actions = actions or PlaybackStateCompat.ACTION_SKIP_TO_PREVIOUS
        if (info.canSeek) actions = actions or PlaybackStateCompat.ACTION_SEEK_TO
        media.setMetadata(metadata)
        media.setPlaybackState(PlaybackStateCompat.Builder().setActions(actions).setState(
            if (info.isPlaying) PlaybackStateCompat.STATE_PLAYING else PlaybackStateCompat.STATE_PAUSED,
            millis(info.positionSec),
            if (info.isPlaying) info.playbackRate.toFloat() else 0f,
        ).build())
        media.isActive = true
        service?.showCoreMedia(info, media.sessionToken, remote == null && info.isPlaying)
    }

    override suspend fun clear() = onSession {
        local = null
        render()
    }

    override fun commands(): Flow<HostSystemMediaCommand> = callbackFlow {
        check(!closed.get())
        val media = session.value
        val callback = object : MediaSessionCompat.Callback() {
            override fun onPlay() { dispatch(HostSystemMediaCommand.Play) }
            override fun onPause() { dispatch(HostSystemMediaCommand.Pause) }
            override fun onStop() { dispatch(HostSystemMediaCommand.Stop) }
            override fun onSkipToNext() { dispatch(HostSystemMediaCommand.Next) }
            override fun onSkipToPrevious() { dispatch(HostSystemMediaCommand.Previous) }
            override fun onSeekTo(pos: Long) { dispatch(HostSystemMediaCommand.Seek(pos.coerceAtLeast(0) / 1_000.0)) }
        }
        val finish: () -> Unit = { close(); Unit }
        finishCommands?.invoke()
        finishCommands = finish
        emit = { trySend(it) }
        media.setCallback(callback, Handler(Looper.getMainLooper()))
        try {
            awaitClose()
        } finally {
            if (finishCommands === finish) {
                finishCommands = null
                emit = null
                if (!closed.get()) {
                    media.setCallback(null)
                    media.isActive = false
                }
            }
        }
    }.buffer(32).flowOn(Dispatchers.Main.immediate)

    override fun close() {
        if (!closed.compareAndSet(false, true)) return
        onCoreMainThread {
            finishCommands?.invoke()
            finishCommands = null
            if (session.isInitialized()) session.value.release()
            (AppServices.current()?.audioService() as? PlaybackService)?.showCoreMedia(null, null, false)
        }
    }

    private suspend fun onSession(action: MediaSessionCompat.() -> Unit) = withContext(Dispatchers.Main.immediate) {
        check(!closed.get())
        session.value.action()
    }

    private fun millis(seconds: Double) = (seconds.coerceAtLeast(0.0) * 1_000).toLong()
}
