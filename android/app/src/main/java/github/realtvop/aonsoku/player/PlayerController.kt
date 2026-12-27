package github.realtvop.aonsoku.player

import android.content.ComponentName
import android.content.Context
import android.content.Intent
import android.content.ServiceConnection
import android.os.IBinder
import android.os.SystemClock
import android.util.Log
import android.util.LruCache
import github.realtvop.aonsoku.data.LibraryRepository
import github.realtvop.aonsoku.data.NetworkMonitor
import github.realtvop.aonsoku.data.PlayHistory
import github.realtvop.aonsoku.data.ShuffleExclusions
import github.realtvop.aonsoku.data.companion.CompanionPreviewList
import github.realtvop.aonsoku.data.companion.isCompanionPreview
import github.realtvop.aonsoku.data.coordination.PlaybackSnapshot
import github.realtvop.aonsoku.data.coordination.RemoteCommand
import github.realtvop.aonsoku.data.formatIsoTimestamp
import github.realtvop.aonsoku.data.model.Radio
import github.realtvop.aonsoku.data.model.Song
import github.realtvop.aonsoku.data.offline.OfflineManager
import github.realtvop.aonsoku.data.runSuspendCatching
import github.realtvop.aonsoku.data.toQueueSong
import github.realtvop.aonsoku.data.toSong
import github.realtvop.aonsoku.i18n.Translations
import github.realtvop.aonsoku.plugins.audio.AudioCommand
import github.realtvop.aonsoku.plugins.audio.AudioCommandResult
import github.realtvop.aonsoku.plugins.audio.AudioEvent
import github.realtvop.aonsoku.plugins.audio.AudioPlaybackSnapshot
import github.realtvop.aonsoku.plugins.audio.AudioQueueSnapshot
import github.realtvop.aonsoku.plugins.audio.PlaybackPersistState
import github.realtvop.aonsoku.plugins.audio.PlaybackService
import github.realtvop.aonsoku.plugins.audio.QueueSong
import github.realtvop.aonsoku.plugins.audio.QueueSourceId
import github.realtvop.aonsoku.plugins.data.CompanionPreviewIds
import github.realtvop.aonsoku.plugins.preferences.PreferencesService
import github.realtvop.aonsoku.sdk.generated.CoreRpcClient
import github.realtvop.aonsoku.sdk.generated.PlaybackState
import github.realtvop.aonsoku.sdk.generated.PlaybackSetServerReachablePayload
import github.realtvop.aonsoku.sdk.generated.PlaybackStateStatus
import github.realtvop.aonsoku.sdk.generated.QueueShuffleSkip
import github.realtvop.aonsoku.sdk.generated.RemoteCommand as CoreRemoteCommand
import github.realtvop.aonsoku.sdk.generated.ReplayGainMode
import github.realtvop.aonsoku.sdk.generated.ReplayGainSettings as CoreReplayGain
import github.realtvop.aonsoku.sdk.generated.SleepTimerState as CoreSleepTimer
import github.realtvop.aonsoku.settings.ReplayGainSettings
import github.realtvop.aonsoku.settings.ReplayGainType
import github.realtvop.aonsoku.settings.SettingsRepository
import github.realtvop.aonsoku.settings.usesAlbumCover
import github.realtvop.aonsoku.ui.components.Toaster
import kotlinx.coroutines.CoroutineScope
import kotlinx.coroutines.Job
import kotlinx.coroutines.cancelAndJoin
import kotlinx.coroutines.delay
import kotlinx.coroutines.flow.Flow
import kotlinx.coroutines.flow.MutableStateFlow
import kotlinx.coroutines.flow.SharingStarted
import kotlinx.coroutines.flow.StateFlow
import kotlinx.coroutines.flow.asStateFlow
import kotlinx.coroutines.flow.combine
import kotlinx.coroutines.flow.distinctUntilChanged
import kotlinx.coroutines.flow.first
import kotlinx.coroutines.flow.map
import kotlinx.coroutines.flow.stateIn
import kotlinx.coroutines.flow.update
import kotlinx.coroutines.launch
import kotlinx.coroutines.withTimeoutOrNull
import org.json.JSONObject

/**
 * Projects unified song playback and queue state for Compose. The native
 * [PlaybackService] plays radio and owns the foreground notification.
 * Queue replacement confirmation and metadata enrichment stay in the controller.
 *
 * While another device is under remote control ([showRemote]), [state],
 * [progress], and [volume] describe that device and the same intents become
 * [RemoteCommand]s for it, as in the web player store; [local] still describes
 * this device, which stays paused.
 */
