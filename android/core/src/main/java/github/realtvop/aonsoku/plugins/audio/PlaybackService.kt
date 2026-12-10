package github.realtvop.aonsoku.plugins.audio

import android.app.Notification
import android.app.NotificationChannel
import android.app.NotificationManager
import android.app.PendingIntent
import android.content.BroadcastReceiver
import android.content.Context
import android.content.Intent
import android.content.IntentFilter
import android.graphics.Bitmap
import android.graphics.BitmapFactory
import android.media.AudioManager
import android.net.Uri
import android.os.Binder
import android.content.pm.PackageManager
import android.os.Build
import android.Manifest
import android.os.Handler
import android.os.IBinder
import android.os.Looper
import androidx.annotation.OptIn
import androidx.core.app.NotificationCompat
import androidx.media.app.NotificationCompat.MediaStyle
import androidx.media3.common.AudioAttributes
import androidx.media3.common.C
import androidx.media3.common.MediaItem
import androidx.media3.common.ForwardingPlayer
import github.realtvop.aonsoku.sdk.generated.HostNowPlayingInfo
import github.realtvop.aonsoku.sdk.generated.HostSystemMediaCommand
import androidx.media3.common.MediaMetadata
import androidx.media3.common.PlaybackException
import androidx.media3.common.Player
import androidx.media3.common.util.UnstableApi
import androidx.media3.common.util.Util
import androidx.media3.exoplayer.DefaultRenderersFactory
import androidx.media3.exoplayer.ExoPlayer
import android.os.Bundle
import androidx.media3.session.CommandButton
import androidx.media3.session.MediaSession
import androidx.media3.session.MediaSessionService
import androidx.media3.session.SessionCommand
import androidx.media3.session.SessionResult
import com.google.common.util.concurrent.Futures
import com.google.common.util.concurrent.ListenableFuture
import github.realtvop.aonsoku.plugins.debug.NativeLogger
import github.realtvop.aonsoku.plugins.error.AonsokuNativeError
import github.realtvop.aonsoku.plugins.AppServices
import github.realtvop.aonsoku.plugins.R
import github.realtvop.aonsoku.plugins.data.CompanionPreviewIds
import github.realtvop.aonsoku.plugins.data.LibraryService
import kotlinx.coroutines.CancellationException
import kotlinx.coroutines.CoroutineScope
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.Job
import kotlinx.coroutines.SupervisorJob
import kotlinx.coroutines.cancel
import kotlinx.coroutines.flow.MutableSharedFlow
import kotlinx.coroutines.flow.MutableStateFlow
import kotlinx.coroutines.flow.SharedFlow
import kotlinx.coroutines.flow.StateFlow
import kotlinx.coroutines.launch
import kotlinx.coroutines.withContext

/**
 * The Media3 service of the app: it owns the foreground notification and the
 * single media session. Core songs and remote playback are projected into the
 * session through [showCoreMedia]; the service plays internet radio itself
 * with its own ExoPlayer. Queue, scrobbling and persistence belong to the core.
 */
class PlaybackService : MediaSessionService(), AudioService {

    companion object {
        private const val PLAYBACK_LIBRARY_PAGE = 200L
        private const val NOTIFICATION_ID = 1001
        private const val CHANNEL_ID = "aonsoku_playback"

        const val ACTION_PLAY_PAUSE = "github.realtvop.aonsoku.action.PLAY_PAUSE"
        const val ACTION_SKIP_NEXT = "github.realtvop.aonsoku.action.SKIP_NEXT"
        const val ACTION_SKIP_PREV = "github.realtvop.aonsoku.action.SKIP_PREV"
        const val ACTION_STOP = "github.realtvop.aonsoku.action.STOP"
        const val ACTION_TOGGLE_SHUFFLE = "github.realtvop.aonsoku.action.TOGGLE_SHUFFLE"
        const val ACTION_TOGGLE_LIKE = "github.realtvop.aonsoku.action.TOGGLE_LIKE"

        /** Set on the intent of the notification and the session: the app opens its player. */
        const val EXTRA_OPEN_PLAYER = "github.realtvop.aonsoku.extra.OPEN_PLAYER"

        private const val REQUEST_CODE_CONTENT = 1000
        private const val REQUEST_CODE_PLAY_PAUSE = 1001
        private const val REQUEST_CODE_SKIP_NEXT = 1002
        private const val REQUEST_CODE_SKIP_PREV = 1003
        private const val REQUEST_CODE_STOP = 1004
        private const val REQUEST_CODE_TOGGLE_SHUFFLE = 1005
        private const val REQUEST_CODE_TOGGLE_LIKE = 1006
    }

    private var mediaSession: MediaSession? = null
    private var player: Player? = null
    private var basePlayer: ExoPlayer? = null
    private var isBoundToActivity = false
    private var currentRadioId: String? = null
    private var currentMetadata: MediaMetadata? = null
    private var lastPlaybackState = "idle"
    private var isBuffering = false
    private val stateHandler = Handler(Looper.getMainLooper())
    private val _playbackState = MutableStateFlow(AudioPlaybackSnapshot())
    private val _events = MutableSharedFlow<AudioEvent>(extraBufferCapacity = 128)

    override val playbackState: StateFlow<AudioPlaybackSnapshot> = _playbackState
    override val events: SharedFlow<AudioEvent> = _events

    private val stateProgressRunnable = object : Runnable {
        override fun run() {
            if (player?.isPlaying == true) {
                val snapshot = currentPlaybackSnapshot()
                _playbackState.value = snapshot
                emitStateEvent(AudioEvent.Progress(snapshot))
                stateHandler.postDelayed(this, 250L)
            }
        }
    }

    private fun startStateProgressUpdates() {
        stateHandler.removeCallbacks(stateProgressRunnable)
        stateHandler.post(stateProgressRunnable)
    }

    private fun stopStateProgressUpdates() {
        stateHandler.removeCallbacks(stateProgressRunnable)
    }

