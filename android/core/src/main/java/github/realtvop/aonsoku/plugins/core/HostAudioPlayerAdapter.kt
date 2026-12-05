package github.realtvop.aonsoku.plugins.core

import android.content.Context
import android.media.AudioFocusRequest
import android.media.AudioManager
import android.net.Uri
import android.os.Build
import android.os.Handler
import android.os.Looper
import android.os.SystemClock
import androidx.media3.common.C
import androidx.media3.common.MediaItem
import androidx.media3.common.PlaybackException
import androidx.media3.common.Player
import androidx.media3.common.Timeline
import androidx.media3.common.util.UnstableApi
import androidx.media3.datasource.DefaultDataSource
import androidx.media3.datasource.DefaultHttpDataSource
import androidx.media3.exoplayer.ExoPlayer
import androidx.media3.exoplayer.analytics.AnalyticsListener
import androidx.media3.exoplayer.source.DefaultMediaSourceFactory
import androidx.media3.exoplayer.source.MediaSource
import github.realtvop.aonsoku.sdk.generated.HostAudioGainRequest
import github.realtvop.aonsoku.sdk.generated.HostAudioLoadRequest
import github.realtvop.aonsoku.sdk.generated.HostAudioPlaybackStatus
import github.realtvop.aonsoku.sdk.generated.HostAudioPreloadRequest
import github.realtvop.aonsoku.sdk.generated.HostAudioPlayerEvent
import github.realtvop.aonsoku.sdk.generated.HostAudioPlayerEventsError
import github.realtvop.aonsoku.sdk.generated.HostAudioPlayerEventsErrorException
import github.realtvop.aonsoku.sdk.generated.HostAudioPlayerLoadError
import github.realtvop.aonsoku.sdk.generated.HostAudioPlayerLoadErrorException
import github.realtvop.aonsoku.sdk.generated.HostAudioPlayerPauseError
import github.realtvop.aonsoku.sdk.generated.HostAudioPlayerPauseErrorException
import github.realtvop.aonsoku.sdk.generated.HostAudioPlayerPlayError
import github.realtvop.aonsoku.sdk.generated.HostAudioPlayerPlayErrorException
import github.realtvop.aonsoku.sdk.generated.HostAudioPlayerPreloadNextError
import github.realtvop.aonsoku.sdk.generated.HostAudioPlayerPreloadNextErrorException
import github.realtvop.aonsoku.sdk.generated.HostAudioPlayerSeekError
import github.realtvop.aonsoku.sdk.generated.HostAudioPlayerSeekErrorException
import github.realtvop.aonsoku.sdk.generated.HostAudioPlayerService
import github.realtvop.aonsoku.sdk.generated.HostAudioPlayerSetGainError
import github.realtvop.aonsoku.sdk.generated.HostAudioPlayerSetGainErrorException
import github.realtvop.aonsoku.sdk.generated.HostAudioPlayerStopError
import github.realtvop.aonsoku.sdk.generated.HostAudioPlayerStopErrorException
import github.realtvop.aonsoku.sdk.generated.HostAudioSeekRequest
import github.realtvop.aonsoku.sdk.generated.HostAudioSource
import github.realtvop.aonsoku.sdk.generated.HostErrorKind
import github.realtvop.aonsoku.sdk.generated.HostInterruptionPhase
import github.realtvop.aonsoku.sdk.generated.HostLifecycleEvent
import github.realtvop.aonsoku.sdk.generated.HostPlaybackClockAnchor
import java.io.Closeable
import java.io.File
import java.util.concurrent.atomic.AtomicBoolean
import kotlinx.coroutines.CancellationException
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.delay
import kotlinx.coroutines.launch
import kotlinx.coroutines.channels.BufferOverflow
import kotlinx.coroutines.channels.awaitClose
import kotlinx.coroutines.flow.Flow
import kotlinx.coroutines.flow.MutableSharedFlow
import kotlinx.coroutines.flow.buffer
import kotlinx.coroutines.flow.callbackFlow
import kotlinx.coroutines.flow.flowOn
import kotlinx.coroutines.withContext

