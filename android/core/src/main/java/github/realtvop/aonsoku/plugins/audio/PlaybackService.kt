package github.realtvop.aonsoku.plugins.audio

import github.realtvop.aonsoku.plugins.data.FAVORITES_PLAYLIST_ID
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
import android.os.SystemClock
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
import androidx.media3.exoplayer.source.SilenceMediaSource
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
import github.realtvop.aonsoku.sdk.generated.LibrarySong
import github.realtvop.aonsoku.sdk.generated.PlaylistSongsQuery
import github.realtvop.aonsoku.sdk.generated.SongQuery
import github.realtvop.aonsoku.sdk.generated.SongQuerySort
import github.realtvop.aonsoku.plugins.R
import github.realtvop.aonsoku.plugins.preferences.PreferencesService
import github.realtvop.aonsoku.plugins.bridge.AuthenticationService
import github.realtvop.aonsoku.plugins.data.db.AonsokuDatabase
import github.realtvop.aonsoku.plugins.data.db.entity.SongEntity
import github.realtvop.aonsoku.plugins.data.image.ImageCacheManager
import github.realtvop.aonsoku.plugins.data.LibraryService
import kotlinx.coroutines.CancellationException
import kotlinx.coroutines.CoroutineScope
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.Job
import kotlinx.coroutines.SupervisorJob
import kotlinx.coroutines.async
import kotlinx.coroutines.awaitAll
import kotlinx.coroutines.coroutineScope
import kotlinx.coroutines.cancel
import kotlinx.coroutines.flow.MutableSharedFlow
import kotlinx.coroutines.flow.MutableStateFlow
import kotlinx.coroutines.flow.SharedFlow
import kotlinx.coroutines.flow.StateFlow
import kotlinx.coroutines.launch
import kotlinx.coroutines.sync.Mutex
import kotlinx.coroutines.sync.withLock
import kotlinx.coroutines.withContext
import org.json.JSONObject
import java.io.File
import java.util.concurrent.CountDownLatch
import java.util.concurrent.TimeUnit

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
    private var cachedArtworkBitmap: Bitmap? = null
    private var artworkLoadRevision = 0
    private var isBoundToActivity = false
    private var snapshotProgressOverride: SnapshotProgressOverride? = null
    private var remoteProjectionProgressOverride: SnapshotProgressOverride? = null

    val queueEngine = NativeQueueEngine()
    var isQueueEngineActive = false
    var savedRestoreTime: Double? = null
    var currentSongMetadata: MediaMetadata? = null
    private var localPlaybackMediaItem: MediaItem? = null
    var isRemotePlaybackProjectionActive = false
        private set
    private var remotePlaybackMetadata: MediaMetadata? = null
    private var remotePlaybackMediaItem: MediaItem? = null
    private var remotePlaybackIsPlaying = false
    private var remotePlaybackIsWaiting = false
    private var remotePlaybackPositionSeconds = 0.0
    private var remotePlaybackDurationSeconds = 0.0
    private var remotePlaybackSongId: String? = null
    private var remotePlaybackIsShuffleActive = false
    private var remotePlaybackRepeatMode = "off"
    private var remotePlaybackVolume: Double? = null
    private var remotePlaybackArtworkKey: String? = null
    private var remoteControlTargetDeviceId: String? = null
    private var remoteControlExpectedGeneration: Int? = null
    private var currentRequestId: String? = null
    private var currentRadioId: String? = null
    private var replayGainConfig = ReplayGainConfig()
    private var replayGainJob: kotlinx.coroutines.Job? = null
    private var lastPlaybackState = "idle"
    private var isBuffering = false
    private val stateHandler = Handler(Looper.getMainLooper())
    private val _playbackState = MutableStateFlow(AudioPlaybackSnapshot())
    private val _queueState = MutableStateFlow(AudioQueueSnapshot())
    private val _events = MutableSharedFlow<AudioEvent>(extraBufferCapacity = 128)

    override val playbackState: StateFlow<AudioPlaybackSnapshot> = _playbackState
    override val queueState: StateFlow<AudioQueueSnapshot> = _queueState
    override val events: SharedFlow<AudioEvent> = _events

    private val stateProgressRunnable = object : Runnable {
        override fun run() {
            if (player?.isPlaying == true || isRemotePlaybackProjectionActive) {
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
    private val handoffEpoch = java.util.concurrent.atomic.AtomicInteger(0)
    private var preparedHandoffBefore: Pair<PlaybackPersistState, Boolean>? = null
    private var sleepTimerHandler: Handler? = null
    private var sleepTimerEndTime: Long = 0L

    private val authenticationService by lazy {
        AuthenticationService.getInstance(applicationContext)
    }
    private val httpClient by lazy { authenticationService.httpClient }
    val scrobbleBuffer by lazy {
        NativeScrobbleBuffer(ScrobbleFileStore(this))
    }
    private val scrobbleSubmitter by lazy { NativeScrobbleSubmitter(httpClient) }

    var currentScrobbleSongId: String? = null
        private set
    var currentScrobbleSongDuration: Double = 0.0
        private set

    private var currentItemLiked: Boolean = false
        set(value) {
            field = value
            updateNotification()
            mediaSession?.setCustomLayout(getCustomLayoutButtons())
        }
    private var sleepTimerMode: String = "duration"
    var isTransitioning = false

    private val CUSTOM_COMMAND_TOGGLE_SHUFFLE by lazy {
        SessionCommand(ACTION_TOGGLE_SHUFFLE, Bundle.EMPTY)
    }
    private val CUSTOM_COMMAND_TOGGLE_LIKE by lazy {
        SessionCommand(ACTION_TOGGLE_LIKE, Bundle.EMPTY)
    }

    private fun getCustomLayoutButtons(): List<CommandButton> {
        // Referenced directly: resource shrinking keeps only what code refers to.
        val shuffleIcon = if (effectiveShuffleActive()) R.drawable.ic_shuffle_on else R.drawable.ic_shuffle
        val likeIcon = if (currentItemLiked) R.drawable.ic_favorite else R.drawable.ic_favorite_border

        val shuffleButton = CommandButton.Builder()
            .setSessionCommand(CUSTOM_COMMAND_TOGGLE_SHUFFLE)
            .setDisplayName("Shuffle")
            .setIconResId(shuffleIcon)
            .build()

        val likeButton = CommandButton.Builder()
            .setSessionCommand(CUSTOM_COMMAND_TOGGLE_LIKE)
            .setDisplayName("Like")
            .setIconResId(likeIcon)
            .build()

        return listOf(shuffleButton, likeButton)
    }

    private fun effectiveShuffleActive(): Boolean =
        if (isRemotePlaybackProjectionActive) {
            remotePlaybackIsShuffleActive
        } else {
            queueEngine.isShuffleActive
        }

    private val remoteCommandMutex = Mutex()
    private val serviceScope = CoroutineScope(SupervisorJob() + Dispatchers.Main)
    private val preferencesService by lazy {
        PreferencesService.getInstance(applicationContext)
    }
    lateinit var persistence: PlaybackStatePersistence

    /** The audio kept for offline playback; shared with the downloads of the app. */
    private val audioCache by lazy { AudioCacheService.getInstance(applicationContext) }

    interface Listener {
        fun onRemoteCommand(command: String, position: Double?)
        fun onRemoteControlCommand(command: JSONObject, targetDeviceId: String?, expectedGeneration: Int?)
        fun onQueueStateChanged(currentIndex: Int, songId: String, reason: String, isInUserQueue: Boolean)
        fun onQueueContentsChanged(reason: String)
        fun onPlaybackStateChanged(state: String)
        fun onEnded(reason: String)
        fun onSleepTimerFired(reason: String)
        fun onError(code: String, message: String)
    }

    private val listeners = mutableListOf<Listener>()

    fun addListener(listener: Listener) {
        if (!listeners.contains(listener)) {
            listeners.add(listener)
        }
    }

    fun removeListener(listener: Listener) {
        listeners.remove(listener)
    }

    private fun emitRemoteCommand(command: String, position: Double? = null) {
        emitStateEvent(AudioEvent.RemoteCommand(command, position))
        buildRemoteControlCommand(command, position)?.let { remoteCommand ->
            emitStateEvent(
                AudioEvent.RemoteControlCommand(
                    remoteCommand.toString(),
                    remoteControlTargetDeviceId,
                    remoteControlExpectedGeneration,
                ),
            )
            sendRemoteControlCommand(remoteCommand)
            listeners.forEach {
                it.onRemoteControlCommand(
                    remoteCommand,
                    remoteControlTargetDeviceId,
                    remoteControlExpectedGeneration,
                )
            }
            return
        }
        listeners.forEach { it.onRemoteCommand(command, position) }
    }

    private fun sendRemoteControlCommand(command: JSONObject) {
        val targetDeviceId = remoteControlTargetDeviceId
        val sent = targetDeviceId != null &&
            AppServices.current()?.coordinationService()?.sendCommand(
                targetDeviceId,
                remoteControlExpectedGeneration,
                command,
            ) == true
        if (!sent) {
            NativeLogger.warn(
                "Remote control command was not sent: ${command.optString("type")}",
                "playback-service",
            )
        }
    }

    private fun publishCoordinationSnapshot() {
        AppServices.current()?.coordinationService()?.publishNativePlaybackSnapshot()
    }

    private fun emitRemotePlayPauseCommand() {
        emitRemoteCommand(if (remotePlaybackIsPlaying) "pause" else "play")
    }

    private fun buildRemoteControlCommand(command: String, position: Double?): JSONObject? {
        if (!isRemotePlaybackProjectionActive) return null

        return when (command) {
            "play" -> JSONObject().put("type", "play")
            "pause" -> JSONObject().put("type", "pause")
            "togglePlayPause" -> JSONObject().put("type", "toggle_play_pause")
            "next" -> JSONObject().put("type", "next")
            "previous" -> JSONObject().put("type", "previous")
            "seek" -> {
                val seconds = position ?: return null
                JSONObject()
                    .put("type", "seek")
                    .put("seconds", seconds.coerceAtLeast(0.0))
            }
            "shuffle" -> JSONObject()
                .put("type", "set_shuffle")
                .put("enabled", !remotePlaybackIsShuffleActive)
            "like" -> JSONObject().put("type", "toggle_like")
            else -> null
        }
    }

    private fun emitQueueStateChanged(currentIndex: Int, songId: String, reason: String, isInUserQueue: Boolean) {
        publishQueueSnapshot()
        emitStateEvent(AudioEvent.QueueStateChanged(currentQueueSnapshot(), reason))
        listeners.forEach { it.onQueueStateChanged(currentIndex, songId, reason, isInUserQueue) }
        publishCoordinationSnapshot()
    }

    private fun emitQueueContentsChanged(reason: String) {
        publishQueueSnapshot()
        emitStateEvent(AudioEvent.QueueContentsChanged(currentQueueSnapshot(), reason))
        listeners.forEach { it.onQueueContentsChanged(reason) }
        publishCoordinationSnapshot()
    }

    private fun emitPlaybackState(state: String) {
        lastPlaybackState = state
        isBuffering = state == "loading"
        publishPlaybackSnapshot()
        emitStateEvent(AudioEvent.PlaybackStateChanged(currentPlaybackSnapshot()))
        listeners.forEach { it.onPlaybackStateChanged(state) }
        publishCoordinationSnapshot()
    }

    fun snapshotProgressSeconds(songId: String?, fallback: Double): Double {
        val override = snapshotProgressOverride ?: return fallback
        if (override.songId != null && override.songId != songId) {
            return fallback
        }
        val ageMs = SystemClock.elapsedRealtime() - override.createdAtMs
        if (fallback <= 0.25 || ageMs >= 2_000L) {
            snapshotProgressOverride = null
        }
        return override.seconds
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
        if (isRemotePlaybackProjectionActive) return remotePlaybackIsPlaying
        val current = player ?: return false
        return !Util.shouldShowPlayButton(current)
    }

    private fun forceSnapshotProgress(songId: String?, seconds: Double) {
        snapshotProgressOverride = SnapshotProgressOverride(
            songId,
            seconds.coerceAtLeast(0.0),
            SystemClock.elapsedRealtime(),
        )
    }

    private fun remoteProjectionProgressSeconds(songId: String?, fallback: Double): Double {
        val override = remoteProjectionProgressOverride ?: return fallback
        if (override.songId != null && override.songId != songId) {
            return fallback
        }
        val ageMs = SystemClock.elapsedRealtime() - override.createdAtMs
        if (fallback <= 0.25 || ageMs >= 2_000L) {
            remoteProjectionProgressOverride = null
        }
        return override.seconds
    }

    private fun forceRemoteProjectionProgress(songId: String?, seconds: Double) {
        remoteProjectionProgressOverride = SnapshotProgressOverride(
            songId,
            seconds.coerceAtLeast(0.0),
            SystemClock.elapsedRealtime(),
        )
    }

    private fun emitEnded(reason: String) {
        publishPlaybackSnapshot()
        emitStateEvent(AudioEvent.Ended(reason, currentPlaybackSnapshot()))
        listeners.forEach { it.onEnded(reason) }
    }

    private fun emitSleepTimerFired(reason: String) {
        emitStateEvent(AudioEvent.SleepTimerFired(reason, currentPlaybackSnapshot()))
        listeners.forEach { it.onSleepTimerFired(reason) }
    }

    private fun emitError(code: String, message: String) {
        emitStateEvent(AudioEvent.Error(code, message, currentPlaybackSnapshot()))
        listeners.forEach { it.onError(code, message) }
    }

    fun handleScrobbleSongEnded() {
        val entry = scrobbleBuffer.stopTracking()
        if (entry != null) {
            val credentials = authenticationService.getCredentials()
            if (credentials != null) {
                scrobbleSubmitter.submitIfEligible(entry, currentScrobbleSongDuration, credentials, scrobbleBuffer)
            }
        }
        currentScrobbleSongId = null
    }

    fun handleScrobbleSongStarted(songId: String, duration: Double) {
        currentScrobbleSongId = songId
        currentScrobbleSongDuration = duration
        scrobbleBuffer.startTracking(songId, duration)
        val credentials = authenticationService.getCredentials()
        if (credentials != null) {
            serviceScope.launch {
                scrobbleSubmitter.sendNowPlaying(songId, credentials)
            }
        }
    }

    fun submitPendingScrobbles() {
        val credentials = authenticationService.getCredentials()
        if (credentials != null) {
            CoroutineScope(Dispatchers.IO).launch {
                scrobbleSubmitter.submitPending(scrobbleBuffer, credentials)
            }
        }
    }

    /** Ends account-owned playback before credentials can change. */
    suspend fun clearAccountPlayback() {
        showCoreMedia(null, false)
        execute(AudioCommand.ClearPlayback)
        scrobbleSubmitter.invalidate()
        scrobbleBuffer.clear()
    }

    inner class LocalBinder : Binder() {
        fun getService(): PlaybackService = this@PlaybackService
        fun getAudioService(): AudioService = this@PlaybackService
    }

    private val binder = LocalBinder()

    fun getPlayer(): Player? = player
    fun getSession(): MediaSession? = mediaSession

    override fun setRequestId(requestId: String?) {
        currentRequestId = requestId
        publishPlaybackSnapshot()
    }

    override fun getFullState(): JSONObject? = runOnMainBlocking {
        getFullStateOnMain()
    }

    override fun pauseAndGetFullState(): JSONObject? = runOnMainBlocking {
        player?.pause()
        if (::persistence.isInitialized) persistence.flushNow()
        getFullStateOnMain()
    }

    override fun executeRemoteControlCommand(command: JSONObject): Boolean {
        val type = command.optString("type", "")
        if (!RemoteControlCommands.isSupported(type)) return false

        val audioCommand = when (type) {
            "play_song" -> command.optString("song_id", "")
                .takeIf(String::isNotEmpty)
                ?.let(AudioCommand::PlaySongById)
            "play_album" -> command.optString("album_id", "")
                .takeIf(String::isNotEmpty)
                ?.let {
                    AudioCommand.PlayAlbumById(
                        it,
                        command.optInt("index", 0),
                        command.optBoolean("shuffle", false),
                    )
                }
            "play_playlist" -> command.optString("playlist_id", "")
                .takeIf(String::isNotEmpty)
                ?.let {
                    AudioCommand.PlayPlaylistById(
                        it,
                        command.optInt("index", 0),
                        command.optBoolean("shuffle", false),
                    )
                }
            "play_at_index" -> command.optStringArray("song_ids")
                .takeIf { it.isNotEmpty() }
                ?.let { AudioCommand.PlaySongsById(it, command.optInt("index", 0)) }
            "add_to_queue_next", "add_to_queue_last" -> command
                .optStringArray("song_ids")
                .takeIf { it.isNotEmpty() }
                ?.let {
                    AudioCommand.AddSongsById(
                        it,
                        if (type == "add_to_queue_next") "next" else "last",
                    )
                }
            "play" -> AudioCommand.Play
            "pause" -> AudioCommand.Pause
            "toggle_play_pause" -> AudioCommand.TogglePlayPause
            "previous" -> AudioCommand.Previous
            "next" -> AudioCommand.Next
            "seek" -> command.optDouble("seconds", Double.NaN)
                .takeUnless { it.isNaN() }
                ?.let(AudioCommand::Seek)
            "set_shuffle" -> AudioCommand.SetShuffle(command.optBoolean("enabled", false))
            "set_repeat" -> AudioCommand.SetRepeat(command.optString("mode", "off"))
            "set_volume" -> command.optDouble("volume", Double.NaN)
                .takeUnless { it.isNaN() }
                ?.let(AudioCommand::SetVolume)
            "clear_queue" -> AudioCommand.ClearUserQueue
            "remove_from_queue" -> AudioCommand.RemoveSongsById(
                command.optStringArray("song_ids"),
            )
            "reorder_queue" -> AudioCommand.ReorderContextQueue(
                command.optInt("from", -1),
                command.optInt("to", -1),
            )
            else -> null
        }

        if (audioCommand != null) {
            serviceScope.launch {
                when (val result = remoteCommandMutex.withLock { execute(audioCommand) }) {
                    AudioCommandResult.Success -> Unit
                    is AudioCommandResult.Failure -> NativeLogger.warn(
                        "Remote audio command failed: ${result.code}: ${result.message}",
                        "playback-service",
                    )
                }
            }
        }
        if (type == "toggle_like") {
            // The app layer owns starring (server call, local library, and the
            // liked state shown here), exactly as for the notification action.
            stateHandler.post {
                emitStateEvent(AudioEvent.RemoteCommand("like", null))
                listeners.forEach { it.onRemoteCommand("like", null) }
            }
        }
        return true
    }

    override fun applyRemotePlaybackSnapshot(snapshot: AudioRemotePlaybackSnapshot) {
        serviceScope.launch(Dispatchers.IO) {
            val songId = snapshot.songId.orEmpty()
            val song = songId.takeIf(String::isNotEmpty)?.let { loadRemotePlaybackSong(it) }
            val duration = snapshot.durationSeconds
            val metadata = song?.toRemotePlaybackMetadata()
                ?: MediaMetadata.Builder()
                    .setTitle(songId.ifEmpty { "Remote playback" })
                    .setArtist(snapshot.sourceName.orEmpty())
                    .setDurationMs((duration.coerceAtLeast(0.0) * 1000).toLong())
                    .build()
            val artworkUrl = song?.remotePlaybackArtworkUrl()
            val coverArtId = song?.remotePlaybackCoverArtId()
            withContext(Dispatchers.Main.immediate) {
                updateRemotePlaybackProjection(
                    metadata,
                    snapshot.isPlaying,
                    snapshot.progressSeconds,
                    duration,
                    snapshot.isShuffleActive,
                    snapshot.repeatMode,
                    snapshot.volume,
                    artworkUrl,
                    coverArtId,
                    songId,
                    snapshot.targetDeviceId,
                    snapshot.expectedGeneration,
                    isWaiting = snapshot.isPlaying && snapshot.isWaiting,
                )
            }
        }
    }

    override fun prepareHandoff(
        snapshot: JSONObject,
        autoplay: Boolean,
        completion: (Boolean) -> Unit,
    ) {
        serviceScope.launch {
            val result = execute(AudioCommand.PrepareHandoff(snapshot, autoplay))
            withContext(Dispatchers.Main.immediate) {
                completion(result is AudioCommandResult.Success)
            }
        }
    }

    override fun rollbackHandoff() {
        serviceScope.launch {
            execute(AudioCommand.RollbackHandoff)
        }
    }

    private fun getFullStateOnMain(): JSONObject {
        val currentPlayer = player
        val currentTime = snapshotProgressSeconds(
            queueEngine.currentSong?.id,
            currentPlayer?.currentPosition?.div(1000.0) ?: 0.0,
        )
        val duration = if (currentPlayer != null && currentPlayer.duration != C.TIME_UNSET) {
            currentPlayer.duration / 1000.0
        } else {
            0.0
        }
        // The intent, as this device's own controls show it: ExoPlayer's
        // isPlaying is false while it waits for audio it means to play. A
        // device controlling this one would otherwise show Play, and its
        // toggle would pause this one instead of starting it.
        // While a controlled device is projected, the player reports it.
        val waitingForAudio = if (isRemotePlaybackProjectionActive) {
            remotePlaybackIsWaiting
        } else {
            isWaitingForAudio()
        }
        val meansToPlay = currentPlayer?.isPlaying == true ||
            (waitingForAudio && currentPlayer?.playWhenReady == true)
        // Meant to play but waiting for audio: a device controlling this one
        // stops its clock meanwhile.
        val isWaiting = meansToPlay && currentPlayer?.isPlaying != true
        return queueEngine.getFullState(currentTime, duration, meansToPlay)
            .put("isWaiting", isWaiting)
    }

    /** Waiting for audio, as the playback snapshot reports it to the app. */
    private fun isWaitingForAudio(): Boolean =
        isBuffering || lastPlaybackState == "loading"

    private fun <T> runOnMainBlocking(block: () -> T): T? {
        if (Looper.myLooper() == Looper.getMainLooper()) return block()
        var result: T? = null
        val latch = CountDownLatch(1)
        stateHandler.post {
            try {
                result = block()
            } finally {
                latch.countDown()
            }
        }
        latch.await(500, TimeUnit.MILLISECONDS)
        return result
    }

    private suspend fun loadRemotePlaybackSong(songId: String): SongEntity? =
        localPlaybackSongs(listOf(songId)).firstOrNull() ?: fetchRemotePlaybackSong(songId)

    private suspend fun fetchRemotePlaybackSong(songId: String): SongEntity? {
        val credentials = authenticationService.getCredentials() ?: return null
        return try {
            val response = authenticationService.request(
                credentials = credentials,
                path = "getSong.view",
                extraQuery = mapOf("id" to songId),
            )
            val song = parseRemotePlaybackSong(response.data.optJSONObject("song"))
                ?: return null
            if (authenticationService.getCredentials() != credentials) return null
            libraryService.upsertSong(song)
            song
        } catch (error: CancellationException) {
            throw error
        } catch (error: Exception) {
            NativeLogger.warn(
                "Failed to fetch remote playback song metadata: ${error.message}",
                "playback-service",
            )
            null
        }
    }

    private fun SongEntity.toRemotePlaybackMetadata(): MediaMetadata {
        val builder = MediaMetadata.Builder()
            .setTitle(title)
            .setArtist(artist)
            .setAlbumTitle(album)
        if (duration > 0) builder.setDurationMs(duration * 1000L)
        remotePlaybackArtworkUrl()?.let { builder.setArtworkUri(Uri.parse(it)) }
        return builder.build()
    }

    private fun SongEntity.remotePlaybackCoverArtId(): String? = coverArt ?: albumId

    private fun SongEntity.remotePlaybackArtworkUrl(): String? {
        val coverArtId = remotePlaybackCoverArtId() ?: return null
        return NativeSourceResolver(this@PlaybackService)
            .resolveCoverArtUrl(coverArtId, 800)
    }

    private fun parseRemotePlaybackSong(item: JSONObject?): SongEntity? {
        if (item == null) return null
        val id = item.optNullableString("id") ?: return null
        val title = item.optNullableString("title") ?: return null
        return SongEntity(
            id = id,
            parent = item.optNullableString("parent"),
            title = title,
            album = item.optNullableString("album"),
            artist = item.optNullableString("artist"),
            track = if (item.has("track")) item.optInt("track") else null,
            year = if (item.has("year")) item.optInt("year") else null,
            genre = item.optNullableString("genre"),
            coverArt = item.optNullableString("coverArt"),
            size = if (item.has("size")) item.optLong("size") else null,
            contentType = item.optNullableString("contentType"),
            suffix = item.optNullableString("suffix"),
            duration = item.optInt("duration", 0),
            bitRate = if (item.has("bitRate")) item.optInt("bitRate") else null,
            path = item.optNullableString("path"),
            playCount = if (item.has("playCount")) item.optInt("playCount") else null,
            discNumber = if (item.has("discNumber")) item.optInt("discNumber") else null,
            created = item.optNullableString("created"),
            albumId = item.optNullableString("albumId"),
            artistId = item.optNullableString("artistId"),
            played = item.optNullableString("played"),
            starred = item.optNullableString("starred"),
            bpm = if (item.has("bpm")) item.optInt("bpm") else null,
            comment = item.optNullableString("comment"),
            sortName = item.optNullableString("sortName"),
            mediaType = item.optNullableString("type"),
            musicBrainzId = item.optNullableString("musicBrainzId"),
            genresJson = item.optJSONArray("genres")?.toString(),
            replayGainJson = item.optJSONObject("replayGain")?.toString(),
        )
    }

    private fun JSONObject.optNullableString(name: String): String? =
        if (has(name) && !isNull(name)) optString(name).takeIf { it.isNotBlank() } else null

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

    override fun setReplayGain(config: ReplayGainConfig) {
        stateHandler.post {
            replayGainConfig = config
            applyReplayGain(queueEngine.currentSong?.id)
        }
    }

    /**
     * Applies ReplayGain as player volume. ExoPlayer cannot amplify, so gains
     * above 0 dB are capped at unity; the default gain is applied at once and
     * refined when the song's metadata has been read.
     */
    private fun applyReplayGain(songId: String?) {
        replayGainJob?.cancel()
        val config = replayGainConfig
        if (!config.enabled || songId == null || currentRadioId != null) {
            basePlayer?.volume = 1f
            return
        }
        basePlayer?.volume = ReplayGainCalculator.volume(null, config)
        replayGainJob = serviceScope.launch {
            val metadata = try {
                withContext(Dispatchers.IO) { localPlaybackSongs(listOf(songId)).firstOrNull()?.replayGainJson }
            } catch (error: CancellationException) {
                throw error
            } catch (_: Exception) {
                null
            }
            if (queueEngine.currentSong?.id == songId && currentRadioId == null) {
                basePlayer?.volume = ReplayGainCalculator.volume(metadata, config)
            }
        }
    }

    private fun playRadio(command: AudioCommand.PlayRadio): AudioCommandResult {
        val currentPlayer = player
            ?: return AudioCommandResult.Failure("not_ready", "Playback service is not ready")
        handleScrobbleSongEnded()
        clearQueueState()
        currentRadioId = command.radioId
        replayGainJob?.cancel()
        basePlayer?.volume = 1f
        val metadata = MediaMetadata.Builder()
            .setTitle(command.name)
            .setArtist(command.subtitle)
            .build()
        currentSongMetadata = metadata
        val mediaItem = MediaItem.Builder()
            .setUri(Uri.parse(command.streamUrl))
            .setMediaMetadata(metadata)
            .build()
        localPlaybackMediaItem = mediaItem
        cachedArtworkBitmap = null
        isTransitioning = true
        currentPlayer.stop()
        currentPlayer.clearMediaItems()
        currentPlayer.setMediaItem(mediaItem)
        currentPlayer.prepare()
        emitQueueContentsChanged("set-list")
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
        handleScrobbleSongEnded()
        clearQueueState()
        currentRadioId = null
        localPlaybackMediaItem = null
        replayGainJob?.cancel()
        basePlayer?.volume = 1f
        emitQueueContentsChanged("set-list")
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
                        savedRestoreTime = null
                        queueEngine.clearRestoredFlag()
                        requestAudioFocus()
                        currentPlayer?.let(::resume)
                    }
                    AudioCommand.Pause -> {
                        currentPlayer?.pause()
                        persistence.flushNow()
                    }
                    AudioCommand.TogglePlayPause -> {
                        if (currentPlayer?.playWhenReady == true) {
                            currentPlayer.pause()
                            persistence.flushNow()
                        } else {
                            savedRestoreTime = null
                            queueEngine.clearRestoredFlag()
                            requestAudioFocus()
                            currentPlayer?.let(::resume)
                        }
                    }
                    AudioCommand.Stop -> {
                        currentPlayer?.pause()
                        currentPlayer?.seekTo(0)
                        emitPlaybackState("stopped")
                    }
                    AudioCommand.Next -> {
                        if (isRemotePlaybackProjectionActive) emitRemoteCommand("next")
                        else if (isQueueEngineActive) queueEngine.skipToNext()
                        else emitRemoteCommand("next")
                    }
                    AudioCommand.Previous -> {
                        if (isRemotePlaybackProjectionActive) emitRemoteCommand("previous")
                        else if (isQueueEngineActive) {
                            queueEngine.skipToPrevious((currentPlayer?.currentPosition ?: 0L) / 1000.0)
                        } else emitRemoteCommand("previous")
                    }
                    is AudioCommand.Seek -> {
                        val position = command.positionSeconds.coerceAtLeast(0.0)
                        if (isRemotePlaybackProjectionActive) emitRemoteCommand("seek", position)
                        else {
                            currentPlayer?.seekTo((position * 1000).toLong())
                            persistence.updateProgress(position)
                            persistence.flushNow()
                        }
                    }
                    is AudioCommand.SetVolume -> setSystemVolumeValue(command.value)
                    is AudioCommand.SetShuffle -> setShuffle(command.enabled)
                    is AudioCommand.SetRepeat -> setRepeatMode(command.mode)
                    is AudioCommand.SetSleepTimer -> setSleepTimer(command.seconds, command.mode)
                    AudioCommand.CancelSleepTimer -> cancelSleepTimer()
                    is AudioCommand.PlaySongById -> return@withContext playSongById(command.songId)
                    is AudioCommand.PlayAlbumById -> return@withContext playAlbumById(
                        command.albumId,
                        command.index,
                        command.shuffle,
                    )
                    is AudioCommand.PlayPlaylistById -> return@withContext playPlaylistById(
                        command.playlistId,
                        command.index,
                        command.shuffle,
                    )
                    is AudioCommand.PlaySongsById -> return@withContext playSongIdsById(
                        command.songIds,
                        command.index,
                    )
                    is AudioCommand.AddSongsById -> return@withContext addSongIdsToQueue(
                        command.songIds,
                        command.position,
                    )
                    is AudioCommand.SetContextQueue -> {
                        command.repeatMode?.let { setRepeatMode(it) }
                        isQueueEngineActive = true
                        setContextQueue(
                            command.songs,
                            command.currentIndex,
                            command.autoplay,
                            command.startTime,
                            command.sourceId,
                            command.sourceName,
                        )
                    }
                    is AudioCommand.UpdateContextQueue -> updateContextQueue(
                        command.songs,
                        command.currentIndex,
                    )
                    is AudioCommand.ReorderContextQueue -> reorderContextQueue(
                        command.fromIndex,
                        command.toIndex,
                    )
                    is AudioCommand.AddToUserQueue -> addToUserQueue(
                        command.songs,
                        command.position,
                    )
                    is AudioCommand.RemoveFromUserQueue -> removeFromUserQueue(command.indices)
                    is AudioCommand.RemoveSongsById -> removeFromUserQueue(
                        queueEngine.userQueue.mapIndexedNotNull { index, song ->
                            index.takeIf { song.id in command.songIds }
                        },
                    )
                    AudioCommand.ClearUserQueue -> clearUserQueue()
                    is AudioCommand.PlayAtIndex -> playAtIndex(command.index, command.startTime)
                    is AudioCommand.PlayUserQueueAt -> {
                        queueEngine.playUserQueueAt(command.index)
                        persistence.markStateDirty()
                    }
                    is AudioCommand.ReorderUserQueue -> {
                        queueEngine.reorderUserQueue(command.fromIndex, command.toIndex)
                        persistence.markStateDirty()
                    }
                    is AudioCommand.MarkAsShuffled -> markAsShuffled(command.originalSongs)
                    is AudioCommand.PrepareHandoff -> return@withContext prepareHandoff(
                        command.snapshot,
                        command.autoplay,
                    )
                    AudioCommand.RollbackHandoff -> {
                        applyRollbackHandoff()
                        return@withContext AudioCommandResult.Success
                    }
                    is AudioCommand.PlayRadio -> return@withContext playRadio(command)
                    AudioCommand.ClearPlayback -> clearPlayback()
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
            requestId = currentRequestId,
            songId = queueEngine.currentSong?.id ?: remotePlaybackSongId,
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

    private fun currentQueueSnapshot(): AudioQueueSnapshot = AudioQueueSnapshot(
        contextSongs = queueEngine.contextSongs,
        currentIndex = queueEngine.currentIndex,
        sourceId = queueEngine.sourceId,
        sourceName = queueEngine.sourceName,
        userQueue = queueEngine.userQueue,
        isInUserQueue = queueEngine.isInUserQueue,
        playedUserQueueHistory = queueEngine.playedUserQueueHistory,
        isShuffleActive = queueEngine.isShuffleActive,
        repeatMode = queueEngine.loopState.value,
        currentSong = queueEngine.currentSong,
    )

    private fun publishPlaybackSnapshot() {
        val snapshot = currentPlaybackSnapshot()
        _playbackState.value = snapshot
    }

    private fun publishQueueSnapshot() {
        _queueState.value = currentQueueSnapshot()
    }

    private fun emitStateEvent(event: AudioEvent) {
        _events.tryEmit(event)
    }

    private suspend fun playSongById(songId: String): AudioCommandResult {
        val song = localPlaybackSongs(listOf(songId)).firstOrNull()
            ?: return AudioCommandResult.Failure("not_found", "Song not found: $songId")
        return playQueueSongsAtIndex(listOf(song.toQueueSong()), 0, false, null, null)
    }

    private suspend fun playAlbumById(
        albumId: String,
        index: Int,
        shuffle: Boolean,
    ): AudioCommandResult {
        val core = AppServices.current()?.currentCoreBridge()?.client?.library
        val songs = if (core != null) {
            corePlaybackPages { offset ->
                core.querySongs(SongQuery(albumId = albumId, sort = SongQuerySort.AlbumOrder, limit = PLAYBACK_LIBRARY_PAGE, offset = offset))
            }
        } else {
            libraryService.getAlbum(albumId)?.second.orEmpty()
        }.map { it.toQueueSong() }
        if (songs.isEmpty()) {
            return AudioCommandResult.Failure("not_found", "Album has no local songs: $albumId")
        }
        return playQueueSongsAtIndex(
            songs,
            index,
            shuffle,
            QueueSourceId("album", albumId),
            songs.firstOrNull()?.album,
        )
    }

    private suspend fun playPlaylistById(
        playlistId: String,
        index: Int,
        shuffle: Boolean,
    ): AudioCommandResult {
        val core = AppServices.current()?.currentCoreBridge()?.client?.library
        val songs = if (core != null) {
            corePlaybackPages { offset ->
                core.queryPlaylistSongs(PlaylistSongsQuery(id = playlistId, limit = PLAYBACK_LIBRARY_PAGE, offset = offset))
            }.map { it.toQueueSong() }
        } else if (playlistId == FAVORITES_PLAYLIST_ID) {
            libraryService.favoriteSongs().map { it.toQueueSong() }
        } else {
            val detail = libraryService.getPlaylist(playlistId)
                ?: return AudioCommandResult.Failure("not_found", "Playlist not found: $playlistId")
            resolveQueueSongs(parsePlaylistEntrySongIds(detail.entriesJson))
        }
        if (playlistId == FAVORITES_PLAYLIST_ID && songs.isNotEmpty()) {
            return playQueueSongsAtIndex(songs, index, shuffle, null, null)
        }
        if (songs.isEmpty()) {
            return AudioCommandResult.Failure(
                "not_found",
                "Playlist has no local songs: $playlistId",
            )
        }
        return playQueueSongsAtIndex(
            songs,
            index,
            shuffle,
            QueueSourceId("playlist", playlistId),
            null,
        )
    }

    private suspend fun playSongIdsById(
        ids: List<String>,
        index: Int,
    ): AudioCommandResult {
        val songs = resolveQueueSongs(ids, fetchMissing = true)
        if (songs.isEmpty()) return AudioCommandResult.Failure("not_found", "Songs not found")
        val requested = ids.getOrNull(index)
        val resolvedIndex = songs.indexOfFirst { it.id == requested }.takeIf { it >= 0 } ?: index
        return playQueueSongsAtIndex(songs, resolvedIndex, false, null, null)
    }

    private suspend fun addSongIdsToQueue(
        ids: List<String>,
        position: String,
    ): AudioCommandResult {
        val songs = resolveQueueSongs(ids)
        if (songs.isEmpty()) return AudioCommandResult.Failure("not_found", "Songs not found")
        addToUserQueue(songs, position)
        return AudioCommandResult.Success
    }

    private suspend fun localPlaybackSongs(ids: List<String>): List<SongEntity> {
        val core = AppServices.current()?.currentCoreBridge()?.client?.library
            ?: return libraryService.getSongsByIds(ids)
        return ids.distinct().chunked(PLAYBACK_LIBRARY_PAGE.toInt()).flatMap { chunk ->
            core.querySongs(SongQuery(ids = chunk)).map { it.toPlaybackMetadata() }
        }
    }

    private suspend fun corePlaybackPages(load: suspend (Long) -> List<LibrarySong>): List<SongEntity> = buildList {
        do {
            val page = load(size.toLong())
            addAll(page.map { it.toPlaybackMetadata() })
        } while (page.size.toLong() == PLAYBACK_LIBRARY_PAGE)
    }

    private fun LibrarySong.toPlaybackMetadata() = SongEntity(
        id = id, title = title, artist = artist, artistId = artistId, album = album,
        albumId = albumId, duration = duration.toInt(), coverArt = coverArt, replayGainJson = replayGainJson,
    )

    private suspend fun resolveQueueSongs(
        ids: List<String>,
        fetchMissing: Boolean = false,
    ): List<QueueSong> {
        val byId = localPlaybackSongs(ids).associateBy { it.id }.toMutableMap()
        if (fetchMissing) {
            val missing = ids.distinct().filterNot(byId::containsKey)
            for (chunk in missing.chunked(8)) {
                val fetched = coroutineScope {
                    chunk.map { id -> async { fetchRemotePlaybackSong(id) } }.awaitAll()
                }
                for (song in fetched.filterNotNull()) byId[song.id] = song
            }
        }
        return ids.mapNotNull { byId[it]?.toQueueSong() }
    }

    private fun playQueueSongsAtIndex(
        songs: List<QueueSong>,
        index: Int,
        shuffle: Boolean,
        sourceId: QueueSourceId?,
        sourceName: String?,
    ): AudioCommandResult {
        if (songs.isEmpty()) return AudioCommandResult.Failure("not_found", "No songs to play")
        val clampedIndex = index.coerceIn(0, songs.size - 1)
        isQueueEngineActive = true
        setContextQueue(
            songs,
            clampedIndex,
            autoplay = true,
            startTime = null,
            sourceId = sourceId,
            sourceName = sourceName,
        )
        if (shuffle) setShuffle(true)
        return AudioCommandResult.Success
    }

    private suspend fun prepareHandoff(
        snapshot: JSONObject,
        autoplay: Boolean,
    ): AudioCommandResult {
        val epoch = handoffEpoch.incrementAndGet()
        return try {
            val songId = snapshot.optString("songId", "")
            if (songId.isEmpty()) {
                return AudioCommandResult.Failure("invalid_handoff", "Handoff has no songId")
            }
            val ids = snapshot.optStringArray("contextQueue") +
                snapshot.optStringArray("userQueue") +
                snapshot.optStringArray("restorePrevious") + listOf(songId)
            val state = handoffPlaybackState(snapshot, resolveQueueSongs(ids.distinct()))
            if (epoch != handoffEpoch.get()) {
                return AudioCommandResult.Failure("cancelled", "Handoff was superseded")
            }
            if (!autoplay && preparedHandoffBefore == null) {
                preparedHandoffBefore = Pair(
                    PlaybackPersistState.from(
                        queueEngine,
                        player?.currentPosition?.div(1000.0) ?: 0.0,
                    ),
                    player?.isPlaying ?: false,
                )
            }
            restoreHandoffState(state, autoplay)
            val volume = snapshot.optDouble("volume", Double.NaN)
            if (autoplay && !volume.isNaN()) setSystemVolumeValue(volume)
            if (autoplay) preparedHandoffBefore = null
            AudioCommandResult.Success
        } catch (error: Throwable) {
            NativeLogger.warn(
                "Failed to apply native handoff snapshot: ${error.message}",
                "playback-service",
            )
            AudioCommandResult.Failure(
                "handoff_failed",
                error.message ?: "Failed to apply handoff",
            )
        }
    }

    private fun applyRollbackHandoff() {
        handoffEpoch.incrementAndGet()
        val before = preparedHandoffBefore ?: return
        preparedHandoffBefore = null
        if (before.first.contextSongs.isNotEmpty() || before.first.userQueue.isNotEmpty()) {
            restoreHandoffState(before.first, before.second)
        } else {
            player?.stop()
            player?.clearMediaItems()
            clearQueueState()
            emitPlaybackState("idle")
        }
    }

    private fun JSONObject.optStringArray(name: String): List<String> {
        val array = optJSONArray(name) ?: return emptyList()
        return (0 until array.length()).mapNotNull { index ->
            array.optString(index, "").takeIf { it.isNotEmpty() }
        }
    }

    private fun parsePlaylistEntrySongIds(entriesJson: String): List<String> {
        val entries = try {
            org.json.JSONArray(entriesJson)
        } catch (_: Throwable) {
            return emptyList()
        }
        return (0 until entries.length()).mapNotNull { index ->
            entries.optJSONObject(index)?.optString("id", "")?.takeIf { it.isNotEmpty() }
        }
    }

    private fun SongEntity.toQueueSong(): QueueSong {
        val coverArtId = coverArt ?: albumId
        return QueueSong(
            id = id,
            title = title,
            artist = artist ?: "",
            artistId = artistId,
            album = album ?: "",
            albumId = albumId,
            duration = duration.toDouble(),
            coverArtId = coverArtId,
            streamUrl = Uri.Builder()
                .scheme("aonsoku-media")
                .authority("stream")
                .appendQueryParameter("id", id)
                .build()
                .toString(),
            cachedFileUri = null,
        )
    }

    @OptIn(UnstableApi::class)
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
                return remotePlaybackMetadata
                    ?: currentSongMetadata
                    ?: super.getMediaMetadata()
            }

            override fun getCurrentMediaItem(): MediaItem? {
                return remotePlaybackMediaItem ?: super.getCurrentMediaItem()
            }

            override fun getCurrentPosition(): Long {
                if (isRemotePlaybackProjectionActive) {
                    return (remotePlaybackPositionSeconds * 1000).toLong()
                }
                return super.getCurrentPosition()
            }

            override fun getDuration(): Long {
                if (isRemotePlaybackProjectionActive) {
                    return (remotePlaybackDurationSeconds * 1000).toLong()
                }
                return super.getDuration()
            }

            // A controlled device that waits for audio looks like ExoPlayer
            // waiting here: still meant to play (Pause stays), not playing
            // (the session's clock stands still), and buffering.
            override fun isPlaying(): Boolean {
                if (isRemotePlaybackProjectionActive) {
                    return remotePlaybackIsPlaying && !remotePlaybackIsWaiting
                }
                return super.isPlaying()
            }

            override fun getPlayWhenReady(): Boolean {
                if (isRemotePlaybackProjectionActive) return remotePlaybackIsPlaying
                return super.getPlayWhenReady()
            }

            override fun getPlaybackState(): Int {
                if (isRemotePlaybackProjectionActive) {
                    return if (remotePlaybackIsWaiting) Player.STATE_BUFFERING else Player.STATE_READY
                }
                return super.getPlaybackState()
            }

            override fun play() {
                if (isRemotePlaybackProjectionActive) {
                    emitRemoteCommand("play")
                    return
                }
                super.play()
            }

            override fun pause() {
                if (isRemotePlaybackProjectionActive) {
                    emitRemoteCommand("pause")
                    return
                }
                super.pause()
            }

            override fun seekTo(positionMs: Long) {
                if (isRemotePlaybackProjectionActive) {
                    emitRemoteCommand("seek", positionMs.coerceAtLeast(0L) / 1000.0)
                    return
                }
                super.seekTo(positionMs)
            }

            override fun seekTo(mediaItemIndex: Int, positionMs: Long) {
                if (isRemotePlaybackProjectionActive) {
                    emitRemoteCommand("seek", positionMs.coerceAtLeast(0L) / 1000.0)
                    return
                }
                super.seekTo(mediaItemIndex, positionMs)
            }

            override fun seekToNext() {
                if (isRemotePlaybackProjectionActive) {
                    emitRemoteCommand("next")
                    return
                }
                super.seekToNext()
            }

            override fun seekToNextMediaItem() {
                if (isRemotePlaybackProjectionActive) {
                    emitRemoteCommand("next")
                    return
                }
                super.seekToNextMediaItem()
            }

            override fun seekToPrevious() {
                if (isRemotePlaybackProjectionActive) {
                    emitRemoteCommand("previous")
                    return
                }
                super.seekToPrevious()
            }

            override fun seekToPreviousMediaItem() {
                if (isRemotePlaybackProjectionActive) {
                    emitRemoteCommand("previous")
                    return
                }
                super.seekToPreviousMediaItem()
            }

            override fun setShuffleModeEnabled(shuffleModeEnabled: Boolean) {
                if (isRemotePlaybackProjectionActive) {
                    emitRemoteCommand("shuffle")
                    return
                }
                super.setShuffleModeEnabled(shuffleModeEnabled)
            }
        }

        persistence = PlaybackStatePersistence(preferencesService, serviceScope).apply {
            setStateProvider {
                val currentPlayer = player ?: return@setStateProvider null
                val progressSec = currentPlayer.currentPosition / 1000.0
                PlaybackPersistState.from(queueEngine, progressSec)
            }
        }

        queueEngine.delegate = object : NativeQueueEngineDelegate {
            override fun queueEngineLoadSong(engine: NativeQueueEngine, song: QueueSong, autoplay: Boolean?, startTime: Double?) {
                loadSong(song, autoplay, startTime)
            }

            override fun queueEngineDidAdvanceTo(engine: NativeQueueEngine, index: Int, songId: String, reason: QueueAdvanceReason) {
                persistence.markStateDirty()
                handleScrobbleSongEnded()
                forceSnapshotProgress(songId, 0.0)
                emitQueueStateChanged(index, songId, reason.value, engine.isInUserQueue)
            }

            override fun queueEngineDidChangeContents(engine: NativeQueueEngine, reason: String) {
                persistence.markStateDirty()
                emitQueueContentsChanged(reason)
            }

            override fun queueEngineDidExhaustQueue(engine: NativeQueueEngine) {
                val mainHandler = Handler(Looper.getMainLooper())
                mainHandler.post {
                    handleScrobbleSongEnded()
                    player?.pause()
                    player?.seekTo(0)
                    forceSnapshotProgress(engine.currentSong?.id, 0.0)
                    emitPlaybackState("ended")
                    emitEnded("finished")
                }
            }

            override fun queueEngineSeekToStart(engine: NativeQueueEngine, song: QueueSong) {
                val mainHandler = Handler(Looper.getMainLooper())
                mainHandler.post {
                    val currentPlayer = player ?: return@post
                    currentPlayer.seekTo(0)
                    if (basePlayer?.playWhenReady == true) {
                        handleScrobbleSongEnded()
                        handleScrobbleSongStarted(song.id, song.duration)
                        currentPlayer.play()
                    }
                    forceSnapshotProgress(song.id, 0.0)
                    publishPlaybackSnapshot()
                    persistence.updateProgress(0.0)
                    persistence.flushNow()
                }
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
                        // As on the web, the song stays, back at its start,
                        // so that Play plays it again.
                        handleScrobbleSongEnded()
                        player?.pause()
                        player?.seekTo(0)
                        forceSnapshotProgress(queueEngine.currentSong?.id, 0.0)
                        emitPlaybackState("paused")
                        emitSleepTimerFired("endOfTrack")
                        return
                    }
                    if (isQueueEngineActive) {
                        queueEngine.handleEnded()
                    } else {
                        handleScrobbleSongEnded()
                        emitEnded("finished")
                    }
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
                // Other devices see that intent too (getFullStateOnMain).
                // Otherwise isPlaying changes, and onIsPlayingChanged tells them.
                if (isWaitingForAudio()) publishCoordinationSnapshot()
            }

            override fun onIsPlayingChanged(isPlaying: Boolean) {
                lastPlaybackState = if (isPlaying) "playing" else "paused"
                publishPlaybackSnapshot()
                emitStateEvent(AudioEvent.PlaybackStateChanged(currentPlaybackSnapshot()))
                publishCoordinationSnapshot()
                updateNotification()
                if (isPlaying) {
                    isTransitioning = false
                    startStateProgressUpdates()
                    persistence.startProgressTracking()
                    if (currentScrobbleSongId != null) {
                        scrobbleBuffer.resumeTracking()
                    } else if (isQueueEngineActive) {
                        queueEngine.currentSong?.let { handleScrobbleSongStarted(it.id, it.duration) }
                    }
                } else {
                    stopStateProgressUpdates()
                    persistence.stopProgressTracking()
                    persistence.flushNow()
                    if (currentScrobbleSongId != null) {
                        scrobbleBuffer.pauseTracking()
                    }

                    val isEndTransition = player?.let {
                        it.playbackState == Player.STATE_ENDED &&
                        sleepTimerMode != "endOfTrack" &&
                        isQueueEngineActive &&
                        (queueEngine.hasNext || queueEngine.loopState == LoopState.ONE)
                    } ?: false

                    if (isEndTransition) {
                        isTransitioning = true
                    }

                    if (!isTransitioning && !isBoundToActivity) {
                        stopForeground(STOP_FOREGROUND_REMOVE)
                        stopSelf()
                    }
                }
            }

            override fun onShuffleModeEnabledChanged(shuffleModeEnabled: Boolean) {
                if (queueEngine.isShuffleActive != shuffleModeEnabled) {
                    emitRemoteCommand("shuffle")
                }
            }
        })

        val callback = object : MediaSession.Callback {
            override fun onConnect(
                session: MediaSession,
                controller: MediaSession.ControllerInfo
            ): MediaSession.ConnectionResult {
                android.util.Log.d("AonsokuNotification", "onConnect: pkg=${controller.packageName}, connectionVersion=${controller.controllerVersion}")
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
                android.util.Log.d("AonsokuNotification", "onPostConnect: pkg=${controller.packageName}")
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
                when (playerCommand) {
                    Player.COMMAND_SEEK_TO_NEXT, Player.COMMAND_SEEK_TO_NEXT_MEDIA_ITEM -> {
                        if (isRemotePlaybackProjectionActive) {
                            emitRemoteCommand("next")
                            return SessionResult.RESULT_INFO_SKIPPED
                        }
                        if (isQueueEngineActive) {
                            queueEngine.skipToNext()
                            return SessionResult.RESULT_INFO_SKIPPED
                        }
                        emitRemoteCommand("next")
                        return SessionResult.RESULT_INFO_SKIPPED
                    }
                    Player.COMMAND_SEEK_TO_PREVIOUS, Player.COMMAND_SEEK_TO_PREVIOUS_MEDIA_ITEM -> {
                        if (isRemotePlaybackProjectionActive) {
                            emitRemoteCommand("previous")
                            return SessionResult.RESULT_INFO_SKIPPED
                        }
                        if (isQueueEngineActive) {
                            val currentTime = (player?.currentPosition ?: 0L) / 1000.0
                            queueEngine.skipToPrevious(currentTime)
                            return SessionResult.RESULT_INFO_SKIPPED
                        }
                        emitRemoteCommand("previous")
                        return SessionResult.RESULT_INFO_SKIPPED
                    }
                    else -> {
                        if (isRemotePlaybackProjectionActive) {
                            return super.onPlayerCommandRequest(
                                session,
                                controller,
                                playerCommand,
                            )
                        }
                        if (!isQueueEngineActive) {
                            val commandName = when (playerCommand) {
                                Player.COMMAND_PLAY_PAUSE -> "togglePlayPause"
                                else -> null
                            }
                            if (commandName != null) {
                                emitRemoteCommand(commandName)
                                return SessionResult.RESULT_INFO_SKIPPED
                            }
                        }
                        return super.onPlayerCommandRequest(session, controller, playerCommand)
                    }
                }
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
                persistence.flushNow()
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

    private fun buildNotification(isPlaying: Boolean = false): Notification {
        val session = mediaSession
        val title: String
        val text: String
        var subText: String? = null
        if (isRemotePlaybackProjectionActive && remotePlaybackMetadata != null) {
            val metadata = remotePlaybackMetadata!!
            title = metadata.title?.toString() ?: "Aonsoku"
            text = metadata.artist?.toString() ?: "Playing"
            subText = metadata.albumTitle?.toString()
        } else if (session != null) {
            val metadata = session.player.mediaMetadata
            title = metadata.title?.toString() ?: "Aonsoku"
            text = metadata.artist?.toString() ?: "Playing"
            subText = metadata.albumTitle?.toString()
        } else {
            title = "Aonsoku"
            text = "Playing"
        }

        val contentPendingIntent = openPlayerIntent()

        val stopIntent = Intent(this, PlaybackService::class.java).setAction(ACTION_STOP)
        val stopPendingIntent = PendingIntent.getService(
            this,
            REQUEST_CODE_STOP,
            stopIntent,
            PendingIntent.FLAG_UPDATE_CURRENT or PendingIntent.FLAG_IMMUTABLE,
        )

        val style = MediaStyle()
            .setShowActionsInCompactView(1, 2, 3)
        if (session != null) {
            style.setMediaSession(session.sessionCompatToken)
        }

        val shuffleIntent = Intent(this, PlaybackService::class.java).setAction(ACTION_TOGGLE_SHUFFLE)
        val shufflePendingIntent = PendingIntent.getService(
            this,
            REQUEST_CODE_TOGGLE_SHUFFLE,
            shuffleIntent,
            PendingIntent.FLAG_UPDATE_CURRENT or PendingIntent.FLAG_IMMUTABLE,
        )

        val prevIntent = Intent(this, PlaybackService::class.java).setAction(ACTION_SKIP_PREV)
        val prevPendingIntent = PendingIntent.getService(
            this,
            REQUEST_CODE_SKIP_PREV,
            prevIntent,
            PendingIntent.FLAG_UPDATE_CURRENT or PendingIntent.FLAG_IMMUTABLE,
        )

        val playPauseIntent = Intent(this, PlaybackService::class.java).setAction(ACTION_PLAY_PAUSE)
        val playPausePendingIntent = PendingIntent.getService(
            this,
            REQUEST_CODE_PLAY_PAUSE,
            playPauseIntent,
            PendingIntent.FLAG_UPDATE_CURRENT or PendingIntent.FLAG_IMMUTABLE,
        )

        val nextIntent = Intent(this, PlaybackService::class.java).setAction(ACTION_SKIP_NEXT)
        val nextPendingIntent = PendingIntent.getService(
            this,
            REQUEST_CODE_SKIP_NEXT,
            nextIntent,
            PendingIntent.FLAG_UPDATE_CURRENT or PendingIntent.FLAG_IMMUTABLE,
        )

        val likeIntent = Intent(this, PlaybackService::class.java).setAction(ACTION_TOGGLE_LIKE)
        val likePendingIntent = PendingIntent.getService(
            this,
            REQUEST_CODE_TOGGLE_LIKE,
            likeIntent,
            PendingIntent.FLAG_UPDATE_CURRENT or PendingIntent.FLAG_IMMUTABLE,
        )

        val effectiveIsPlaying =
            if (isRemotePlaybackProjectionActive) remotePlaybackIsPlaying else isPlaying
        val playPauseIcon = if (effectiveIsPlaying) android.R.drawable.ic_media_pause else android.R.drawable.ic_media_play
        val playPauseLabel = if (effectiveIsPlaying) "Pause" else "Play"

        val shuffleIcon = if (effectiveShuffleActive()) R.drawable.ic_shuffle_on else R.drawable.ic_shuffle
        val likeIcon = if (currentItemLiked) R.drawable.ic_favorite else R.drawable.ic_favorite_border
        val icon = R.drawable.icon_transparent

        val builder = NotificationCompat.Builder(this, CHANNEL_ID)
            .setSmallIcon(icon)
            .setLargeIcon(cachedArtworkBitmap)
            .setContentTitle(title)
            .setContentText(text)
            .setSubText(subText)
            .setContentIntent(contentPendingIntent)
            .setDeleteIntent(stopPendingIntent)
            .setOngoing(true)
            .setVisibility(NotificationCompat.VISIBILITY_PUBLIC)
            .setCategory(NotificationCompat.CATEGORY_TRANSPORT)
            .setStyle(style)
            .addAction(shuffleIcon, "Shuffle", shufflePendingIntent)
            .addAction(android.R.drawable.ic_media_previous, "Previous", prevPendingIntent)
            .addAction(playPauseIcon, playPauseLabel, playPausePendingIntent)
            .addAction(android.R.drawable.ic_media_next, "Next", nextPendingIntent)
            .addAction(likeIcon, "Like", likePendingIntent)

        return builder.build()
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
            val file = libraryService.resolveCoverImage(coverId)
                ?: libraryService.downloadCoverImage(coverId, "800")
            val bounds = BitmapFactory.Options().apply { inJustDecodeBounds = true }
            BitmapFactory.decodeFile(file.file.path, bounds)
            val options = BitmapFactory.Options().apply { inSampleSize = 1 }
            while (maxOf(bounds.outWidth, bounds.outHeight) / options.inSampleSize > 512) {
                options.inSampleSize *= 2
            }
            val bitmap = BitmapFactory.decodeFile(file.file.path, options) ?: return@launch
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

    fun tryStartForeground(): Boolean {
        if (isForegroundStarted) return true
        if (!hasNotificationPermission()) return false
        val notification = buildNotification(showsPauseAction())
        try {
            startForeground(NOTIFICATION_ID, notification)
            isForegroundStarted = true
            return true
        } catch (e: Exception) {
            NativeLogger.warn(
                "tryStartForeground failed: ${e.message}",
                "playback-service"
            )
            return false
        }
    }

    fun clearArtworkCache() {
        cachedArtworkBitmap = null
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
            val currentPlayer = player
            if (!coreLocalPlayIntent && currentPlayer?.isPlaying != true) {
                persistence.stopProgressTracking()
                persistence.flushNow()
                stopForeground(STOP_FOREGROUND_REMOVE)
                stopSelf()
            }
        }
        return super.onUnbind(intent)
    }

    override fun onTaskRemoved(rootIntent: Intent?) {
        NativeLogger.info("PlaybackService onTaskRemoved", "playback-service")
        val currentPlayer = player
        if (!coreLocalPlayIntent && currentPlayer?.isPlaying != true) {
            // §2.1.8: the service is being stopped, so detach the coordination
            // socket from the foreground service. The plugin keeps the socket
            // in plugin-owned mode; it degrades gracefully and resumes on the
            // next foreground entry.
            AppServices.current()?.coordinationService()?.detachFromForegroundService()
            persistence.stopProgressTracking()
            persistence.flushNow()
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
        // §2.1.8: while the foreground service is (re)starting, attach the
        // coordination WebSocket so the OS keeps the socket alive in the
        // background. No-op if the plugin is not loaded or no socket is open.
        AppServices.current()?.coordinationService()?.attachToForegroundService()
        when (intent?.action) {
            ACTION_PLAY_PAUSE -> {
                if (isRemotePlaybackProjectionActive) {
                    emitRemotePlayPauseCommand()
                    updateNotification()
                    return START_STICKY
                }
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
                if (isRemotePlaybackProjectionActive) {
                    emitRemoteCommand("next")
                } else if (isQueueEngineActive) {
                    queueEngine.skipToNext()
                } else {
                    emitRemoteCommand("next")
                }
                updateNotification()
            }
            ACTION_SKIP_PREV -> {
                if (isRemotePlaybackProjectionActive) {
                    emitRemoteCommand("previous")
                } else if (isQueueEngineActive) {
                    val currentTime = (player?.currentPosition ?: 0L) / 1000.0
                    queueEngine.skipToPrevious(currentTime)
                } else {
                    emitRemoteCommand("previous")
                }
                updateNotification()
            }
            ACTION_TOGGLE_SHUFFLE -> {
                emitRemoteCommand("shuffle")
            }
            ACTION_TOGGLE_LIKE -> {
                emitRemoteCommand("like")
            }
            ACTION_STOP -> {
                if (isRemotePlaybackProjectionActive) {
                    emitRemoteCommand("pause")
                    clearRemotePlaybackProjection()
                    return START_STICKY
                }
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
        // §2.1.8: release the foreground-service association before teardown.
        AppServices.current()?.coordinationService()?.detachFromForegroundService()
        AppServices.current()?.unregisterAudioService(this)
        handleScrobbleSongEnded()
        CoroutineScope(Dispatchers.IO).launch {
            val credentials = authenticationService.getCredentials()
            if (credentials != null) {
                scrobbleSubmitter.submitPending(scrobbleBuffer, credentials)
            }
        }
        serviceScope.cancel()
        persistence.stopProgressTracking()
        listeners.clear()
        currentSongMetadata = null
        mediaSession?.release()
        mediaSession = null
        player?.release()
        if (coreMediaVisible) coreSessionPlayer.release()
        player = null
        basePlayer = null
        super.onDestroy()
    }

    fun loadSong(song: QueueSong, autoplay: Boolean?, startTime: Double?) {
        isTransitioning = true
        currentRadioId = null
        applyReplayGain(song.id)
        NativeLogger.debug("Loading song: ${song.title} - ${song.artist} (autoplay=$autoplay)", "playback-service")
        val resolver = NativeSourceResolver(this)
        val resolved = resolver.resolveSource(song)

        if (resolved == null) {
            val isCredentialsMissing = song.streamUrl.startsWith("aonsoku-media://")
            val code = if (isCredentialsMissing) "missing_credentials" else "invalid_source"
            val message = if (isCredentialsMissing) {
                "Cannot resolve aonsoku-media://stream: no credentials for song ${song.id}"
            } else {
                "Cannot resolve source for song ${song.id}: ${song.streamUrl}"
            }
            NativeLogger.error(message, "playback-service")
            emitError(code, message)
            val mainHandler = Handler(Looper.getMainLooper())
            mainHandler.post {
                val currentPlayer = player ?: return@post
                currentPlayer.stop()
                currentPlayer.clearMediaItems()
                emitPlaybackState("failed")
            }
            return
        }

        val url = resolved.first
        val kind = resolved.second

        when (kind) {
            // A streamed song is kept as well, so the next time it plays from the device.
            "stream" -> audioCache.download(song.id, AudioCacheSource.Lru)
            "native-file" -> serviceScope.launch { audioCache.touch(song.id) }
        }

        val localArtworkFile = if (!song.coverArtId.isNullOrEmpty()) {
            val dir = github.realtvop.aonsoku.plugins.data.image.ImageCacheUtils.cacheDirectory(cacheDir, false)
            val cid = github.realtvop.aonsoku.plugins.data.image.ImageCacheUtils.cacheId(song.coverArtId)
            val file = if (dir.exists()) {
                dir.listFiles { f -> f.name.startsWith("$cid.") }?.firstOrNull()
            } else null
            
            if (file != null && file.exists()) {
                file
            } else if (!song.albumId.isNullOrEmpty()) {
                val acid = github.realtvop.aonsoku.plugins.data.image.ImageCacheUtils.cacheId(song.albumId)
                val afile = dir.listFiles { f -> f.name.startsWith("$acid.") }?.firstOrNull()
                if (afile != null && afile.exists()) afile else null
            } else null
        } else null

        val artworkUrl = if (localArtworkFile != null && localArtworkFile.exists()) {
            "file://${localArtworkFile.absolutePath}"
        } else {
            resolveArtworkUrl(song)
        }

        val mediaMetadataBuilder = MediaMetadata.Builder()
            .setTitle(song.title)
            .setArtist(song.artist)
            .setAlbumTitle(song.album)
        artworkUrl?.let {
            mediaMetadataBuilder.setArtworkUri(Uri.parse(it))
        }

        val customMeta = mediaMetadataBuilder.build()
        currentSongMetadata = customMeta

        val mediaItem = MediaItem.Builder()
            .setUri(Uri.parse(url))
            .setMediaMetadata(customMeta)
            .build()
        localPlaybackMediaItem = mediaItem

        cachedArtworkBitmap = null

        val mainHandler = Handler(Looper.getMainLooper())
        mainHandler.post {
            val currentPlayer = player ?: run {
                NativeLogger.error("loadSong: player is null, aborting", "playback-service")
                emitError("internal_error", "ExoPlayer not available")
                emitPlaybackState("failed")
                isTransitioning = false
                if (!isBoundToActivity) {
                    stopForeground(STOP_FOREGROUND_REMOVE)
                    stopSelf()
                }
                return@post
            }
            val shouldPlay = autoplay ?: (basePlayer?.playWhenReady == true)
            currentPlayer.stop()
            currentPlayer.clearMediaItems()
            currentPlayer.playWhenReady = shouldPlay
            currentPlayer.setMediaItem(mediaItem)
            currentPlayer.prepare()
            if (startTime != null && startTime > 0.0) {
                currentPlayer.seekTo((startTime * 1000).toLong())
            }
            showNotification()
            loadAndCacheArtwork(artworkUrl, song)
        }
    }

    private fun resolveArtworkUrl(song: QueueSong): String? {
        val coverArtId = song.coverArtId
        if (coverArtId.isNullOrEmpty()) return null
        val resolver = NativeSourceResolver(this)
        return resolver.resolveCoverArtUrl(coverArtId, 800)
    }



    fun loadAndCacheArtwork(
        artworkUrl: String?,
        song: QueueSong? = null,
        coverArtIdOverride: String? = null
    ) {
        val url = artworkUrl ?: return
        val revision = ++artworkLoadRevision
        cachedArtworkBitmap = null
        serviceScope.launch(Dispatchers.IO) {
            try {
                val bitmap = if (url.startsWith("file://")) {
                    val filePath = url.substring(7)
                    BitmapFactory.decodeFile(filePath)
                } else {
                    val coverArtId = song?.coverArtId ?: coverArtIdOverride ?: extractCoverArtId(url)
                    val credentials = authenticationService.getCredentials()
                    if (!coverArtId.isNullOrEmpty() && credentials != null) {
                        try {
                            val db = AonsokuDatabase.getInstance(this@PlaybackService)
                            val imageCacheManager = ImageCacheManager(cacheDir, db.cacheMetaDao())
                            val file = imageCacheManager.downloadCoverImage(coverArtId, "800", credentials)
                            BitmapFactory.decodeFile(file.absolutePath)
                        } catch (e: Exception) {
                            NativeLogger.warn("Failed to download and cache artwork natively: ${e.message}, falling back to direct stream", "playback-service")
                            val inputStream = java.net.URL(url).openStream()
                            val b = BitmapFactory.decodeStream(inputStream)
                            inputStream.close()
                            b
                        }
                    } else {
                        val inputStream = java.net.URL(url).openStream()
                        val b = BitmapFactory.decodeStream(inputStream)
                        inputStream.close()
                        b
                    }
                }
                if (bitmap != null) {
                    withContext(Dispatchers.Main) {
                        if (revision != artworkLoadRevision) return@withContext
                        cachedArtworkBitmap = bitmap
                        updateNotification()
                    }
                }
            } catch (e: Exception) {
                NativeLogger.warn("Failed to load artwork: ${e.message}", "playback-service")
            }
        }
    }

    private fun extractCoverArtId(url: String): String? {
        return try {
            Uri.parse(url).getQueryParameter("id")
        } catch (_: Exception) {
            null
        }
    }

    fun setContextQueue(songs: List<QueueSong>, currentIndex: Int, autoplay: Boolean, startTime: Double?, sourceId: QueueSourceId?, sourceName: String?) {
        handleScrobbleSongEnded()
        isQueueEngineActive = true
        queueEngine.setContextQueue(songs, currentIndex, autoplay, startTime, sourceId, sourceName)
        player?.shuffleModeEnabled = queueEngine.isShuffleActive
        persistence.markStateDirty()
        val song = queueEngine.currentSong
        if (song != null) {
            handleScrobbleSongStarted(song.id, song.duration)
        }
        emitQueueContentsChanged("set-list")
    }

    internal fun restoreHandoffState(state: PlaybackPersistState, autoplay: Boolean) {
        handleScrobbleSongEnded()
        isQueueEngineActive = true
        queueEngine.restoreState(state)
        player?.shuffleModeEnabled = state.isShuffleActive
        val song = requireNotNull(queueEngine.currentSong)
        savedRestoreTime = state.currentTime
        loadSong(song, autoplay, state.currentTime)
        persistence.markStateDirty()
        emitQueueContentsChanged("queue-edit")
        handleScrobbleSongStarted(song.id, song.duration)
    }

    fun updateContextQueue(songs: List<QueueSong>, currentIndex: Int) {
        queueEngine.updateContextQueue(songs, currentIndex)
        persistence.markStateDirty()
    }

    fun reorderContextQueue(fromIndex: Int, toIndex: Int) {
        queueEngine.reorderContextQueue(fromIndex, toIndex)
        persistence.markStateDirty()
    }

    fun addToUserQueue(songs: List<QueueSong>, position: String) {
        queueEngine.addToUserQueue(songs, position)
        persistence.markStateDirty()
    }

    fun removeFromUserQueue(indices: List<Int>) {
        queueEngine.removeFromUserQueue(indices)
        persistence.markStateDirty()
    }

    fun clearUserQueue() {
        queueEngine.clearUserQueue()
        persistence.markStateDirty()
    }

    fun playAtIndex(index: Int, startTime: Double?) {
        queueEngine.playAtIndex(index, startTime)
        persistence.markStateDirty()
    }

    fun setRepeatMode(mode: String) {
        val loopState = LoopState.fromValue(mode)
        if (queueEngine.loopState == loopState) return
        queueEngine.setLoopState(loopState)
        persistence.markStateDirty()
        emitQueueContentsChanged("repeat")
    }

    fun setShuffle(enabled: Boolean) {
        if (queueEngine.isShuffleActive == enabled) return
        queueEngine.setShuffleActive(enabled)
        player?.shuffleModeEnabled = enabled
        persistence.markStateDirty()
        updateNotification()
        mediaSession?.setCustomLayout(getCustomLayoutButtons())
    }

    fun markAsShuffled(originalSongs: List<QueueSong>) {
        queueEngine.markAsShuffled(originalSongs)
        player?.shuffleModeEnabled = true
        persistence.markStateDirty()
        updateNotification()
        mediaSession?.setCustomLayout(getCustomLayoutButtons())
        emitQueueContentsChanged("shuffle")
    }

    fun updateRemotePlaybackProjection(
        metadata: MediaMetadata,
        isPlaying: Boolean,
        position: Double,
        duration: Double,
        isShuffleActive: Boolean,
        repeatMode: String,
        volume: Double?,
        artworkUrl: String?,
        coverArtId: String?,
        songId: String?,
        targetDeviceId: String?,
        expectedGeneration: Int?,
        isWaiting: Boolean = false,
    ) {
        val normalizedSongId = songId?.takeIf { it.isNotEmpty() }
        val previousSongId = remotePlaybackSongId
        if (
            previousSongId != null &&
            normalizedSongId != null &&
            previousSongId != normalizedSongId
        ) {
            forceRemoteProjectionProgress(normalizedSongId, 0.0)
        }

        isRemotePlaybackProjectionActive = true
        remotePlaybackMetadata = metadata
        remotePlaybackMediaItem = MediaItem.Builder()
            .setMediaId("aonsoku-remote-playback")
            .setMediaMetadata(metadata)
            .build()
        remotePlaybackIsPlaying = isPlaying
        remotePlaybackIsWaiting = isWaiting
        remotePlaybackSongId = normalizedSongId ?: remotePlaybackSongId
        remotePlaybackPositionSeconds = remoteProjectionProgressSeconds(
            normalizedSongId,
            position.coerceAtLeast(0.0),
        )
        remotePlaybackDurationSeconds = duration.coerceAtLeast(0.0)
        remotePlaybackIsShuffleActive = isShuffleActive
        remotePlaybackRepeatMode = repeatMode
        remotePlaybackVolume = volume
        remoteControlTargetDeviceId = targetDeviceId
        remoteControlExpectedGeneration = expectedGeneration
        currentSongMetadata = metadata
        projectRemoteMediaItemToPlayer()
        val artworkKey = listOfNotNull(coverArtId, artworkUrl).joinToString("|")
        if (remotePlaybackArtworkKey != artworkKey) {
            remotePlaybackArtworkKey = artworkKey
            artworkLoadRevision += 1
            cachedArtworkBitmap = null
            if (!artworkUrl.isNullOrEmpty()) {
                loadAndCacheArtwork(
                    artworkUrl,
                    coverArtIdOverride = coverArtId,
                )
            }
        }
        updateNotification()
        mediaSession?.setCustomLayout(getCustomLayoutButtons())
    }

    @OptIn(UnstableApi::class)
    private fun projectRemoteMediaItemToPlayer() {
        val currentPlayer = player ?: return
        val remoteItem = remotePlaybackMediaItem ?: return
        if (currentPlayer.mediaItemCount > 0) {
            val currentIndex = currentPlayer.currentMediaItemIndex
                .coerceIn(0, currentPlayer.mediaItemCount - 1)
            val currentItem = currentPlayer.getMediaItemAt(currentIndex)
            currentPlayer.replaceMediaItem(
                currentIndex,
                currentItem.buildUpon()
                    .setMediaMetadata(remoteItem.mediaMetadata)
                    .build()
            )
        } else {
            // A metadata-only MediaItem has no localConfiguration and crashes
            // DefaultMediaSourceFactory. Supply a local silent timeline for an
            // empty player; the forwarding player exposes the remote state.
            basePlayer?.setMediaSource(
                SilenceMediaSource.Factory()
                    .setDurationUs(1_000_000L)
                    .createMediaSource()
            )
        }
    }

    private fun restoreLocalMediaItemProjection() {
        val currentPlayer = player ?: return
        val localItem = localPlaybackMediaItem
        if (localItem != null && currentPlayer.mediaItemCount > 0) {
            val currentIndex = currentPlayer.currentMediaItemIndex
                .coerceIn(0, currentPlayer.mediaItemCount - 1)
            currentPlayer.replaceMediaItem(currentIndex, localItem)
        } else if (localItem == null && currentPlayer.mediaItemCount > 0) {
            currentPlayer.clearMediaItems()
        }
    }

    override fun clearRemotePlaybackProjection() {
        if (!isRemotePlaybackProjectionActive) return
        isRemotePlaybackProjectionActive = false
        remotePlaybackMetadata = null
        remotePlaybackMediaItem = null
        remotePlaybackIsPlaying = false
        remotePlaybackIsWaiting = false
        remotePlaybackPositionSeconds = 0.0
        remotePlaybackDurationSeconds = 0.0
        remotePlaybackSongId = null
        remoteProjectionProgressOverride = null
        remotePlaybackIsShuffleActive = false
        remotePlaybackRepeatMode = "off"
        remotePlaybackVolume = null
        remotePlaybackArtworkKey = null
        remoteControlTargetDeviceId = null
        remoteControlExpectedGeneration = null
        currentSongMetadata = null
        restoreLocalMediaItemProjection()
        if (player?.isPlaying == true || isQueueEngineActive) {
            updateNotification()
            return
        }
        stopForeground(STOP_FOREGROUND_REMOVE)
        isForegroundStarted = false
        val manager = getSystemService(NotificationManager::class.java)
        manager.cancel(NOTIFICATION_ID)
    }

    fun clearQueueState() {
        isQueueEngineActive = false
        queueEngine.setContextQueue(emptyList(), 0, false, null, null, null)
        player?.shuffleModeEnabled = false
        persistence.stopProgressTracking()
        currentSongMetadata = null
        serviceScope.launch(Dispatchers.IO) {
            preferencesService.setQueueState("")
        }
    }
}

private data class SnapshotProgressOverride(
    val songId: String?,
    val seconds: Double,
    val createdAtMs: Long,
)