    private var volumeReceiver: BroadcastReceiver? = null
    private var headphoneReceiver: BroadcastReceiver? = null
    private var audioDeviceCallback: android.media.AudioDeviceCallback? = null
    private val libraryService by lazy { LibraryService.getInstance(applicationContext) }
    private var sleepTimerHandler: Handler? = null
    private var sleepTimerEndTime: Long = 0L

    private var currentItemLiked: Boolean = false
        set(value) {
            field = value
            updateNotification()
            mediaSession?.setCustomLayout(getCustomLayoutButtons())
        }
    private var sleepTimerMode: String = "duration"
    private var isTransitioning = false

    private val CUSTOM_COMMAND_TOGGLE_SHUFFLE by lazy {
        SessionCommand(ACTION_TOGGLE_SHUFFLE, Bundle.EMPTY)
    }
    private val CUSTOM_COMMAND_TOGGLE_LIKE by lazy {
        SessionCommand(ACTION_TOGGLE_LIKE, Bundle.EMPTY)
    }

    private fun getCustomLayoutButtons(): List<CommandButton> {
        // Referenced directly: resource shrinking keeps only what code refers to.
        val likeIcon = if (currentItemLiked) R.drawable.ic_favorite else R.drawable.ic_favorite_border

        val shuffleButton = CommandButton.Builder()
            .setSessionCommand(CUSTOM_COMMAND_TOGGLE_SHUFFLE)
            .setDisplayName("Shuffle")
            .setIconResId(R.drawable.ic_shuffle)
            .build()

        val likeButton = CommandButton.Builder()
            .setSessionCommand(CUSTOM_COMMAND_TOGGLE_LIKE)
            .setDisplayName("Like")
            .setIconResId(likeIcon)
            .build()

        return listOf(shuffleButton, likeButton)
    }

    private val serviceScope = CoroutineScope(SupervisorJob() + Dispatchers.Main)

    /** Tells the app a transport command the service cannot complete itself. */
    private fun emitRemoteCommand(command: String, position: Double? = null) {
        emitStateEvent(AudioEvent.RemoteCommand(command, position))
    }

    private fun emitPlaybackState(state: String) {
        lastPlaybackState = state
        isBuffering = state == "loading"
        publishPlaybackSnapshot()
        emitStateEvent(AudioEvent.PlaybackStateChanged(currentPlaybackSnapshot()))
    }

    /** Plays, from the start again when [player] has played to its end: an ended player ignores play(). */
    private fun resume(player: Player) {
        if (player.playbackState == Player.STATE_ENDED) player.seekToDefaultPosition()
        player.play()
    }

    /**
     * Whether the notification offers Pause: the player means to play, while it waits for audio
     * too, as the media session reports it (buffering, with Pause). `isPlaying` turns false
     * while buffering, which showed Play and made the button resume instead of pausing.
     */
    @OptIn(UnstableApi::class)
    private fun showsPauseAction(): Boolean {
        val current = player ?: return false
        return !Util.shouldShowPlayButton(current)
    }

    private fun emitEnded(reason: String) {
        publishPlaybackSnapshot()
        emitStateEvent(AudioEvent.Ended(reason, currentPlaybackSnapshot()))
    }

    private fun emitSleepTimerFired(reason: String) {
        emitStateEvent(AudioEvent.SleepTimerFired(reason, currentPlaybackSnapshot()))
    }

    private fun emitError(code: String, message: String) {
        emitStateEvent(AudioEvent.Error(code, message, currentPlaybackSnapshot()))
    }

    /** Ends radio playback and the projected media before credentials can change. */
    suspend fun clearAccountPlayback() {
        showCoreMedia(null, false)
        execute(AudioCommand.ClearPlayback)
    }

    inner class LocalBinder : Binder() {
        fun getService(): PlaybackService = this@PlaybackService
        fun getAudioService(): AudioService = this@PlaybackService
    }

    private val binder = LocalBinder()

    fun getPlayer(): Player? = player
    fun getSession(): MediaSession? = mediaSession

    override fun requestAudioFocus(): Boolean {
        // ExoPlayer owns the AudioFocusRequest configured in onCreate().
        // Calling play() is the actual request; this method is the typed
        // boundary used by native clients before issuing that command.
        return true
    }

    override fun getSystemVolume(): Double {
        val audioManager = getSystemService(Context.AUDIO_SERVICE) as AudioManager
        val current = audioManager.getStreamVolume(AudioManager.STREAM_MUSIC)
        val max = audioManager.getStreamMaxVolume(AudioManager.STREAM_MUSIC)
        return if (max > 0) current.toDouble() / max.toDouble() else 0.0
    }

    override fun setSystemVolume(value: Double): Double {
        setSystemVolumeValue(value)
        return getSystemVolume()
    }

    override fun getSleepTimerRemaining(): Double {
        if (sleepTimerEndTime <= 0L) return 0.0
        return (sleepTimerEndTime - System.currentTimeMillis()).coerceAtLeast(0L) / 1000.0
    }

    override fun getSleepTimerMode(): String = sleepTimerMode

    override fun setLikeActive(active: Boolean) {
        stateHandler.post { currentItemLiked = active }
    }

    private fun playRadio(command: AudioCommand.PlayRadio): AudioCommandResult {
        val currentPlayer = player
            ?: return AudioCommandResult.Failure("not_ready", "Playback service is not ready")
        currentRadioId = command.radioId
        basePlayer?.volume = 1f
        val metadata = MediaMetadata.Builder()
            .setTitle(command.name)
            .setArtist(command.subtitle)
            .build()
        currentMetadata = metadata
        val mediaItem = MediaItem.Builder()
            .setUri(Uri.parse(command.streamUrl))
            .setMediaMetadata(metadata)
            .build()
        isTransitioning = true
        currentPlayer.stop()
        currentPlayer.clearMediaItems()
        currentPlayer.setMediaItem(mediaItem)
        currentPlayer.prepare()
        emitPlaybackState("loading")
        currentPlayer.play()
        showNotification()
        return AudioCommandResult.Success
    }