internal interface CoreAudioPlayerBackend : Closeable {
    suspend fun load(request: HostAudioLoadRequest)
    suspend fun preloadNext(request: HostAudioPreloadRequest)
    suspend fun play()
    suspend fun pause()
    suspend fun seek(request: HostAudioSeekRequest)
    suspend fun stop()
    suspend fun setGain(request: HostAudioGainRequest)
    fun events(): Flow<HostAudioPlayerEvent>
    override fun close() {}
}

internal class HostAudioPlayerAdapter(private val backend: CoreAudioPlayerBackend) :
    HostAudioPlayerService, Closeable by backend {
    override suspend fun load(payload: HostAudioLoadRequest) = hostPortCall(
        { HostAudioPlayerLoadErrorException(HostAudioPlayerLoadError.HostError(it)) },
    ) { backend.load(payload) }

    override suspend fun preloadNext(payload: HostAudioPreloadRequest) = hostPortCall(
        { HostAudioPlayerPreloadNextErrorException(HostAudioPlayerPreloadNextError.HostError(it)) },
    ) { backend.preloadNext(payload) }

    override suspend fun play() = hostPortCall(
        { HostAudioPlayerPlayErrorException(HostAudioPlayerPlayError.HostError(it)) },
    ) { backend.play() }

    override suspend fun pause() = hostPortCall(
        { HostAudioPlayerPauseErrorException(HostAudioPlayerPauseError.HostError(it)) },
    ) { backend.pause() }

    override suspend fun seek(payload: HostAudioSeekRequest) = hostPortCall(
        { HostAudioPlayerSeekErrorException(HostAudioPlayerSeekError.HostError(it)) },
    ) { backend.seek(payload) }

    override suspend fun stop() = hostPortCall(
        { HostAudioPlayerStopErrorException(HostAudioPlayerStopError.HostError(it)) },
    ) { backend.stop() }

    override suspend fun setGain(payload: HostAudioGainRequest) = hostPortCall(
        { HostAudioPlayerSetGainErrorException(HostAudioPlayerSetGainError.HostError(it)) },
    ) { backend.setGain(payload) }

    override suspend fun events(emit: suspend (List<HostAudioPlayerEvent>) -> Unit) = hostPortCall(
        { HostAudioPlayerEventsErrorException(HostAudioPlayerEventsError.HostError(it)) },
    ) { backend.events().collect { emit(listOf(it)) } }
}

internal suspend fun <T> hostPortCall(
    failure: (HostErrorKind) -> Exception,
    operation: suspend () -> T,
): T = try {
    operation()
} catch (cancelled: CancellationException) {
    throw cancelled
} catch (error: Exception) {
    throw failure(hostNetworkError(error))
}

internal fun onCoreMainThread(action: () -> Unit) {
    val main = Looper.getMainLooper()
    if (Looper.myLooper() == main) action() else Handler(main).post { action() }
}

