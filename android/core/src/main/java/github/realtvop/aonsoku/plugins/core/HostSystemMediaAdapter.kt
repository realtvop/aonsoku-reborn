package github.realtvop.aonsoku.plugins.core

import android.content.Context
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

internal class HostSystemMediaAdapter(private val backend: CoreSystemMediaBackend) :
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

internal class AndroidCoreMediaSession(context: Context) : CoreSystemMediaBackend {
    private val closed = AtomicBoolean()
    private val session = lazy { MediaSessionCompat(context, "AonsokuUnifiedCore") }
    private var finishCommands: (() -> Unit)? = null

    override suspend fun publishNowPlaying(info: HostNowPlayingInfo) = onSession {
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
        setMetadata(metadata)
        setPlaybackState(PlaybackStateCompat.Builder().setActions(actions).setState(
            if (info.isPlaying) PlaybackStateCompat.STATE_PLAYING else PlaybackStateCompat.STATE_PAUSED,
            millis(info.positionSec),
            if (info.isPlaying) info.playbackRate.toFloat() else 0f,
        ).build())
        isActive = true
    }

    override suspend fun clear() = onSession {
        isActive = false
        setPlaybackState(null)
        setMetadata(null)
    }

    override fun commands(): Flow<HostSystemMediaCommand> = callbackFlow {
        check(!closed.get())
        val media = session.value
        val callback = object : MediaSessionCompat.Callback() {
            override fun onPlay() { trySend(HostSystemMediaCommand.Play) }
            override fun onPause() { trySend(HostSystemMediaCommand.Pause) }
            override fun onStop() { trySend(HostSystemMediaCommand.Stop) }
            override fun onSkipToNext() { trySend(HostSystemMediaCommand.Next) }
            override fun onSkipToPrevious() { trySend(HostSystemMediaCommand.Previous) }
            override fun onSeekTo(pos: Long) { trySend(HostSystemMediaCommand.Seek(pos.coerceAtLeast(0) / 1_000.0)) }
        }
        val finish: () -> Unit = { close(); Unit }
        finishCommands?.invoke()
        finishCommands = finish
        media.setCallback(callback, Handler(Looper.getMainLooper()))
        try {
            awaitClose()
        } finally {
            if (finishCommands === finish) {
                finishCommands = null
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
        }
    }

    private suspend fun onSession(action: MediaSessionCompat.() -> Unit) = withContext(Dispatchers.Main.immediate) {
        check(!closed.get())
        session.value.action()
    }

    private fun millis(seconds: Double) = (seconds.coerceAtLeast(0.0) * 1_000).toLong()
}