    fun stopRadioForCorePlayback() {
        if (currentRadioId == null) return
        cancelSleepTimer()
        clearPlayback()
        if (!coreMediaVisible) {
            stopForeground(STOP_FOREGROUND_REMOVE)
            getSystemService(NotificationManager::class.java).cancel(NOTIFICATION_ID)
            isForegroundStarted = false
        }
    }

    private fun clearPlayback() {
        player?.stop()
        player?.clearMediaItems()
        currentRadioId = null
        currentMetadata = null
        basePlayer?.volume = 1f
        emitPlaybackState("idle")
    }

    override suspend fun execute(command: AudioCommand): AudioCommandResult =
        withContext(Dispatchers.Main.immediate) {
            val currentPlayer = player
            if (currentPlayer == null && command !is AudioCommand.SetVolume) {
                return@withContext AudioCommandResult.Failure(
                    "not_ready",
                    "Playback service is not ready",
                )
            }
            try {
                when (command) {
                    AudioCommand.Play -> {
                        requestAudioFocus()
                        currentPlayer?.let(::resume)
                    }
                    AudioCommand.Pause -> currentPlayer?.pause()
                    AudioCommand.TogglePlayPause -> {
                        if (currentPlayer?.playWhenReady == true) {
                            currentPlayer.pause()
                        } else {
                            requestAudioFocus()
                            currentPlayer?.let(::resume)
                        }
                    }
                    AudioCommand.Stop -> {
                        currentPlayer?.pause()
                        currentPlayer?.seekTo(0)
                        emitPlaybackState("stopped")
                    }
                    is AudioCommand.SetVolume -> setSystemVolumeValue(command.value)
                    is AudioCommand.SetSleepTimer -> setSleepTimer(command.seconds, command.mode)
                    AudioCommand.CancelSleepTimer -> cancelSleepTimer()
                    is AudioCommand.PlayRadio -> return@withContext playRadio(command)
                    AudioCommand.ClearPlayback -> clearPlayback()
                    else -> return@withContext AudioCommandResult.Failure(
                        "unsupported",
                        "Songs play through the core: ${command.javaClass.simpleName}",
                    )
                }
                AudioCommandResult.Success
            } catch (error: Throwable) {
                AudioCommandResult.Failure(
                    "command_failed",
                    error.message ?: "Audio command failed",
                )
            }
        }

    private fun currentPlaybackSnapshot(): AudioPlaybackSnapshot {
        val currentPlayer = player
        val duration = currentPlayer?.duration?.takeUnless { it == C.TIME_UNSET } ?: 0L
        return AudioPlaybackSnapshot(
            state = lastPlaybackState,
            currentTimeSeconds = (currentPlayer?.currentPosition ?: 0L) / 1000.0,
            durationSeconds = duration / 1000.0,
            bufferedTimeSeconds = (currentPlayer?.bufferedPosition ?: 0L) / 1000.0,
            isPlaying = currentPlayer?.isPlaying == true,
            isBuffering = isBuffering,
            playWhenReady = currentPlayer?.playWhenReady == true,
            volume = getSystemVolume(),
            radioId = currentRadioId,
        )
    }

    private fun publishPlaybackSnapshot() {
        _playbackState.value = currentPlaybackSnapshot()
    }

    private fun emitStateEvent(event: AudioEvent) {
        _events.tryEmit(event)
    }