/** An executor owned by the opt-in core, separate from the app's legacy player. */
@UnstableApi
internal class ExoCoreAudioPlayer(
    private val context: Context,
    private val focus: CoreAudioFocus,
) : CoreAudioPlayerBackend {
    private val closed = AtomicBoolean()
    private val player = lazy {
        ExoPlayer.Builder(context).build().apply {
            setAudioAttributes(androidx.media3.common.AudioAttributes.DEFAULT, false)
        }
    }
    private var preload: Pair<HostAudioPreloadRequest, MediaSource>? = null
    private var gain = 1f
    private val observers = mutableSetOf<() -> Unit>()

    override suspend fun load(request: HostAudioLoadRequest) = control {
        val item = mediaItem(request.source, request.loadGeneration)
        val ready = preload?.takeIf {
            it.first.source == request.source && it.first.loadGeneration == currentMediaItem.generation
        }?.second
        val media = if (ready != null && ready.canUpdateMediaItem(item)) {
            ready.updateMediaItem(item)
            ready
        } else {
            mediaSource(request.source, item)
        }
        preload = null
        pause()
        setMediaSource(media, (request.startTimeSec.coerceAtLeast(0.0) * 1_000).toLong())
        volume = gain
        if (request.autoplay) focus.acquire()
        playWhenReady = request.autoplay
        prepare()
    }

    override suspend fun preloadNext(request: HostAudioPreloadRequest) = control {
        if (request.loadGeneration != currentMediaItem.generation || preload?.first == request) return@control
        preload = request.source?.let { request to mediaSource(it, mediaItem(it, request.loadGeneration)) }
    }

    override suspend fun play() = control {
        check(currentMediaItem != null)
        focus.acquire()
        this.play()
    }

    override suspend fun pause() = control { pause() }

    override suspend fun seek(request: HostAudioSeekRequest) = control {
        seekTo((request.positionSec.coerceAtLeast(0.0) * 1_000).toLong())
    }

    override suspend fun stop() = control {
        stop()
        clearMediaItems()
        preload = null
        focus.release()
    }

    override suspend fun setGain(request: HostAudioGainRequest) = control {
        gain = request.linearGain.coerceIn(0.0, 1.0).toFloat()
        volume = gain
    }

    override fun events(): Flow<HostAudioPlayerEvent> = callbackFlow {
        check(!closed.get())
        val executor = player.value
        fun publishClock(generation: Long) {
            trySend(HostAudioPlayerEvent.ClockAnchor(HostPlaybackClockAnchor(
                anchorMonotonicMs = SystemClock.elapsedRealtime().toString(),
                baseTimeSec = executor.currentPosition.coerceAtLeast(0) / 1_000.0,
                isPlaying = executor.isPlaying,
                outputLatencyMs = 0.0,
                rate = if (executor.isPlaying) executor.playbackParameters.speed.toDouble() else 0.0,
            ), generation))
        }

        fun publishState() {
            val generation = executor.currentMediaItem.generation ?: return
            if (executor.playerError != null || executor.playbackState == Player.STATE_ENDED) return
            val status = when {
                executor.isPlaying -> HostAudioPlaybackStatus.Playing
                executor.playbackState == Player.STATE_BUFFERING && executor.playWhenReady -> HostAudioPlaybackStatus.Buffering
                executor.playbackState == Player.STATE_BUFFERING -> HostAudioPlaybackStatus.Loading
                executor.playbackState == Player.STATE_READY -> HostAudioPlaybackStatus.Paused
                else -> HostAudioPlaybackStatus.Idle
            }
            val duration = executor.duration.takeIf { it != C.TIME_UNSET }?.div(1_000.0)
            trySend(HostAudioPlayerEvent.StateChanged(duration, generation, status))
            publishClock(generation)
        }

        val listener = object : Player.Listener {
            override fun onEvents(player: Player, events: Player.Events) { publishState() }
        }
        val analytics = object : AnalyticsListener {
            // Media3 supplies the event's timeline even if the current item changed.
            override fun onPlaybackStateChanged(eventTime: AnalyticsListener.EventTime, state: Int) {
                if (state != Player.STATE_ENDED) return
                val generation = eventTime.generation ?: return
                trySend(HostAudioPlayerEvent.Ended(generation))
            }

            override fun onPlayerError(eventTime: AnalyticsListener.EventTime, error: PlaybackException) {
                val generation = eventTime.generation ?: return
                trySend(HostAudioPlayerEvent.Error(hostNetworkError(error), generation))
            }
        }
        val finish: () -> Unit = { close(); Unit }
        observers += finish
        executor.addListener(listener)
        executor.addAnalyticsListener(analytics)
        executor.currentMediaItem.generation?.let { generation ->
            val error = executor.playerError
            when {
                error != null -> trySend(HostAudioPlayerEvent.Error(hostNetworkError(error), generation))
                executor.playbackState == Player.STATE_ENDED -> trySend(HostAudioPlayerEvent.Ended(generation))
                else -> publishState()
            }
        }
        val clock = launch {
            while (true) {
                delay(1_000)
                if (executor.isPlaying) executor.currentMediaItem.generation?.let(::publishClock)
            }
        }
        try {
            awaitClose()
        } finally {
            clock.cancel()
            observers -= finish
            if (!closed.get()) {
                executor.removeListener(listener)
                executor.removeAnalyticsListener(analytics)
            }
        }
    }.buffer(64, BufferOverflow.DROP_OLDEST).flowOn(Dispatchers.Main.immediate)

    private val MediaItem?.generation: Long? get() = this?.localConfiguration?.tag as? Long

    private val AnalyticsListener.EventTime.generation: Long?
        get() = if (windowIndex in 0 until timeline.windowCount) {
            timeline.getWindow(windowIndex, Timeline.Window()).mediaItem.generation
        } else null

    override fun close() {
        if (!closed.compareAndSet(false, true)) return
        onCoreMainThread {
            observers.toList().forEach { it() }
            observers.clear()
            if (player.isInitialized()) player.value.release()
            preload = null
            focus.release()
        }
    }

    private suspend fun control(action: ExoPlayer.() -> Unit) = withContext(Dispatchers.Main.immediate) {
        check(!closed.get())
        player.value.action()
    }

    private fun mediaItem(source: HostAudioSource, generation: Long): MediaItem {
        val uri = if (source.urlOrPath.startsWith('/')) Uri.fromFile(File(source.urlOrPath))
        else Uri.parse(source.urlOrPath).also { require(it.scheme == "http" || it.scheme == "https") }
        return MediaItem.Builder().setUri(uri).setMediaId(source.songId).setMimeType(source.mimeType)
            .setTag(generation).build()
    }

    private fun mediaSource(source: HostAudioSource, item: MediaItem): MediaSource {
        val http = DefaultHttpDataSource.Factory().setDefaultRequestProperties(source.headers)
        return DefaultMediaSourceFactory(DefaultDataSource.Factory(context, http)).createMediaSource(item)
    }
}