class PlayerController(
    private val context: Context,
    private val scope: CoroutineScope,
    private val settings: SettingsRepository,
    private val library: LibraryRepository,
    private val preferences: PreferencesService,
    private val toaster: Toaster,
    private val strings: () -> Translations,
    private val client: suspend () -> CoreRpcClient,
    /** Albums of the account whose songs keep their own covers. */
    private val trackCoverAlbumIds: StateFlow<Set<String>>,
    /** Songs and albums of the account left out of shuffles. */
    private val shuffleExclusions: ShuffleExclusions,
    private val history: PlayHistory,
    private val network: NetworkMonitor,
    private val offline: OfflineManager,
) {
    // What the playback service reports.
    private val _local = MutableStateFlow(PlayerState())
    private val _localProgress = MutableStateFlow(PlaybackProgress())
    private val _localVolume = MutableStateFlow(1.0)

    // What the screens show: the local playback, or the device under remote control.
    private val _state = MutableStateFlow(PlayerState())
    private val _progress = MutableStateFlow(PlaybackProgress())
    private val _volume = MutableStateFlow(1.0)
    private val _remote = MutableStateFlow<RemotePlayback?>(null)
    private val _sleepTimer = MutableStateFlow(SleepTimerState())
    private val _pendingReplacement = MutableStateFlow<ReplacementRequest?>(null)

    val state: StateFlow<PlayerState> = _state.asStateFlow()
    val progress: StateFlow<PlaybackProgress> = _progress.asStateFlow()
    val volume: StateFlow<Double> = _volume.asStateFlow()

    /** The playback of this device, also while another one is controlled. */
    val local: StateFlow<PlayerState> = _local.asStateFlow()

    /** The device under remote control, if any. */
    val remote: StateFlow<RemotePlayback?> = _remote.asStateFlow()
    val sleepTimer: StateFlow<SleepTimerState> = _sleepTimer.asStateFlow()
    val pendingReplacement: StateFlow<ReplacementRequest?> = _pendingReplacement.asStateFlow()

    /**
     * Whether this device's queue holds a Companion preview: it then
     * publishes no coordination snapshot and refuses remote commands and
     * handoffs, which would take a preview to another device.
     */
    val holdsCompanionPreview: StateFlow<Boolean> = _local
        .map { it.holdsCompanionPreview }
        .distinctUntilChanged()
        .stateIn(scope, SharingStarted.Eagerly, false)

    /** Ends controlling another device; set by the coordination manager. */
    internal var stopControlling: (() -> Unit)? = null

    private var service: PlaybackService? = null
    private var serviceJob: Job? = null
    private var bindRequested = false
    private var coreJob: Job? = null
    private val coreStarted = MutableStateFlow(false)
    private var restored = false
    private val core = CorePlayback(client, library, { usesAlbumCover(it) },
        { knownSongs.get(it) }, { leaveRadio() })
    private var radioCommand: AudioCommand.PlayRadio? = null
    private var coreState: PlaybackState? = null
    private var coreQueue = AudioQueueSnapshot()

    /** What the core last said, or was told, about the server. */
    private var coreServerReachable = true

    /** Full list the context queue was started from, in its original order. */
    private var sourceSongs: List<QueueSong> = emptyList()
    private var radioList: List<Radio> = emptyList()
    private var shuffleStartHistory: List<String> = emptyList()
    private val knownSongs = LruCache<String, Song>(KNOWN_SONGS_CAPACITY)
    private var tracked: TrackedPlay? = null

    private var remoteSend: ((RemoteCommand) -> Unit)? = null
    private var remoteTicker: Job? = null
    private var remoteLookup: Job? = null

    /** Songs of the remote queue that were found, and those that could not be. */
    private val remoteSongs = HashMap<String, Song>()
    private val unknownRemoteSongs = HashSet<String>()

    /**
     * Likes toggled here for songs of the controlled device. Snapshots do not
     * say what is liked, and the library here learns it at its next sync.
     */
    private val remoteLikes = HashMap<String, Boolean>()

    private val connection = object : ServiceConnection {
        override fun onServiceConnected(name: ComponentName?, binder: IBinder?) {
            val bound = (binder as? PlaybackService.LocalBinder)?.getService() ?: return
            attach(bound)
        }

        override fun onServiceDisconnected(name: ComponentName?) {
            detach()
        }
    }

    // region Connection

    private suspend fun restorePlayback() {
        if (restored) return
        runSuspendCatching {
            val saved = preferences.getQueueState()?.takeIf(String::isNotBlank)
            val legacy = saved?.let { PlaybackPersistState.fromJson(JSONObject(it)) }
            if (core.restore(legacy, settings.current.replayGain.toConfig())) preferences.setQueueState("")
            restored = true
        }.exceptionOrNull()?.let { Log.w(TAG, "Playback restore failed", it) }
    }

    /** Projects the local checkpoint before startup can dismiss the splash screen. */
    internal suspend fun primePlayback() {
        restorePlayback()
        runSuspendCatching {
            core.withClient { rpc ->
                val playback = rpc.playback.getState()
                val queue = rpc.queue.getState().toNative()
                coreState = playback
                coreQueue = queue
                projectCorePlayback(playback)
                onQueue(queue)
            }
        }.exceptionOrNull()?.let { Log.w(TAG, "Playback startup projection failed", it) }
    }

    /**
     * Shows the account's last song in the mini player before the core
     * starts, paused at its saved position; [primePlayback] replaces it with
     * what the core restored. Like iOS, only display fields are kept: no
     * stream URL, no radio, no Companion preview.
     */
    internal suspend fun restoreDisplay(accountKey: String) {
        val raw = preferences.getAllPreferences()[DISPLAY_KEY] ?: return
        val display = runCatching { JSONObject(raw) }.getOrNull() ?: return
        if (display.optString("accountKey") != accountKey) return
        val song = display.optJSONObject("song")?.let { runCatching { QueueSong.from(it) }.getOrNull() } ?: return
        if (_local.value.hasMedia) return
        updateLocal {
            it.copy(
                current = song,
                contextSongs = listOf(song),
                contextIndex = 0,
                shuffle = display.optBoolean("shuffle"),
                repeat = RepeatMode.fromValue(display.optString("repeat")),
                source = QueueSourceId.from(display.optJSONObject("source")),
                sourceName = display.optString("sourceName").ifEmpty { null },
            )
        }
        setLocalProgress(
            PlaybackProgress(
                position = display.optDouble("position", 0.0).coerceAtLeast(0.0),
                duration = song.duration,
            ),
        )
    }

    /** Keeps what [restoreDisplay] shows at the next launch. */
    internal fun saveDisplay(accountKey: String) {
        val state = _local.value
        val song = state.current
        scope.launch {
            runSuspendCatching {
                if (song == null || state.isRadio || state.holdsCompanionPreview) {
                    preferences.deletePreference(DISPLAY_KEY)
                    return@runSuspendCatching
                }
                val display = JSONObject()
                    .put("accountKey", accountKey)
                    .put("song", song.copy(streamUrl = "", cachedFileUri = null).toDict())
                    .put("position", _localProgress.value.position)
                    .put("shuffle", state.shuffle)
                    .put("repeat", state.repeat.value)
                state.source?.let { display.put("source", it.toDict()) }
                state.sourceName?.let { display.put("sourceName", it) }
                preferences.setPreference(DISPLAY_KEY, display.toString())
            }.exceptionOrNull()?.let { Log.w(TAG, "Could not save the player display", it) }
        }
    }

    /** Starts and binds the playback service; safe to call repeatedly. */
    fun connect() {
        if (bindRequested) return
        coreServerReachable = true
        coreJob = scope.launch {
            launch {
                client().playback.watchState().collect {
                    val previous = coreState
                    coreState = it
                    if (radioCommand == null) projectCorePlayback(it)
                    val reachable = it.serverReachable != false
                    if (reachable != coreServerReachable) {
                        coreServerReachable = reachable
                        network.setServerReachable(reachable)
                    }
                    if (it.status == PlaybackStateStatus.Failed && it.errorMessage != previous?.errorMessage) {
                        toaster.error(strings().t(if (reachable) "warnings.songError" else "offline.disconnected"))
                    }
                    val title = it.currentSong?.title
                    if (previous != null && title != null && (it.offlineSkips ?: 0) > (previous.offlineSkips ?: 0)) {
                        toaster.info(strings().t("offline.skippedTo", "title" to title))
                    }
                }
            }
            launch {
                var legacySongIds = emptySet<String>()
                combine(network.isOnline, offline.legacySongIds, ::Pair).collect { (online, songIds) ->
                    if (online == coreServerReachable && songIds == legacySongIds) return@collect
                    coreServerReachable = online
                    legacySongIds = songIds
                    runSuspendCatching {
                        core.withClient { rpc ->
                            rpc.playback.setServerReachable(PlaybackSetServerReachablePayload(songIds.toList(), online))
                        }
                    }.exceptionOrNull()?.let { Log.w(TAG, "Could not pass on the server's state", it) }
                }
            }
            launch {
                client().queue.watchState().collect {
                    coreQueue = it.toNative()
                    if (radioCommand == null) onQueue(coreQueue)
                }
            }
            launch { restorePlayback() }
            launch {
                settings.state.map { it.replayGain }.distinctUntilChanged().collect {
                    core.withClient { rpc -> rpc.playback.setReplayGainConfig(it.toConfig()) }
                }
            }
            launch {
                // The core starts every account's queue skipping nothing.
                combine(
                    shuffleExclusions.songIds,
                    shuffleExclusions.albumIds,
                    settings.state.map { it.shuffleSkipInPlaylists }.distinctUntilChanged(),
                ) { songIds, albumIds, skipInPlaylists ->
                    QueueShuffleSkip(albumIds.sorted(), skipInPlaylists, songIds.sorted())
                }.distinctUntilChanged().collect { skip ->
                    runSuspendCatching { core.withClient { rpc -> rpc.queue.setShuffleSkip(skip) } }
                        .exceptionOrNull()?.let { Log.w(TAG, "Could not set the shuffle skip", it) }
                }
            }
            launch {
                while (true) {
                    delay(250)
                    val state = coreState
                    if (radioCommand == null && state?.status == PlaybackStateStatus.Playing) {
                        setLocalProgress(_localProgress.value.copy(position = state.toNative().currentTimeSeconds))
                    }
                }
            }
        }
        coreStarted.value = true
        coreQueue.currentSong?.let(::onCurrentSongChanged)
        bindRequested = true
        val intent = Intent(context, PlaybackService::class.java)
        runCatching { context.startService(intent) }
        context.bindService(intent, connection, Context.BIND_AUTO_CREATE)
    }

    /** Stops observers and the radio service before the account scope closes. */
    suspend fun shutdown() {
        coreJob?.cancelAndJoin()
        coreJob = null
        coreStarted.value = false
        restored = false
        serviceJob?.cancelAndJoin()
        tracked = null
        hideRemote()
        service?.clearAccountPlayback()
        radioCommand = null
        coreQueue = AudioQueueSnapshot()
        coreState = null
        preferences.setQueueState("")
        preferences.deletePreference(DISPLAY_KEY)
        github.realtvop.aonsoku.plugins.audio.LegacyPlaybackFiles.deletePendingScrobbles(context)
        knownSongs.evictAll()
        if (bindRequested) {
            runCatching { context.unbindService(connection) }
            context.stopService(Intent(context, PlaybackService::class.java))
            bindRequested = false
        }
        detach()
    }

    private fun attach(bound: PlaybackService) {
        serviceJob?.cancel()
        service = bound
        bound.coreDebugState = ::coreDebugState
        setLocalVolume(bound.getSystemVolume())
        serviceJob = scope.launch {
            launch { bound.playbackState.collect { if (radioCommand != null) onPlayback(it) } }
            launch {
                bound.events.collect { event ->
                    if (radioCommand != null || event is AudioEvent.RemoteCommand ||
                        event is AudioEvent.SystemVolumeChanged) onEvent(event)
                }
            }
        }
    }

    private fun projectCorePlayback(state: PlaybackState) {
        onPlayback(state.toNative())
        _sleepTimer.value = when (val timer = state.sleepTimer) {
            CoreSleepTimer.Inactive -> SleepTimerState()
            CoreSleepTimer.EndOfTrack -> SleepTimerState(active = true, endOfTrack = true)
            is CoreSleepTimer.Duration -> SleepTimerState(active = true, endsAtMillis = timer.endsAtMs.toLongOrNull() ?: 0L)
        }
    }

    internal suspend fun leaveRadio(): (suspend () -> Unit)? {
        val previous = radioCommand ?: return null
        val wasPlaying = service?.playbackState?.value?.playWhenReady == true
        service?.stopRadioForCorePlayback()
        radioCommand = null
        onQueue(coreQueue)
        coreState?.let(::projectCorePlayback)
        return {
            if (radioCommand == null) {
                startRadio(previous)
                if (!wasPlaying) service?.execute(AudioCommand.Pause)
            }
        }
    }

    private suspend fun startRadio(command: AudioCommand.PlayRadio) {
        val bound = checkNotNull(service) { "Radio service unavailable" }
        radioCommand = command
        val result = bound.execute(command)
        if (result is AudioCommandResult.Failure) {
            radioCommand = null
            error(result.message)
        }
        _sleepTimer.value = SleepTimerState()
        onQueue(AudioQueueSnapshot())
        onPlayback(bound.playbackState.value)
    }

    internal suspend fun pauseForRemote() { execute(AudioCommand.Pause) }

    internal suspend fun executeCoreRemote(command: CoreRemoteCommand) = core.remote(command)
    internal suspend fun handoffSongs(snapshot: github.realtvop.aonsoku.sdk.generated.PlaybackSnapshot) = core.songs(snapshot)
    internal suspend fun <T> withPlayback(action: suspend (CoreRpcClient) -> T): T = core.withClient(action)

    private fun coreDebugState(): Pair<AudioPlaybackSnapshot, AudioQueueSnapshot>? {
        val remote = _remote.value
        if (remote == null) {
            if (radioCommand != null) return null
            val playback = coreState ?: return null
            return playback.toNative() to coreQueue.copy(currentSong = playback.currentSong?.toNative())
        }
        val snapshot = remote.snapshot.snapshot
        val projected = _state.value
        return AudioPlaybackSnapshot(
            state = when {
                snapshot.isWaiting -> "buffering"
                snapshot.isPlaying -> "playing"
                else -> "paused"
            },
            songId = snapshot.songId,
            currentTimeSeconds = remote.snapshot.progressAt(SystemClock.elapsedRealtime()),
            durationSeconds = snapshot.durationSeconds,
            isPlaying = snapshot.isPlaying && !snapshot.isWaiting,
            isBuffering = snapshot.isWaiting,
            playWhenReady = snapshot.isPlaying,
            volume = _volume.value,
        ) to AudioQueueSnapshot(
            contextSongs = projected.contextSongs,
            currentIndex = projected.contextIndex,
            userQueue = projected.userQueue,
            isInUserQueue = projected.isInUserQueue,
            isShuffleActive = projected.shuffle,
            repeatMode = projected.repeat.value,
            currentSong = projected.current,
        )
    }

    private fun detach() {
        serviceJob?.cancel()
        serviceJob = null
        service?.coreDebugState = null
        service = null
        if (bindRequested && radioCommand == null && coreState != null) return
        updateLocal { PlayerState() }
        setLocalProgress(PlaybackProgress())
        _sleepTimer.value = SleepTimerState()
        if (_remote.value == null) _pendingReplacement.value = null
        sourceSongs = emptyList()
        tracked = null
    }

    // endregion

    // region Service state

    private fun onPlayback(snapshot: AudioPlaybackSnapshot) {
        val radioId = snapshot.radioId
        val current = _local.value
        val duration = snapshot.durationSeconds.takeIf { it > 0 }
            ?: current.current?.duration?.takeIf { radioId == null }
            ?: 0.0
        setLocalProgress(
            PlaybackProgress(
                position = snapshot.currentTimeSeconds.coerceAtLeast(0.0),
                duration = duration,
                buffered = snapshot.bufferedTimeSeconds,
            ),
        )
        val isLoading = snapshot.isBuffering || snapshot.state == "loading"
        updateLocal { state ->
            state.copy(
                // ExoPlayer is not playing while it waits for audio, but the
                // player still means to: Pause stays, as on the other players.
                isPlaying = snapshot.isPlaying || (isLoading && snapshot.playWhenReady),
                isLoading = isLoading,
                mediaType = if (radioId != null) MediaType.Radio else MediaType.Song,
                radio = if (radioId != null) {
                    state.radio?.takeIf { it.id == radioId }
                        ?: radioList.firstOrNull { it.id == radioId }
                } else {
                    null
                },
            )
        }
        updateHistoryTracking()
    }

    private fun onQueue(queue: AudioQueueSnapshot) {
        val previousId = _local.value.current?.id
        updateLocal { state ->
            state.copy(
                connected = true,
                current = queue.currentSong,
                contextSongs = queue.contextSongs,
                contextIndex = queue.currentIndex,
                userQueue = queue.userQueue,
                isInUserQueue = queue.isInUserQueue,
                playedUserQueueHistory = queue.playedUserQueueHistory,
                shuffle = queue.isShuffleActive,
                repeat = RepeatMode.fromValue(queue.repeatMode),
                source = queue.sourceId,
                sourceName = queue.sourceName,
            )
        }
        reconcileSourceSongs(queue)
        if (queue.currentSong?.id != previousId) onCurrentSongChanged(queue.currentSong)
        updateHistoryTracking()
    }

    /**
     * The queue can be replaced from outside this controller (handoff, remote
     * commands, restore). When that happens the remembered source no longer
     * describes it, so fall back to what the core reports.
     */
    private fun reconcileSourceSongs(queue: AudioQueueSnapshot) {
        if (queue.contextSongs.isEmpty()) {
            sourceSongs = emptyList()
            return
        }
        val known = sourceSongs.mapTo(HashSet()) { it.id }
        if (known.isEmpty() || queue.contextSongs.any { it.id !in known }) {
            sourceSongs = queue.contextSongs
        }
    }

    private fun onCurrentSongChanged(song: QueueSong?) {
        if (song == null) {
            updateLocal { it.copy(isCurrentStarred = false) }
            service?.setLikeActive(false)
            return
        }
        if (song.isCompanionPreview) {
            updateLocal { it.copy(isCurrentStarred = false) }
            service?.setLikeActive(false)
            return
        }
        scope.launch(coreJob ?: return) {
            val starred = library.localSong(song.id)?.isStarred
                ?: knownSongs.get(song.id)?.isStarred
                ?: false
            if (_local.value.current?.id == song.id) {
                updateLocal { it.copy(isCurrentStarred = starred) }
                service?.setLikeActive(starred)
            }
        }
    }

    private fun onEvent(event: AudioEvent) {
        when (event) {
            is AudioEvent.Error -> {
                Log.w(TAG, "Playback error ${event.code}: ${event.message}")
                val key = if (_local.value.isRadio) "radios.error" else "warnings.songError"
                toaster.error(strings().t(key))
            }
            is AudioEvent.RemoteCommand -> onSystemCommand(event.command)
            is AudioEvent.SleepTimerFired -> _sleepTimer.value = SleepTimerState()
            is AudioEvent.SystemVolumeChanged -> setLocalVolume(event.volume)
            else -> Unit
        }
    }

    /**
     * Commands from the notification, lock screen, or headset that the
     * service cannot complete on its own.
     */
    private fun onSystemCommand(command: String) {
        when (command) {
            "like" -> toggleCurrentLike()
            "shuffle" -> toggleShuffle()
            "togglePlayPause" -> togglePlayPause()
        }
    }

    // endregion

    // region Transport

    fun play() {
        if (sendRemote(RemoteCommand.Play)) {
            setRemotePlaying(true)
            return
        }
        run(AudioCommand.Play)
    }

    fun pause() {
        if (sendRemote(RemoteCommand.Pause)) {
            setRemotePlaying(false)
            return
        }
        pauseLocal()
    }

    /** Pauses this device, also while another one is controlled. */
    fun pauseLocal() = run(AudioCommand.Pause)

    fun togglePlayPause() {
        _remote.value?.let { remote ->
            sendRemote(RemoteCommand.TogglePlayPause)
            setRemotePlaying(!remote.snapshot.snapshot.isPlaying)
            return
        }
        if (!_local.value.hasMedia) return
        run(AudioCommand.TogglePlayPause)
    }

    fun next() {
        if (sendRemote(RemoteCommand.Next)) return
        if (_local.value.isRadio) return
        run(AudioCommand.Next)
    }

    fun previous() {
        if (sendRemote(RemoteCommand.Previous)) return
        if (_local.value.isRadio) return
        run(AudioCommand.Previous)
    }

    fun seek(seconds: Double) {
        val position = seconds.coerceAtLeast(0.0)
        if (sendRemote(RemoteCommand.Seek(position))) {
            updateRemote { it.copy(snapshot = it.snapshot.carriedTo(position = position)) }
            return
        }
        if (_local.value.isRadio) return
        setLocalProgress(_localProgress.value.copy(position = position))
        run(AudioCommand.Seek(seconds))
    }

    fun setVolume(value: Double) {
        val clamped = value.coerceIn(0.0, 1.0)
        if (sendRemote(RemoteCommand.SetVolume(clamped))) {
            _volume.value = clamped
            updateRemote {
                it.copy(snapshot = it.snapshot.copy(snapshot = it.snapshot.snapshot.copy(volume = clamped)))
            }
            return
        }
        service?.let { setLocalVolume(it.setSystemVolume(clamped)) }
    }

    // endregion

    // region Songs the server is needed for

    /**
     * Whether [songId] can start now: while the server cannot be reached, only
     * a song kept on the device can. A controlled device decides for itself,
     * and previews come from the Companion Server.
     */
    fun isSongAvailable(songId: String): Boolean =
        network.online || _remote.value != null || CompanionPreviewIds.isPreviewId(songId) ||
            songId in offline.cached.value

    /** [isSongAvailable] as it changes. */
    fun songAvailability(songId: String): Flow<Boolean> =
        combine(network.isOnline, _remote, offline.cached) { _, _, _ -> isSongAvailable(songId) }
            .distinctUntilChanged()

    /** Says so when [songId] cannot start now; false when it can. */
    fun refuseUnavailable(songId: String): Boolean {
        if (isSongAvailable(songId)) return false
        toaster.info(strings().t("offline.songUnavailable"))
        return true
    }

    /**
     * Where a list starts that was to start at [start]: there, or while the
     * server cannot be reached at the next song that is kept. Null, with a
     * message, when none is.
     */
    private fun availableStart(songs: List<QueueSong>, start: Int): Int? {
        val index = (songs.indices.drop(start) + (0 until start)).firstOrNull { isSongAvailable(songs[it].id) }
        if (index == null) toaster.info(strings().t("offline.songUnavailable"))
        return index
    }

    // endregion

    // region Starting playback

    /**
     * Plays [songs] starting at [index] (a random start when shuffling with a
     * null index). Asks before discarding manually queued songs.
     */
    fun playSongs(
        songs: List<Song>,
        index: Int? = 0,
        shuffle: Boolean = false,
        source: QueueSource? = null,
        sourceName: String? = null,
        bypassConfirmation: Boolean = false,
    ) {
        if (songs.any { it.isCompanionPreview }) {
            playCompanionPreviews(songs, index, sourceName, shuffle, bypassConfirmation)
            return
        }
        if (songs.isEmpty()) return
        remember(songs)
        val queueSongs = songs.map { it.toQueueSong(usesAlbumCover(it.albumId)) }
        val start = when {
            index != null -> index
            shuffle -> QueuePlanner.pickStartIndex(queueSongs, shuffleStartHistory, shuffleSkip(source))
            else -> 0
        }.coerceIn(0, queueSongs.lastIndex)

        _remote.value?.let { remote ->
            playRemotely(remote, queueSongs, start, shuffle, source, sourceName, bypassConfirmation)
            return
        }

        val current = _local.value
        val sameContext = !shuffle &&
            !current.isRadio &&
            !current.isInUserQueue &&
            !current.shuffle &&
            current.current?.id == queueSongs[start].id &&
            current.source == source?.toSourceId() &&
            sourceSongs.size == queueSongs.size &&
            sourceSongs.indices.all { sourceSongs[it].id == queueSongs[it].id }
        if (sameContext) {
            play()
            return
        }

        val available = availableStart(queueSongs, start) ?: return
        val request = ReplacementRequest(queueSongs, available, shuffle, source, sourceName)
        if (!bypassConfirmation && needsConfirmation()) {
            _pendingReplacement.value = request
            return
        }
        startQueue(request)
    }

    fun playSong(song: Song) {
        if (song.isCompanionPreview) {
            playCompanionPreviews(listOf(song), 0, null)
            return
        }
        _remote.value?.let { remote ->
            remember(listOf(song))
            val snapshot = remote.snapshot.snapshot
            if (snapshot.songId == song.id) {
                play()
                return
            }
            val request = ReplacementRequest(
                songs = listOf(song.toQueueSong(usesAlbumCover(song.albumId))),
                index = 0,
                shuffle = false,
                source = null,
                sourceName = null,
                targetDeviceId = remote.deviceId,
                single = true,
            )
            if (needsConfirmation(snapshot)) {
                _pendingReplacement.value = request
            } else {
                sendRemote(RemoteCommand.PlaySong(song.id))
            }
            return
        }
        val current = _local.value
        if (!current.isRadio && current.current?.id == song.id) {
            play()
            return
        }
        playSongs(listOf(song), 0)
    }

    private fun needsConfirmation(): Boolean {
        val current = _local.value
        return QueuePlanner.shouldConfirmReplacement(
            isPlaying = current.isPlaying,
            userQueueSize = current.userQueue.size,
            isInUserQueue = current.isInUserQueue,
        )
    }

    /** The same question, about what the controlled device plays. */
    private fun needsConfirmation(snapshot: PlaybackSnapshot): Boolean =
        QueuePlanner.shouldConfirmReplacement(
            isPlaying = snapshot.isPlaying,
            userQueueSize = snapshot.userQueue.size,
            isInUserQueue = snapshot.inUserQueue,
        )

    /** Resolves the pending request: replace the queue, or queue it up next. */
    fun confirmReplacement(replaceQueue: Boolean) {
        val request = _pendingReplacement.value ?: return
        _pendingReplacement.value = null
        // Asked about another playback target than the current one.
        if (request.targetDeviceId != _remote.value?.deviceId) return
        if (request.targetDeviceId != null) {
            when {
                !replaceQueue -> sendRemote(
                    RemoteCommand.AddToQueueNext(
                        QueuePlanner.replacementPlayNext(
                            request.songs, request.index, request.shuffle, shuffleSkip(request.source),
                        ).map { it.id },
                    ),
                )
                request.single -> sendRemote(RemoteCommand.PlaySong(request.songs[request.index].id))
                else -> startRemoteQueue(request)
            }
            return
        }
        if (replaceQueue) {
            startQueue(request)
        } else {
            enqueue(
                QueuePlanner.replacementPlayNext(
                    request.songs, request.index, request.shuffle, shuffleSkip(request.source),
                ),
                "next",
            )
        }
    }

    fun dismissReplacement() {
        _pendingReplacement.value = null
    }

    private fun startQueue(request: ReplacementRequest) {
        sourceSongs = request.songs
        val shuffle = request.shuffle && request.songs.size > 1
        if (shuffle) {
            shuffleStartHistory = QueuePlanner.pushStartHistory(
                shuffleStartHistory, request.songs[request.index].id, request.songs.size,
            )
        }
        scope.launch(coreJob ?: return) {
            val started = execute(AudioCommand.SetContextQueue(
                request.songs, request.index, true, null, request.source?.toSourceId(),
                request.sourceName, _local.value.repeat.value,
            ))
            if (started && shuffle) execute(AudioCommand.SetShuffle(true))
        }
    }

    /**
     * Plays the songs of a Companion page as the queue, from [index] (a
     * random start when shuffling with a null index), named [title]:
     * previews ([Song.isCompanionPreview]) and the library's own songs may
     * mix. The standard replacement confirmation asks first when queued
     * songs would go. On the song already current it pauses or resumes
     * instead. Previews play on this device only: controlling another device
     * ends first.
     */
    fun playCompanionPreviews(
        songs: List<Song>,
        index: Int?,
        title: String?,
        shuffle: Boolean = false,
        bypassConfirmation: Boolean = false,
    ) {
        if (songs.isEmpty() || (index != null && index !in songs.indices) || !playsHere(songs)) return
        val current = _local.value
        if (_remote.value == null && index != null && !shuffle && !current.isRadio &&
            current.current?.id == songs[index].id
        ) {
            togglePlayPause()
            return
        }
        if (songs.none { it.isCompanionPreview }) {
            playSongs(songs, index, shuffle, sourceName = title, bypassConfirmation = bypassConfirmation)
            return
        }
        remember(songs)
        val queueSongs = songs.map { it.toQueueSong(usesAlbumCover(it.albumId)) }
        val start = when {
            index != null -> index
            shuffle -> QueuePlanner.pickStartIndex(queueSongs, shuffleStartHistory, shuffleSkip(null))
            else -> 0
        }.coerceIn(0, queueSongs.lastIndex)
        val request = ReplacementRequest(
            songs = queueSongs,
            index = availableStart(queueSongs, start) ?: return,
            shuffle = shuffle,
            source = null,
            sourceName = title,
        )
        if (!bypassConfirmation && needsConfirmation()) {
            _pendingReplacement.value = request
            return
        }
        startQueue(request)
    }

    /**
     * Previews only play on this device: with one in [songs], controlling
     * another device ends. False when that did not work.
     */
    private fun playsHere(songs: List<Song>): Boolean {
        if (_remote.value == null || songs.none { it.isCompanionPreview }) return true
        stopControlling?.invoke() ?: hideRemote()
        return _remote.value == null
    }

    /** Plays [list] from the song of [songId] (see the other overload). */
    fun playCompanionPreviews(list: CompanionPreviewList, songId: String) {
        val index = list.indexOf(songId)
        if (index >= 0) playCompanionPreviews(list.songs, index, list.title)
    }

    /**
     * Adds Companion previews to the end of the playing list, keeping the
     * current song: a station refilling itself. Only on this device, and
     * only while something plays from a list.
     */
    fun appendCompanionPreviews(songs: List<Song>) {
        if (_remote.value != null || _local.value.isRadio) return
        val previews = songs.filter { it.isCompanionPreview }
        if (previews.isEmpty()) return
        remember(previews)
        scope.launch(coreJob ?: return) {
            runSuspendCatching { core.appendToContext(previews.map { it.toQueueSong() }) }
                .onFailure { Log.w(TAG, "Could not append previews", it) }
        }
    }

    fun playRadio(radios: List<Radio>, index: Int) {
        // Radio stations play here only, as on the web.
        if (_remote.value != null) return
        val radio = radios.getOrNull(index) ?: return
        val current = _local.value
        if (current.isRadio && current.radio?.id == radio.id) {
            play()
            return
        }
        radioList = radios
        sourceSongs = emptyList()
        updateLocal { it.copy(radio = radio, mediaType = MediaType.Radio) }
        run(
            AudioCommand.PlayRadio(
                radioId = radio.id,
                name = radio.name,
                streamUrl = radio.streamUrl,
                subtitle = strings().t("radios.label"),
            ),
        )
    }

    /** Stops playback and empties the queue; does nothing to a controlled device. */
    fun clear() {
        if (_remote.value != null) return
        clearLocal()
    }

    private fun clearLocal() {
        _pendingReplacement.value = null
        radioList = emptyList()
        sourceSongs = emptyList()
        cancelSleepTimer()
        run(AudioCommand.ClearPlayback)
    }

    // endregion

    // region Queue edits

    fun playFromContext(index: Int) {
        _remote.value?.let { remote ->
            sendRemote(RemoteCommand.PlayAtIndex(remote.snapshot.snapshot.contextQueue, index))
            return
        }
        run(AudioCommand.PlayAtIndex(index, null))
    }

    fun playFromUserQueue(index: Int) {
        _remote.value?.let { remote ->
            val snapshot = remote.snapshot.snapshot
            sendRemote(
                RemoteCommand.PlayAtIndex(
                    snapshot.contextQueue + snapshot.userQueue,
                    snapshot.contextQueue.size + index,
                ),
            )
            return
        }
        run(AudioCommand.PlayUserQueueAt(index))
    }

    /** Plays [song] from the play history. Another device may have sent little more of it than its names. */
    fun playFromHistory(song: Song) {
        if (song.suffix != null || song.isCompanionPreview || _remote.value != null) return playNow(song)
        scope.launch {
            playNow(runSuspendCatching { library.songsByIds(listOf(song.id))[song.id] }.getOrNull() ?: song)
        }
    }

    /** Selects [song] from play history while keeping the queue and playback intent. */
    private fun playNow(song: Song) {
        if (!playsHere(listOf(song))) return
        if (_remote.value != null) {
            remember(listOf(song))
            sendRemote(RemoteCommand.AddToQueueNext(listOf(song.id)))
            sendRemote(RemoteCommand.Next)
            return
        }
        val current = _local.value
        if (!current.hasMedia || current.isRadio) {
            playSongs(listOf(song), 0, bypassConfirmation = true)
            return
        }
        if (refuseUnavailable(song.id)) return
        remember(listOf(song))
        val queueSong = song.toQueueSong(usesAlbumCover(song.albumId))
        scope.launch(coreJob ?: return) {
            if (execute(AudioCommand.AddToUserQueue(listOf(queueSong), "next"))) {
                val index = if (_local.value.isInUserQueue) 1 else 0
                execute(AudioCommand.PlayUserQueueAt(index))
            }
        }
    }

    fun addToQueueNext(songs: List<Song>) = addToQueue(songs, "next")

    fun addToQueueLast(songs: List<Song>) = addToQueue(songs, "last")

    private fun addToQueue(songs: List<Song>, position: String) {
        if (songs.isEmpty() || !playsHere(songs)) return
        remember(songs)
        val ids = songs.map { it.id }
        val command = if (position == "next") {
            RemoteCommand.AddToQueueNext(ids)
        } else {
            RemoteCommand.AddToQueueLast(ids)
        }
        if (sendRemote(command)) return
        if (!_local.value.hasMedia || _local.value.isRadio) {
            playSongs(songs, 0, bypassConfirmation = true)
            return
        }
        enqueue(songs.map { it.toQueueSong(usesAlbumCover(it.albumId)) }, position)
    }

    private fun enqueue(songs: List<QueueSong>, position: String) {
        if (songs.isEmpty()) return
        run(AudioCommand.AddToUserQueue(songs, position))
    }

    // Removing and moving songs of a controlled device's queue is not offered,
    // as on the web: the protocol addresses songs by id, not by position.

    fun removeFromUserQueue(index: Int) {
        if (_remote.value != null) return
        run(AudioCommand.RemoveFromUserQueue(listOf(index)))
    }

    fun removeFromContext(index: Int) {
        if (_remote.value != null) return
        val current = _local.value
        val removed = current.contextSongs.getOrNull(index) ?: return
        val (songs, nextIndex) = QueuePlanner.removeFromContext(
            songs = current.contextSongs,
            currentIndex = current.contextIndex,
            isInUserQueue = current.isInUserQueue,
            removedIndex = index,
        ) ?: return
        sourceSongs = sourceSongs.filterNot { it.id == removed.id }
        run(AudioCommand.UpdateContextQueue(songs, nextIndex))
    }

    fun reorderUserQueue(fromIndex: Int, toIndex: Int) {
        if (_remote.value != null) return
        run(AudioCommand.ReorderUserQueue(fromIndex, toIndex))
    }

    fun reorderContext(fromIndex: Int, toIndex: Int) {
        if (_remote.value != null) return
        run(AudioCommand.ReorderContextQueue(fromIndex, toIndex))
    }

    fun clearUserQueue() {
        if (sendRemote(RemoteCommand.ClearQueue)) return
        run(AudioCommand.ClearUserQueue)
    }

    // endregion

    // region Shuffle and repeat

    fun toggleShuffle() {
        _remote.value?.let { remote ->
            sendRemote(RemoteCommand.SetShuffle(!remote.snapshot.snapshot.shuffle))
            return
        }
        val current = _local.value
        if (current.isRadio || current.contextSongs.isEmpty()) return
        setShuffle(!current.shuffle)
    }

    fun setShuffle(enabled: Boolean) {
        if (sendRemote(RemoteCommand.SetShuffle(enabled))) return
        if (_local.value.shuffle != enabled) run(AudioCommand.SetShuffle(enabled))
    }

    fun cycleRepeat() = setRepeat(_state.value.repeat.next())

    fun setRepeat(mode: RepeatMode) {
        if (sendRemote(RemoteCommand.SetRepeat(mode.value))) return
        if (_local.value.repeat != mode) run(AudioCommand.SetRepeat(mode.value))
    }

    // endregion

    // region Likes

    fun toggleCurrentLike() {
        _remote.value?.let { remote ->
            val songId = remote.snapshot.snapshot.songId.takeIf(String::isNotEmpty) ?: return
            // The controlled device stars it; shown here until its library says so.
            sendRemote(RemoteCommand.ToggleLike)
            remoteLikes[songId] = !_state.value.isCurrentStarred
            publishRemote()
            return
        }
        val current = _local.value
        val queueSong = current.current?.takeIf { !it.isCompanionPreview } ?: return
        setSongStarred(songFor(queueSong), !current.isCurrentStarred)
    }

    /** Stars or unstars [song] on the server and locally, optimistically. */
    fun setSongStarred(song: Song, starred: Boolean, onResult: (Boolean) -> Unit = {}) {
        if (song.isCompanionPreview) return
        val isCurrent = _local.value.current?.id == song.id
        if (isCurrent) applyCurrentStarred(starred)
        scope.launch {
            val succeeded = runSuspendCatching { library.setSongStarred(song, starred) }.isSuccess
            if (!succeeded) {
                if (_local.value.current?.id == song.id) applyCurrentStarred(!starred)
                toaster.error(strings().t("toast.server.error"))
            } else {
                knownSongs.get(song.id)?.let { known ->
                    knownSongs.put(
                        song.id,
                        known.copy(
                            starred = if (starred) {
                                formatIsoTimestamp(System.currentTimeMillis())
                            } else {
                                null
                            },
                        ),
                    )
                }
            }
            onResult(succeeded)
        }
    }

    private fun applyCurrentStarred(starred: Boolean) {
        updateLocal { it.copy(isCurrentStarred = starred) }
        service?.setLikeActive(starred)
    }

    // endregion

    // region Sleep timer

    fun startSleepTimer(seconds: Int) {
        _sleepTimer.value = SleepTimerState(
            active = true,
            endsAtMillis = System.currentTimeMillis() + seconds * 1000L,
        )
        run(AudioCommand.SetSleepTimer(seconds.toDouble(), "duration"))
    }

    fun startEndOfTrackTimer() {
        _sleepTimer.value = SleepTimerState(active = true, endOfTrack = true)
        run(AudioCommand.SetSleepTimer(0.0, "endOfTrack"))
    }

    fun cancelSleepTimer() {
        if (!_sleepTimer.value.active) return
        _sleepTimer.value = SleepTimerState()
        run(AudioCommand.CancelSleepTimer)
    }

    // endregion

    // region Song metadata and history

    /** Full metadata for a queue entry when it is known, otherwise a minimal song. */
    fun songFor(queueSong: QueueSong): Song = knownSongs.get(queueSong.id) ?: queueSong.toSong()

    fun remember(songs: List<Song>) {
        for (song in songs) knownSongs.put(song.id, song)
    }

    /** Whether a song of [albumId] is queued with the album cover. */
    private fun usesAlbumCover(albumId: String?): Boolean =
        settings.current.usesAlbumCover(albumId, trackCoverAlbumIds.value)

    /** The songs a shuffle of a list started from [source] leaves out. */
    private fun shuffleSkip(source: QueueSource?): (QueueSong) -> Boolean {
        if (!QueuePlanner.shuffleSkipApplies(source, settings.current.shuffleSkipInPlaylists)) return { false }
        return { shuffleExclusions.isMarked(it.id, it.albumId) }
    }

    private fun updateHistoryTracking() {
        val current = _local.value
        // A source's song is remembered like the library's; a run's file and
        // one of the music folder are not, as they are gone or renamed soon.
        val song = current.current?.takeIf {
            !current.isRadio && (!it.isCompanionPreview || CompanionPreviewIds.item(it.id) != null)
        }
        val now = SystemClock.elapsedRealtime()
        val active = tracked
        // Only time with audio counts, not the time spent waiting for it.
        val playing = current.isPlaying && !current.isLoading

        if (active != null && active.song.id != song?.id) {
            finishTracking(active, now)
            tracked = null
        }
        if (song == null) return

        val entry = tracked
        if (entry == null) {
            if (playing) tracked = TrackedPlay(song, startedAt = System.currentTimeMillis(), playingSince = now)
            return
        }
        if (playing && entry.playingSince == null) {
            entry.playingSince = now
        } else if (!playing && entry.playingSince != null) {
            entry.accumulatedMs += now - (entry.playingSince ?: now)
            entry.playingSince = null
        }
        // Long listens are recorded while they are still playing.
        if (!entry.recorded && entry.playedMs(now) >= MIN_HISTORY_PLAY_MS) {
            entry.recorded = true
            recordHistory(entry)
        }
    }

    private fun finishTracking(entry: TrackedPlay, now: Long) {
        if (!entry.recorded && entry.playedMs(now) >= MIN_HISTORY_PLAY_MS) {
            entry.recorded = true
            recordHistory(entry)
        }
    }

    private fun recordHistory(entry: TrackedPlay) = history.record(songFor(entry.song), entry.startedAt)

    // endregion

    // region Remote control

    /**
     * Shows [playback] instead of this device's own and sends what the user
     * does to it through [send]. Called again with every new snapshot.
     */
    fun showRemote(playback: RemotePlayback, send: (RemoteCommand) -> Unit) {
        if (_remote.value?.deviceId != playback.deviceId) {
            // A question asked about another playback target no longer applies.
            _pendingReplacement.value = null
            remoteLikes.clear()
            unknownRemoteSongs.clear()
        }
        remoteSend = send
        _remote.value = playback
        lookUpRemoteSongs()
        publishRemote()
    }

    /** Back to the playback of this device. */
    fun hideRemote() {
        if (_remote.value == null) return
        _remote.value = null
        remoteSend = null
        remoteTicker?.cancel()
        remoteLookup?.cancel()
        remoteLikes.clear()
        _pendingReplacement.value = null
        _state.value = _local.value
        _progress.value = _localProgress.value
        _volume.value = _localVolume.value
    }

    /** Sends [command] to the controlled device; false when there is none. */
    private fun sendRemote(command: RemoteCommand): Boolean {
        val send = remoteSend ?: return false
        if (_remote.value == null) return false
        send(command)
        return true
    }

    /** What the web player sends to start a list on another device (`sendSongListRemote`). */
    private fun playRemotely(
        remote: RemotePlayback,
        songs: List<QueueSong>,
        start: Int,
        shuffle: Boolean,
        source: QueueSource?,
        sourceName: String?,
        bypassConfirmation: Boolean,
    ) {
        val snapshot = remote.snapshot.snapshot
        val remoteContext = snapshot.contextQueue.drop(snapshot.contextIndex ?: 0)
        val requested = songs.drop(start).map { it.id }
        val sameContext = !snapshot.inUserQueue &&
            !snapshot.shuffle &&
            snapshot.songId == songs[start].id &&
            snapshot.sourceId == source?.let { "${it.type}:${it.id}" } &&
            remoteContext == requested
        if (!shuffle && sameContext) {
            play()
            return
        }
        val request = ReplacementRequest(
            songs = songs,
            index = start,
            shuffle = shuffle,
            source = source,
            sourceName = sourceName,
            targetDeviceId = remote.deviceId,
        )
        if (!bypassConfirmation && needsConfirmation(snapshot)) {
            _pendingReplacement.value = request
            return
        }
        startRemoteQueue(request)
    }

    private fun startRemoteQueue(request: ReplacementRequest) {
        val source = request.source
        when (source?.type) {
            "album" -> sendRemote(RemoteCommand.PlayAlbum(source.id, request.index, request.shuffle))
            "playlist" -> sendRemote(RemoteCommand.PlayPlaylist(source.id, request.index, request.shuffle))
            else -> {
                val ids = request.songs.map { it.id }
                sendRemote(RemoteCommand.PlayAtIndex(ids, request.index))
                if (request.shuffle) sendRemote(RemoteCommand.SetShuffle(true))
            }
        }
        setRemotePlaying(true)
    }

    /** Shows the controlled device as playing or paused until it reports back. */
    private fun setRemotePlaying(playing: Boolean) {
        updateRemote { it.copy(snapshot = it.snapshot.carriedTo(isPlaying = playing)) }
    }

    private fun updateRemote(transform: (RemotePlayback) -> RemotePlayback) {
        val current = _remote.value ?: return
        _remote.value = transform(current)
        publishRemote()
    }

    /** The remote device's playback in the shape the screens read. */
    private fun publishRemote() {
        val remote = _remote.value ?: return
        val snapshot = remote.snapshot.snapshot
        val songs = HashMap<String, QueueSong>()
        fun song(id: String): QueueSong = songs.getOrPut(id) {
            remoteSongs[id]?.let { it.toQueueSong(usesAlbumCover(it.albumId)) } ?: unknownSong(
                id = id,
                duration = if (id == snapshot.songId) snapshot.durationSeconds else 0.0,
                looking = id !in unknownRemoteSongs,
            )
        }
        val songId = snapshot.songId.takeIf(String::isNotEmpty)
        _state.value = PlayerState(
            connected = true,
            current = songId?.let(::song),
            isPlaying = snapshot.isPlaying,
            shuffle = snapshot.shuffle,
            repeat = RepeatMode.fromValue(snapshot.repeat),
            contextSongs = snapshot.contextQueue.map(::song),
            contextIndex = (snapshot.contextIndex ?: 0).coerceAtLeast(0),
            userQueue = snapshot.userQueue.map(::song),
            isInUserQueue = snapshot.inUserQueue,
            playedUserQueueHistory = snapshot.restorePrevious.map(::song),
            source = snapshot.sourceId?.let(::decodeSource),
            sourceName = snapshot.sourceName,
            isCurrentStarred = songId?.let { remoteLikes[it] ?: remoteSongs[it]?.isStarred } ?: false,
            remoteDevice = remote.deviceName,
        )
        snapshot.volume?.let { _volume.value = it.coerceIn(0.0, 1.0) }
        publishRemoteProgress()
        if (snapshot.isPlaying) {
            if (remoteTicker?.isActive != true) {
                remoteTicker = scope.launch {
                    while (true) {
                        delay(REMOTE_PROGRESS_INTERVAL_MS)
                        publishRemoteProgress()
                    }
                }
            }
        } else {
            remoteTicker?.cancel()
        }
    }

    private fun publishRemoteProgress() {
        val remote = _remote.value ?: return
        _progress.value = PlaybackProgress(
            position = remote.snapshot.progressAt(SystemClock.elapsedRealtime()),
            duration = remote.snapshot.snapshot.durationSeconds.coerceAtLeast(0.0),
        )
    }

    /** Finds the songs the controlled device names, in the library or on the server. */
    private fun lookUpRemoteSongs() {
        if (remoteLookup?.isActive == true) return
        val snapshot = _remote.value?.snapshot?.snapshot ?: return
        val wanted = (
            listOf(snapshot.songId) + snapshot.contextQueue + snapshot.userQueue +
                snapshot.restorePrevious
            )
            .filter { it.isNotEmpty() && it !in remoteSongs && it !in unknownRemoteSongs }
            .distinct()
        if (wanted.isEmpty()) return
        remoteLookup = scope.launch {
            val found = runSuspendCatching { library.songsByIds(wanted) }.getOrNull() ?: return@launch
            remoteSongs.putAll(found)
            remember(found.values.toList())
            unknownRemoteSongs.addAll(wanted.filterNot { it in found })
            publishRemote()
            // A snapshot that arrived meanwhile may name other songs.
            remoteLookup = null
            lookUpRemoteSongs()
        }
    }

    private fun unknownSong(id: String, duration: Double, looking: Boolean) = QueueSong(
        id = id,
        title = strings().t(
            if (looking) {
                "settings.crossDevice.playback.fetchingSong"
            } else {
                "settings.crossDevice.playback.unknownTrack"
            },
        ),
        artist = "",
        artistId = null,
        album = "",
        albumId = null,
        duration = duration,
        coverArtId = null,
        streamUrl = "",
        cachedFileUri = null,
    )

    /** A source in the "type:id" form of the protocol. */
    private fun decodeSource(raw: String): QueueSourceId? {
        val separator = raw.indexOf(':')
        if (separator <= 0 || separator == raw.lastIndex) return null
        return QueueSourceId(raw.substring(0, separator), raw.substring(separator + 1))
    }

    // endregion

    private fun updateLocal(transform: (PlayerState) -> PlayerState) {
        _local.update(transform)
        if (_remote.value == null) _state.value = _local.value
    }

    private fun setLocalProgress(progress: PlaybackProgress) {
        _localProgress.value = progress
        if (_remote.value == null) _progress.value = progress
    }

    private fun setLocalVolume(volume: Double) {
        _localVolume.value = volume
        if (_remote.value == null) _volume.value = volume
    }

    private fun run(command: AudioCommand) {
        coreJob?.let { job ->
            scope.launch(job) { execute(command) }
            return
        }
        // The cached display shows before the core starts: run once it has.
        if (!_local.value.hasMedia) return
        scope.launch {
            withTimeoutOrNull(CORE_START_WAIT_MS) { coreStarted.first { it } } ?: return@launch
            coreJob?.let { job -> scope.launch(job) { execute(command) } }
        }
    }

    private suspend fun execute(command: AudioCommand): Boolean {
        return runSuspendCatching {
            when {
                command is AudioCommand.PlayRadio -> core.withClient { rpc ->
                    rpc.playback.stop()
                    startRadio(command)
                }
                radioCommand != null && (command == AudioCommand.Play || command == AudioCommand.Pause ||
                    command == AudioCommand.TogglePlayPause ||
                    command is AudioCommand.SetSleepTimer || command == AudioCommand.CancelSleepTimer) ->
                    core.withClient {
                        val result = checkNotNull(service).execute(command)
                        if (result is AudioCommandResult.Failure) error(result.message)
                    }
                else -> core.execute(command)
            }
        }.onFailure { Log.w(TAG, "Audio command failed: ${command.javaClass.simpleName}", it) }.isSuccess
    }

    private fun ReplayGainSettings.toConfig() = CoreReplayGain(
        defaultGainDb = defaultGain.toDouble(),
        mode = when {
            !enabled -> ReplayGainMode.Off
            type == ReplayGainType.Album -> ReplayGainMode.Album
            else -> ReplayGainMode.Track
        },
        preAmpDb = preAmp.toDouble(),
    )

    private class TrackedPlay(
        val song: QueueSong,
        /** When it started, by the clock. */
        val startedAt: Long,
        var accumulatedMs: Long = 0,
        var playingSince: Long? = null,
        var recorded: Boolean = false,
    ) {
        fun playedMs(now: Long): Long = accumulatedMs + (playingSince?.let { now - it } ?: 0)
    }

    private companion object {
        const val TAG = "PlayerController"
        const val MIN_HISTORY_PLAY_MS = 10_000L
        const val KNOWN_SONGS_CAPACITY = 2_000
        const val REMOTE_PROGRESS_INTERVAL_MS = 250L
        const val DISPLAY_KEY = "player.display.v1"
        const val CORE_START_WAIT_MS = 15_000L
    }
}