    override fun onCreate() {
        super.onCreate()
        NativeLogger.info("PlaybackService created", "playback-service")
        AppServices.getInstance(applicationContext).registerAudioService(this)

        createNotificationChannel()

        val audioAttributes = AudioAttributes.Builder()
            .setUsage(C.USAGE_MEDIA)
            .setContentType(C.AUDIO_CONTENT_TYPE_MUSIC)
            .build()

        val renderersFactory = DefaultRenderersFactory(this)
            .setExtensionRendererMode(DefaultRenderersFactory.EXTENSION_RENDERER_MODE_PREFER)

        val basePlayer = ExoPlayer.Builder(this)
            .setRenderersFactory(renderersFactory)
            .setAudioAttributes(audioAttributes, true)
            .setHandleAudioBecomingNoisy(true)
            .setWakeMode(C.WAKE_MODE_NETWORK)
            .build()
        this.basePlayer = basePlayer

        // Force skip commands so notification action buttons are always visible.
        // ExoPlayer only advertises COMMAND_SEEK_TO_NEXT / _PREVIOUS when the
        // timeline has more than one item; without them, the system may hide
        // the action buttons added to the MediaStyle notification.
        player = object : ForwardingPlayer(basePlayer) {
            override fun getAvailableCommands(): Player.Commands {
                return super.getAvailableCommands().buildUpon()
                    .add(COMMAND_SEEK_TO_NEXT)
                    .add(COMMAND_SEEK_TO_PREVIOUS)
                    .add(COMMAND_SEEK_TO_NEXT_MEDIA_ITEM)
                    .add(COMMAND_SEEK_TO_PREVIOUS_MEDIA_ITEM)
                    .add(COMMAND_SET_SHUFFLE_MODE)
                    .add(COMMAND_SET_REPEAT_MODE)
                    .build()
            }

            override fun getMediaMetadata(): MediaMetadata {
                return currentMetadata ?: super.getMediaMetadata()
            }

            override fun setShuffleModeEnabled(shuffleModeEnabled: Boolean) {
                if (shuffleModeEnabled) emitRemoteCommand("shuffle")
            }
        }

        player?.addListener(object : Player.Listener {
            override fun onPlaybackStateChanged(playbackState: Int) {
                when (playbackState) {
                    Player.STATE_BUFFERING -> {
                        isBuffering = true
                        lastPlaybackState = "loading"
                        publishPlaybackSnapshot()
                        emitStateEvent(AudioEvent.BufferingChanged(currentPlaybackSnapshot()))
                    }
                    Player.STATE_READY -> {
                        isBuffering = false
                        lastPlaybackState = if (player?.isPlaying == true) "playing" else "paused"
                        publishPlaybackSnapshot()
                        emitStateEvent(AudioEvent.BufferingChanged(currentPlaybackSnapshot()))
                        if (player?.duration?.let { it != C.TIME_UNSET } == true) {
                            emitStateEvent(AudioEvent.DurationChanged(currentPlaybackSnapshot()))
                        }
                    }
                    Player.STATE_IDLE -> {
                        isBuffering = false
                        lastPlaybackState = "idle"
                        publishPlaybackSnapshot()
                    }
                    else -> Unit
                }
                if (playbackState == Player.STATE_ENDED) {
                    if (sleepTimerMode == "endOfTrack") {
                        sleepTimerMode = "duration"
                        player?.pause()
                        player?.seekTo(0)
                        emitPlaybackState("paused")
                        emitSleepTimerFired("endOfTrack")
                        return
                    }
                    emitEnded("finished")
                }

                val currentPlayer = player
                if (currentPlayer != null) {
                    if (playbackState == Player.STATE_READY && !currentPlayer.playWhenReady) {
                        isTransitioning = false
                        if (!isBoundToActivity) {
                            stopForeground(STOP_FOREGROUND_REMOVE)
                            stopSelf()
                        }
                    } else if (playbackState == Player.STATE_IDLE) {
                        isTransitioning = false
                        if (!isBoundToActivity) {
                            stopForeground(STOP_FOREGROUND_REMOVE)
                            stopSelf()
                        }
                    }
                }
            }

            override fun onPlayerError(error: PlaybackException) {
                isBuffering = false
                isTransitioning = false
                val code = mapPlayerErrorCode(error)
                NativeLogger.error(
                    "Player error: $code - ${error.localizedMessage}",
                    "playback-service",
                )
                emitStateEvent(AudioEvent.BufferingChanged(currentPlaybackSnapshot()))
                emitError(code, error.localizedMessage ?: "Unknown ExoPlayer error")
                emitPlaybackState("failed")
            }

            override fun onPlayWhenReadyChanged(playWhenReady: Boolean, reason: Int) {
                // Pausing or resuming while the player waits for audio leaves
                // isPlaying false, so only this reports the new intent.
                publishPlaybackSnapshot()
            }

            override fun onIsPlayingChanged(isPlaying: Boolean) {
                lastPlaybackState = if (isPlaying) "playing" else "paused"
                publishPlaybackSnapshot()
                emitStateEvent(AudioEvent.PlaybackStateChanged(currentPlaybackSnapshot()))
                updateNotification()
                if (isPlaying) {
                    isTransitioning = false
                    startStateProgressUpdates()
                } else {
                    stopStateProgressUpdates()
                    if (!isTransitioning && !isBoundToActivity) {
                        stopForeground(STOP_FOREGROUND_REMOVE)
                        stopSelf()
                    }
                }
            }
        })

        val callback = object : MediaSession.Callback {
            override fun onConnect(
                session: MediaSession,
                controller: MediaSession.ControllerInfo
            ): MediaSession.ConnectionResult {
                val connectionResult = super.onConnect(session, controller)
                val availableSessionCommands = connectionResult.availableSessionCommands.buildUpon()
                    .add(CUSTOM_COMMAND_TOGGLE_SHUFFLE)
                    .add(CUSTOM_COMMAND_TOGGLE_LIKE)
                    .build()
                val availablePlayerCommands = connectionResult.availablePlayerCommands.buildUpon()
                    .add(Player.COMMAND_SEEK_TO_NEXT)
                    .add(Player.COMMAND_SEEK_TO_PREVIOUS)
                    .add(Player.COMMAND_SEEK_TO_NEXT_MEDIA_ITEM)
                    .add(Player.COMMAND_SEEK_TO_PREVIOUS_MEDIA_ITEM)
                    .add(Player.COMMAND_SET_SHUFFLE_MODE)
                    .add(Player.COMMAND_SET_REPEAT_MODE)
                    .build()
                return MediaSession.ConnectionResult.AcceptedResultBuilder(session)
                    .setAvailableSessionCommands(availableSessionCommands)
                    .setAvailablePlayerCommands(availablePlayerCommands)
                    .setCustomLayout(getCustomLayoutButtons())
                    .build()
            }

            override fun onPostConnect(session: MediaSession, controller: MediaSession.ControllerInfo) {
                super.onPostConnect(session, controller)
                session.setCustomLayout(controller, getCustomLayoutButtons())
            }

            override fun onCustomCommand(
                session: MediaSession,
                controller: MediaSession.ControllerInfo,
                customCommand: SessionCommand,
                args: Bundle
            ): ListenableFuture<SessionResult> {
                when (customCommand.customAction) {
                    ACTION_TOGGLE_SHUFFLE -> {
                        emitRemoteCommand("shuffle")
                        session.setCustomLayout(getCustomLayoutButtons())
                        return Futures.immediateFuture(SessionResult(SessionResult.RESULT_SUCCESS))
                    }
                    ACTION_TOGGLE_LIKE -> {
                        emitRemoteCommand("like")
                        session.setCustomLayout(getCustomLayoutButtons())
                        return Futures.immediateFuture(SessionResult(SessionResult.RESULT_SUCCESS))
                    }
                }
                return super.onCustomCommand(session, controller, customCommand, args)
            }

            override fun onPlayerCommandRequest(
                session: MediaSession,
                controller: MediaSession.ControllerInfo,
                playerCommand: Int
            ): Int {
                if (session.player === coreSessionPlayer) {
                    return super.onPlayerCommandRequest(session, controller, playerCommand)
                }
                val commandName = when (playerCommand) {
                    Player.COMMAND_SEEK_TO_NEXT, Player.COMMAND_SEEK_TO_NEXT_MEDIA_ITEM -> "next"
                    Player.COMMAND_SEEK_TO_PREVIOUS, Player.COMMAND_SEEK_TO_PREVIOUS_MEDIA_ITEM -> "previous"
                    Player.COMMAND_PLAY_PAUSE -> "togglePlayPause"
                    else -> null
                }
                if (commandName != null) {
                    emitRemoteCommand(commandName)
                    return SessionResult.RESULT_INFO_SKIPPED
                }
                return super.onPlayerCommandRequest(session, controller, playerCommand)
            }
        }

        mediaSession = MediaSession.Builder(this, player!!)
            .setCallback(callback)
            .setCustomLayout(getCustomLayoutButtons())
            .setSessionActivity(openPlayerIntent())
            .build()

        registerSystemReceivers()
        AppServices.current()?.currentCoreBridge()?.refreshSystemMedia()
        showNotification()
    }