// Each request has its own listener so a delayed callback from an abandoned
// focus request cannot change the state of a newer one.
internal class CoreAudioFocus(private val requestFocus: ((Int) -> Unit) -> (() -> Unit)?) {
    constructor(context: Context) : this(requester(context))

    private var requestToken: Any? = null
    private var abandon: (() -> Unit)? = null
    val events = MutableSharedFlow<HostLifecycleEvent>(extraBufferCapacity = 16, onBufferOverflow = BufferOverflow.DROP_OLDEST)

    fun acquire() {
        if (requestToken != null) return
        val token = Any()
        requestToken = token
        try {
            abandon = checkNotNull(requestFocus { change ->
                if (requestToken !== token) return@requestFocus
                val event = when (change) {
                    AudioManager.AUDIOFOCUS_GAIN ->
                        HostLifecycleEvent.AudioInterruption(HostInterruptionPhase.Ended, true)
                    AudioManager.AUDIOFOCUS_LOSS -> {
                        release()
                        HostLifecycleEvent.AudioInterruption(HostInterruptionPhase.Lost, false)
                    }
                    AudioManager.AUDIOFOCUS_LOSS_TRANSIENT, AudioManager.AUDIOFOCUS_LOSS_TRANSIENT_CAN_DUCK ->
                        HostLifecycleEvent.AudioInterruption(HostInterruptionPhase.Began, false)
                    else -> null
                }
                if (event != null) events.tryEmit(event)
            }) { "Audio focus was denied" }
        } catch (error: Throwable) {
            requestToken = null
            throw error
        }
    }

    fun release() {
        val release = abandon
        requestToken = null
        abandon = null
        release?.invoke()
    }

    companion object {
        @Suppress("DEPRECATION")
        private fun requester(context: Context): ((Int) -> Unit) -> (() -> Unit)? {
            val manager = checkNotNull(context.getSystemService(AudioManager::class.java))
            return { onChange ->
                val listener = AudioManager.OnAudioFocusChangeListener(onChange)
                if (Build.VERSION.SDK_INT >= 26) {
                    val request = AudioFocusRequest.Builder(AudioManager.AUDIOFOCUS_GAIN)
                        .setAudioAttributes(android.media.AudioAttributes.Builder()
                            .setUsage(android.media.AudioAttributes.USAGE_MEDIA)
                            .setContentType(android.media.AudioAttributes.CONTENT_TYPE_MUSIC).build())
                        .setWillPauseWhenDucked(true)
                        .setOnAudioFocusChangeListener(listener, Handler(Looper.getMainLooper()))
                        .build()
                    if (manager.requestAudioFocus(request) == AudioManager.AUDIOFOCUS_REQUEST_GRANTED) {
                        { manager.abandonAudioFocusRequest(request) }
                    } else null
                } else if (manager.requestAudioFocus(
                        listener, AudioManager.STREAM_MUSIC, AudioManager.AUDIOFOCUS_GAIN,
                    ) == AudioManager.AUDIOFOCUS_REQUEST_GRANTED
                ) {
                    { manager.abandonAudioFocus(listener) }
                } else null
            }
        }
    }
}