    /** Opens the app on its player, for the notification and the system's media controls. */
    private fun openPlayerIntent(): PendingIntent {
        val openIntent = packageManager.getLaunchIntentForPackage(packageName)?.apply {
            addFlags(Intent.FLAG_ACTIVITY_SINGLE_TOP or Intent.FLAG_ACTIVITY_CLEAR_TOP)
            putExtra(EXTRA_OPEN_PLAYER, true)
        } ?: Intent()
        return PendingIntent.getActivity(
            this,
            REQUEST_CODE_CONTENT,
            openIntent,
            PendingIntent.FLAG_UPDATE_CURRENT or PendingIntent.FLAG_IMMUTABLE,
        )
    }

    private fun mapPlayerErrorCode(error: PlaybackException): String =
        when (error.errorCode) {
            PlaybackException.ERROR_CODE_BEHIND_LIVE_WINDOW,
            PlaybackException.ERROR_CODE_TIMEOUT,
            PlaybackException.ERROR_CODE_IO_UNSPECIFIED,
            PlaybackException.ERROR_CODE_IO_NETWORK_CONNECTION_FAILED,
            PlaybackException.ERROR_CODE_IO_NETWORK_CONNECTION_TIMEOUT,
            PlaybackException.ERROR_CODE_IO_BAD_HTTP_STATUS -> "network_error"
            PlaybackException.ERROR_CODE_DECODER_INIT_FAILED,
            PlaybackException.ERROR_CODE_DECODER_QUERY_FAILED,
            PlaybackException.ERROR_CODE_DECODING_FAILED,
            PlaybackException.ERROR_CODE_PARSING_CONTAINER_MALFORMED,
            PlaybackException.ERROR_CODE_PARSING_CONTAINER_UNSUPPORTED -> "invalid_media"
            PlaybackException.ERROR_CODE_DRM_UNSPECIFIED,
            PlaybackException.ERROR_CODE_DRM_SCHEME_UNSUPPORTED,
            PlaybackException.ERROR_CODE_DRM_PROVISIONING_FAILED,
            PlaybackException.ERROR_CODE_DRM_CONTENT_ERROR,
            PlaybackException.ERROR_CODE_DRM_LICENSE_ACQUISITION_FAILED,
            PlaybackException.ERROR_CODE_DRM_DISALLOWED_OPERATION -> "drm_error"
            PlaybackException.ERROR_CODE_REMOTE_ERROR -> "remote_error"
            else -> AonsokuNativeError.CODE_PLAYBACK_FAILED
        }

    private fun registerSystemReceivers() {
        val volume = object : BroadcastReceiver() {
            override fun onReceive(context: Context?, intent: Intent?) {
                if (intent?.action == "android.media.VOLUME_CHANGED_ACTION") {
                    val streamType = intent.getIntExtra(
                        "android.media.EXTRA_VOLUME_STREAM_TYPE",
                        -1,
                    )
                    if (streamType == AudioManager.STREAM_MUSIC) {
                        emitSystemVolumeChanged()
                    }
                }
            }
        }
        val headphone = object : BroadcastReceiver() {
            override fun onReceive(context: Context?, intent: Intent?) {
                if (intent?.action == AudioManager.ACTION_AUDIO_BECOMING_NOISY) {
                    emitStateEvent(AudioEvent.RouteChanged("headphone_unplugged"))
                }
            }
        }
        volumeReceiver = volume
        headphoneReceiver = headphone
        if (Build.VERSION.SDK_INT >= 33) {
            registerReceiver(
                volume,
                IntentFilter("android.media.VOLUME_CHANGED_ACTION"),
                Context.RECEIVER_EXPORTED,
            )
            registerReceiver(
                headphone,
                IntentFilter(AudioManager.ACTION_AUDIO_BECOMING_NOISY),
                Context.RECEIVER_EXPORTED,
            )
        } else {
            registerReceiver(volume, IntentFilter("android.media.VOLUME_CHANGED_ACTION"))
            registerReceiver(headphone, IntentFilter(AudioManager.ACTION_AUDIO_BECOMING_NOISY))
        }
        emitSystemVolumeChanged()
        if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.M) {
            val audioManager = getSystemService(Context.AUDIO_SERVICE) as AudioManager
            val callback = object : android.media.AudioDeviceCallback() {
                override fun onAudioDevicesAdded(addedDevices: Array<out android.media.AudioDeviceInfo>?) {
                    scheduleVolumeRefresh()
                }

                override fun onAudioDevicesRemoved(removedDevices: Array<out android.media.AudioDeviceInfo>?) {
                    scheduleVolumeRefresh()
                }
            }
            audioManager.registerAudioDeviceCallback(callback, stateHandler)
            audioDeviceCallback = callback
        }
    }

    private fun unregisterSystemReceivers() {
        volumeReceiver?.let { receiver ->
            try {
                unregisterReceiver(receiver)
            } catch (_: Exception) {
            }
        }
        headphoneReceiver?.let { receiver ->
            try {
                unregisterReceiver(receiver)
            } catch (_: Exception) {
            }
        }
        volumeReceiver = null
        headphoneReceiver = null
        if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.M) {
            audioDeviceCallback?.let { callback ->
                val audioManager = getSystemService(Context.AUDIO_SERVICE) as AudioManager
                audioManager.unregisterAudioDeviceCallback(callback)
            }
            audioDeviceCallback = null
        }
    }

    private fun scheduleVolumeRefresh() {
        emitSystemVolumeChanged()
        stateHandler.postDelayed({ emitSystemVolumeChanged() }, 300L)
        stateHandler.postDelayed({ emitSystemVolumeChanged() }, 800L)
    }

    private fun emitSystemVolumeChanged() {
        val volume = getSystemVolume()
        publishPlaybackSnapshot()
        emitStateEvent(AudioEvent.SystemVolumeChanged(volume))
    }

    private fun setSystemVolumeValue(value: Double) {
        val audioManager = getSystemService(Context.AUDIO_SERVICE) as AudioManager
        val max = audioManager.getStreamMaxVolume(AudioManager.STREAM_MUSIC)
        audioManager.setStreamVolume(
            AudioManager.STREAM_MUSIC,
            (value.coerceIn(0.0, 1.0) * max).toInt(),
            0,
        )
        emitSystemVolumeChanged()
    }

    private fun setSleepTimer(seconds: Double, mode: String) {
        cancelSleepTimer()
        sleepTimerMode = mode
        if (mode == "endOfTrack") return
        if (seconds <= 0.0) return
        sleepTimerEndTime = System.currentTimeMillis() + (seconds * 1000).toLong()
        sleepTimerHandler = Handler(Looper.getMainLooper()).also { handler ->
            handler.postDelayed({
                sleepTimerHandler = null
                sleepTimerEndTime = 0L
                sleepTimerMode = "duration"
                player?.pause()
                emitPlaybackState("paused")
                emitSleepTimerFired("duration")
            }, (seconds * 1000).toLong())
        }
    }

    private fun cancelSleepTimer() {
        sleepTimerHandler?.removeCallbacksAndMessages(null)
        sleepTimerHandler = null
        sleepTimerEndTime = 0L
        sleepTimerMode = "duration"
    }

    private fun createNotificationChannel() {
        if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.O) {
            val channel = NotificationChannel(
                CHANNEL_ID,
                "Playback",
                NotificationManager.IMPORTANCE_LOW
            ).apply {
                description = "Music playback controls"
                setShowBadge(false)
            }
            val manager = getSystemService(NotificationManager::class.java)
            manager.createNotificationChannel(channel)
            NativeLogger.info("Notification channel created: $CHANNEL_ID", "playback-service")
        }
    }


    private fun serviceAction(action: String, code: Int): PendingIntent = PendingIntent.getService(
        this,
        code,
        Intent(this, PlaybackService::class.java).setAction(action),
        PendingIntent.FLAG_UPDATE_CURRENT or PendingIntent.FLAG_IMMUTABLE,
    )

    private fun buildNotification(isPlaying: Boolean = false): Notification {
        val session = mediaSession
        val metadata = session?.player?.mediaMetadata
        val title = metadata?.title?.toString() ?: "Aonsoku"
        val text = metadata?.artist?.toString() ?: "Playing"
        val subText = metadata?.albumTitle?.toString()

        val style = MediaStyle()
            .setShowActionsInCompactView(1, 2, 3)
        if (session != null) {
            style.setMediaSession(session.sessionCompatToken)
        }

        val playPauseIcon = if (isPlaying) android.R.drawable.ic_media_pause else android.R.drawable.ic_media_play
        val playPauseLabel = if (isPlaying) "Pause" else "Play"
        val likeIcon = if (currentItemLiked) R.drawable.ic_favorite else R.drawable.ic_favorite_border

        return NotificationCompat.Builder(this, CHANNEL_ID)
            .setSmallIcon(R.drawable.icon_transparent)
            .setContentTitle(title)
            .setContentText(text)
            .setSubText(subText)
            .setContentIntent(openPlayerIntent())
            .setDeleteIntent(serviceAction(ACTION_STOP, REQUEST_CODE_STOP))
            .setOngoing(true)
            .setVisibility(NotificationCompat.VISIBILITY_PUBLIC)
            .setCategory(NotificationCompat.CATEGORY_TRANSPORT)
            .setStyle(style)
            .addAction(R.drawable.ic_shuffle, "Shuffle", serviceAction(ACTION_TOGGLE_SHUFFLE, REQUEST_CODE_TOGGLE_SHUFFLE))
            .addAction(android.R.drawable.ic_media_previous, "Previous", serviceAction(ACTION_SKIP_PREV, REQUEST_CODE_SKIP_PREV))
            .addAction(playPauseIcon, playPauseLabel, serviceAction(ACTION_PLAY_PAUSE, REQUEST_CODE_PLAY_PAUSE))
            .addAction(android.R.drawable.ic_media_next, "Next", serviceAction(ACTION_SKIP_NEXT, REQUEST_CODE_SKIP_NEXT))
            .addAction(likeIcon, "Like", serviceAction(ACTION_TOGGLE_LIKE, REQUEST_CODE_TOGGLE_LIKE))
            .build()
    }

    private fun hasNotificationPermission(): Boolean {
        if (Build.VERSION.SDK_INT < 33) return true
        return checkSelfPermission(Manifest.permission.POST_NOTIFICATIONS) ==
            PackageManager.PERMISSION_GRANTED
    }

    private var isForegroundStarted = false
    private var coreLocalPlayIntent = false
    private var coreMediaVisible = false
    private var coreMediaRemote = false
    private var coreArtworkKey: Pair<String, String>? = null
    private var coreArtworkJob: Job? = null
    private var coreArtwork: Bitmap? = null
    private var coreArtworkData: ByteArray? = null
    private var coreNowPlaying: HostNowPlayingInfo? = null
    private val coreSessionPlayer by lazy { CoreSessionPlayer(::dispatchCoreMedia) }

    private fun dispatchCoreMedia(command: HostSystemMediaCommand) {
        AppServices.current()?.currentCoreBridge()?.dispatchSystemMedia(command)
    }

    var coreDebugState: (() -> Pair<AudioPlaybackSnapshot, AudioQueueSnapshot>?)? = null

    internal fun debugCorePlayback(): Pair<AudioPlaybackSnapshot, AudioQueueSnapshot>? {
        val (playback, queue) = coreDebugState?.invoke() ?: return null
        val buffered = if (coreMediaRemote) null else AppServices.current()?.currentCoreBridge()?.debugBufferedPosition()
        return playback.copy(
            bufferedTimeSeconds = buffered ?: playback.bufferedTimeSeconds,
            playWhenReady = playback.playWhenReady || coreLocalPlayIntent,
        ) to queue
    }

    internal fun dispatchDebugCoreCommand(command: HostSystemMediaCommand): Boolean {
        if (!coreMediaVisible && coreDebugState?.invoke() == null) return false
        dispatchCoreMedia(command)
        return true
    }

    internal fun showCoreMedia(info: HostNowPlayingInfo?, localPlayIntent: Boolean, remote: Boolean = false) {
        coreNowPlaying = info
        coreMediaRemote = remote
        val key = info?.artworkUrl?.let { info.songId to it }
        if (key != coreArtworkKey) {
            coreArtworkKey = key
            coreArtworkJob?.cancel()
            coreArtwork = null
            coreArtworkData = null
            coreArtworkJob = key?.let { loadCoreArtwork(it) }
        }
        val notifications = getSystemService(NotificationManager::class.java)
        if (info == null && !localPlayIntent) {
            if (!coreMediaVisible) return
            coreMediaVisible = false
            coreLocalPlayIntent = false
            player?.let { mediaSession?.setPlayer(it) }
            coreSessionPlayer.update(null, false)
            stopForeground(STOP_FOREGROUND_REMOVE)
            notifications.cancel(NOTIFICATION_ID)
            isForegroundStarted = false
            return
        }
        coreMediaVisible = true
        coreLocalPlayIntent = localPlayIntent
        coreSessionPlayer.update(info, localPlayIntent, coreArtworkData)
        mediaSession?.let { if (it.player !== coreSessionPlayer) it.setPlayer(coreSessionPlayer) }
        val showsPause = localPlayIntent || info?.isPlaying == true
        fun action(action: String, code: Int) = PendingIntent.getService(
            this, code, Intent(this, PlaybackService::class.java).setAction(action),
            PendingIntent.FLAG_UPDATE_CURRENT or PendingIntent.FLAG_IMMUTABLE,
        )
        val notification = NotificationCompat.Builder(this, CHANNEL_ID)
            .setSmallIcon(R.drawable.icon_transparent)
            .setContentTitle(info?.title ?: "Aonsoku")
            .setContentText(info?.artist)
            .setSubText(info?.album)
            .setLargeIcon(coreArtwork)
            .setContentIntent(openPlayerIntent())
            .setDeleteIntent(action(ACTION_STOP, REQUEST_CODE_STOP))
            .setOngoing(localPlayIntent)
            .setVisibility(NotificationCompat.VISIBILITY_PUBLIC)
            .setCategory(NotificationCompat.CATEGORY_TRANSPORT)
            .setStyle(MediaStyle().setMediaSession(mediaSession?.sessionCompatToken).setShowActionsInCompactView(1, 2, 3))
            .addAction(R.drawable.ic_shuffle, "Shuffle", action(ACTION_TOGGLE_SHUFFLE, REQUEST_CODE_TOGGLE_SHUFFLE))
            .addAction(android.R.drawable.ic_media_previous, "Previous", action(ACTION_SKIP_PREV, REQUEST_CODE_SKIP_PREV))
            .addAction(
                if (showsPause) android.R.drawable.ic_media_pause else android.R.drawable.ic_media_play,
                if (showsPause) "Pause" else "Play",
                action(ACTION_PLAY_PAUSE, REQUEST_CODE_PLAY_PAUSE),
            )
            .addAction(android.R.drawable.ic_media_next, "Next", action(ACTION_SKIP_NEXT, REQUEST_CODE_SKIP_NEXT))
            .addAction(
                if (currentItemLiked) R.drawable.ic_favorite else R.drawable.ic_favorite_border, "Like",
                action(ACTION_TOGGLE_LIKE, REQUEST_CODE_TOGGLE_LIKE),
            )
            .build()
        if (localPlayIntent && !isForegroundStarted) {
            try {
                startForeground(NOTIFICATION_ID, notification)
                isForegroundStarted = true
                return
            } catch (error: IllegalStateException) {
                NativeLogger.warn("Core media foreground start failed: ${error.message}", "playback-service")
            }
        } else if (!localPlayIntent && isForegroundStarted) {
            stopForeground(STOP_FOREGROUND_DETACH)
            isForegroundStarted = false
        }
        notifications.notify(NOTIFICATION_ID, notification)
    }

    private fun loadCoreArtwork(key: Pair<String, String>) = serviceScope.launch(Dispatchers.IO) {
        val uri = Uri.parse(key.second)
        if (uri.scheme != "aonsoku-media" || uri.authority != "getCoverArt") return@launch
        val coverId = extractCoverArtId(key.second)?.takeIf { it.isNotBlank() } ?: return@launch
        try {
            // A Companion preview's cover loads with the device's own Companion
            // connection, never from the Subsonic server or the cover cache.
            val preview = if (CompanionPreviewIds.isPreviewId(coverId)) {
                AppServices.current()?.companionPreviewArtwork?.invoke(coverId) ?: return@launch
            } else {
                null
            }
            val path = if (preview == null) {
                (libraryService.resolveCoverImage(coverId) ?: libraryService.downloadCoverImage(coverId, "800")).file.path
            } else {
                null
            }
            fun decode(options: BitmapFactory.Options): Bitmap? =
                if (preview != null) BitmapFactory.decodeByteArray(preview, 0, preview.size, options)
                else BitmapFactory.decodeFile(path, options)
            val bounds = BitmapFactory.Options().apply { inJustDecodeBounds = true }
            decode(bounds)
            val options = BitmapFactory.Options().apply { inSampleSize = 1 }
            while (maxOf(bounds.outWidth, bounds.outHeight) / options.inSampleSize > 512) {
                options.inSampleSize *= 2
            }
            val bitmap = decode(options) ?: return@launch
            val data = java.io.ByteArrayOutputStream().use { output ->
                if (!bitmap.compress(Bitmap.CompressFormat.JPEG, 85, output)) return@launch
                output.toByteArray()
            }
            withContext(Dispatchers.Main.immediate) {
                if (key != coreArtworkKey || coreNowPlaying?.songId != key.first || !coreMediaVisible) return@withContext
                coreArtwork = bitmap
                coreArtworkData = data
                showCoreMedia(coreNowPlaying, coreLocalPlayIntent, coreMediaRemote)
            }
        } catch (cancelled: CancellationException) {
            throw cancelled
        } catch (error: Exception) {
            NativeLogger.warn("Core artwork failed: ${error.javaClass.simpleName}", "core-media")
        }
    }
    private fun showNotification() {
        if (coreMediaVisible) return
        val notification = buildNotification(showsPauseAction())
        if (!isForegroundStarted) {
            try {
                startForeground(NOTIFICATION_ID, notification)
                isForegroundStarted = true
            } catch (e: Exception) {
                NativeLogger.warn(
                    "startForeground failed, using fallback notification: ${e.message}",
                    "playback-service"
                )
                val manager = getSystemService(NotificationManager::class.java)
                try {
                    manager.notify(NOTIFICATION_ID, notification)
                } catch (_: Exception) {}
            }
        } else {
            val manager = getSystemService(NotificationManager::class.java)
            manager.notify(NOTIFICATION_ID, notification)
        }
    }

    fun updateNotification() {
        if (player != null) {
            showNotification()
        }
    }

    override fun onGetSession(controllerInfo: MediaSession.ControllerInfo): MediaSession? {
        return mediaSession
    }

    @OptIn(UnstableApi::class)
    override fun onUpdateNotification(session: MediaSession, startInForegroundRequired: Boolean) {
        if (coreMediaVisible) return
        val notification = buildNotification(showsPauseAction())
        if (startInForegroundRequired || !isForegroundStarted) {
            try {
                startForeground(NOTIFICATION_ID, notification)
                isForegroundStarted = true
            } catch (e: Exception) {
                NativeLogger.warn(
                    "startForeground failed in onUpdateNotification: ${e.message}",
                    "playback-service"
                )
                val manager = getSystemService(NotificationManager::class.java)
                try {
                    manager.notify(NOTIFICATION_ID, notification)
                } catch (_: Exception) {}
            }
        } else {
            val manager = getSystemService(NotificationManager::class.java)
            try {
                manager.notify(NOTIFICATION_ID, notification)
            } catch (_: Exception) {}
        }
    }

    override fun onBind(intent: Intent?): IBinder? {
        if (intent?.action == SERVICE_INTERFACE || intent?.action == "android.media.browse.MediaBrowserService") {
            return super.onBind(intent)
        }
        isBoundToActivity = true
        return binder
    }


    override fun onUnbind(intent: Intent?): Boolean {
        NativeLogger.info("PlaybackService onUnbind: intent=$intent", "playback-service")
        if (intent?.action != SERVICE_INTERFACE && intent?.action != "android.media.browse.MediaBrowserService") {
            isBoundToActivity = false
            if (!coreLocalPlayIntent && player?.isPlaying != true) {
                stopForeground(STOP_FOREGROUND_REMOVE)
                stopSelf()
            }
        }
        return super.onUnbind(intent)
    }

    override fun onTaskRemoved(rootIntent: Intent?) {
        NativeLogger.info("PlaybackService onTaskRemoved", "playback-service")
        if (!coreLocalPlayIntent && player?.isPlaying != true) {
            stopForeground(STOP_FOREGROUND_REMOVE)
            stopSelf()
            super.onTaskRemoved(rootIntent)
        } else {
            NativeLogger.info("PlaybackService onTaskRemoved: player is playing, keeping service alive", "playback-service")
        }
    }

    override fun onStartCommand(intent: Intent?, flags: Int, startId: Int): Int {
        if (coreMediaVisible) {
            val custom = when (intent?.action) {
                ACTION_TOGGLE_SHUFFLE -> "shuffle"
                ACTION_TOGGLE_LIKE -> "like"
                else -> null
            }
            if (custom != null) {
                emitStateEvent(AudioEvent.RemoteCommand(custom, null))
                return START_NOT_STICKY
            }
            val command = when (intent?.action) {
                ACTION_PLAY_PAUSE -> HostSystemMediaCommand.TogglePlayPause
                ACTION_SKIP_NEXT -> HostSystemMediaCommand.Next
                ACTION_SKIP_PREV -> HostSystemMediaCommand.Previous
                ACTION_STOP -> HostSystemMediaCommand.Stop
                else -> null
            }
            if (command != null) {
                dispatchCoreMedia(command)
                return START_NOT_STICKY
            }
        }
        when (intent?.action) {
            ACTION_PLAY_PAUSE -> {
                val currentPlayer = player ?: return START_STICKY
                // As the button showed it: Pause while waiting for audio too.
                if (showsPauseAction()) {
                    currentPlayer.pause()
                } else {
                    resume(currentPlayer)
                }
                updateNotification()
            }
            ACTION_SKIP_NEXT -> {
                emitRemoteCommand("next")
                updateNotification()
            }
            ACTION_SKIP_PREV -> {
                emitRemoteCommand("previous")
                updateNotification()
            }
            ACTION_TOGGLE_SHUFFLE -> emitRemoteCommand("shuffle")
            ACTION_TOGGLE_LIKE -> emitRemoteCommand("like")
            ACTION_STOP -> {
                player?.stop()
                player?.clearMediaItems()
                stopForeground(STOP_FOREGROUND_REMOVE)
                stopSelf()
            }
        }
        return super.onStartCommand(intent, flags, startId)
    }

    override fun onDestroy() {
        NativeLogger.info("PlaybackService destroyed", "playback-service")
        stopStateProgressUpdates()
        stateHandler.removeCallbacksAndMessages(null)
        cancelSleepTimer()
        unregisterSystemReceivers()
        AppServices.current()?.unregisterAudioService(this)
        serviceScope.cancel()
        currentMetadata = null
        mediaSession?.release()
        mediaSession = null
        player?.release()
        if (coreMediaVisible) coreSessionPlayer.release()
        player = null
        basePlayer = null
        super.onDestroy()
    }

    private fun extractCoverArtId(url: String): String? {
        return try {
            Uri.parse(url).getQueryParameter("id")
        } catch (_: Exception) {
            null
        }
    }
}
