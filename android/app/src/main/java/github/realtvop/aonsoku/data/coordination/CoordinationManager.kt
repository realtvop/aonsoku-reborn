package github.realtvop.aonsoku.data.coordination

import android.content.Context
import android.os.Build
import android.os.SystemClock
import android.provider.Settings
import android.util.Log
import github.realtvop.aonsoku.BuildConfig
import github.realtvop.aonsoku.data.NetworkMonitor
import github.realtvop.aonsoku.data.companion.isCompanionPreview
import github.realtvop.aonsoku.data.runSuspendCatching
import github.realtvop.aonsoku.i18n.Translations
import github.realtvop.aonsoku.player.PlayerController
import github.realtvop.aonsoku.player.RemotePlayback
import github.realtvop.aonsoku.player.toNative
import github.realtvop.aonsoku.plugins.audio.AudioQueueSnapshot
import github.realtvop.aonsoku.plugins.core.CoreRuntimeBridge
import github.realtvop.aonsoku.session.SessionManager
import github.realtvop.aonsoku.ui.components.Toaster
import github.realtvop.aonsoku.sdk.generated.*
import github.realtvop.aonsoku.sdk.generated.CoordinationState as CoreState
import github.realtvop.aonsoku.sdk.generated.PlaybackSnapshot as CoreSnapshot
import github.realtvop.aonsoku.sdk.generated.RemoteCommand as CoreCommand
import kotlinx.coroutines.CompletableDeferred
import kotlinx.coroutines.CoroutineScope
import kotlinx.coroutines.CoroutineStart
import kotlinx.coroutines.Job
import kotlinx.coroutines.cancelAndJoin
import kotlinx.coroutines.delay
import kotlinx.coroutines.flow.MutableStateFlow
import kotlinx.coroutines.flow.StateFlow
import kotlinx.coroutines.flow.asStateFlow
import kotlinx.coroutines.flow.combine
import kotlinx.coroutines.flow.distinctUntilChanged
import kotlinx.coroutines.flow.first
import kotlinx.coroutines.flow.map
import kotlinx.coroutines.flow.update
import kotlinx.coroutines.launch
import kotlinx.coroutines.sync.Mutex
import kotlinx.coroutines.sync.withLock
import kotlinx.coroutines.withTimeout
import kotlinx.serialization.KSerializer
import kotlinx.serialization.json.JsonArray
import kotlinx.serialization.json.JsonPrimitive

/** What the app knows about cross-device coordination. */
data class CoordinationState(
    val serverUrl: String = "",
    val identityUrl: String = "",
    /** Set once this device is registered on the coordination server. */
    val deviceId: String? = null,
    val connection: CoordinationConnection = CoordinationConnection.Disconnected,
    val devices: List<DeviceDto> = emptyList(),
    /** When the device list last arrived. */
    val lastSyncAt: Long? = null,
    val error: String? = null,
    val rejectedSavedConfig: Boolean = false,
    /** The latest snapshot of each device that published one. */
    val snapshots: Map<String, DeviceSnapshot> = emptyMap(),
    val controlledDeviceId: String? = null,
) {
    val isRegistered: Boolean get() = deviceId != null

    val isConnected: Boolean get() = connection == CoordinationConnection.Connected
}

enum class HandoffPhase { Prepare, Committed }

/** The handoff this device asked for, and the one waiting for the user's consent. */
data class HandoffState(
    val phase: HandoffPhase? = null,
    val error: String? = null,
    /** A device whose playback is to continue here once the user agrees. */
    val pendingDeviceId: String? = null,
)

/** Projects the account's unified coordination state and executes native playback effects. */
class CoordinationManager(
    private val context: Context,
    private val bridge: suspend () -> CoreRuntimeBridge,
    private val player: PlayerController,
    private val network: NetworkMonitor,
    private val toaster: Toaster,
    private val strings: () -> Translations,
    private val scope: CoroutineScope,
    private val importLegacy: suspend (CoreRuntimeBridge, AccountScope) -> CoordinationConnectInput?,
    private val retireLegacy: (AccountScope) -> Unit,
    private val showSystemMedia: suspend (DeviceSnapshot?, (HostSystemMediaCommand) -> Unit) -> Unit,
) {
    private val _state = MutableStateFlow(CoordinationState())
    private val _handoff = MutableStateFlow(HandoffState())
    val state: StateFlow<CoordinationState> = _state.asStateFlow()
    val handoff: StateFlow<HandoffState> = _handoff.asStateFlow()

    private val preferences = context.getSharedPreferences("core_coordination", Context.MODE_PRIVATE)

    init {
        // Companion previews play here only: playing them ends remote control.
        player.stopControlling = { exitRemoteControl() }
    }
    private val operations = Mutex()
    private val commands = Mutex()
    private var controlReady: Job? = null
    private var ready = CompletableDeferred<Unit>()
    private var session: Job? = null
    private var client: CoordinationClient? = null
    private var owner: AccountScope? = null
    private val configKey get() = owner?.let { accountParts(it.primaryServerUrl, it.username) }
    private var input: CoordinationConnectInput? = null
    private var pending: PendingHandoff? = null
    private var handoffClear: Job? = null
    private var snapshotJob: Job? = null

    private data class PendingHandoff(
        val id: String,
        val rollback: CoreSnapshot?,
        val target: Boolean,
        var songs: List<QueueSong>? = null,
        var restoreRadio: (suspend () -> Unit)? = null,
    )

    fun start() {
        if (session?.isActive == true) return
        ready = CompletableDeferred()
        val starting = ready
        session = scope.launch {
            val runtime = bridge()
            val rpc = runtime.client
            val account = checkNotNull((rpc.session.getState() as? SessionState.SignedIn)?.session?.account)
            val coordination = rpc.coordination
            client = coordination
            launch(start = CoroutineStart.UNDISPATCHED) {
                coordination.watchEvents().collect { handleEvent(it, coordination) }
            }
            launch { coordination.watchState().collect { apply(it) } }
            launch {
                combine(
                    rpc.playback.watchState(),
                    player.local.map { it.isRadio }.distinctUntilChanged(),
                    state.map { it.isConnected }.distinctUntilChanged(),
                    player.holdsCompanionPreview,
                ) { playback, radio, connected, preview -> SnapshotInputs(playback, radio, connected, preview) }
                    .collect { (playback, radio, connected, preview) ->
                        runSuspendCatching {
                            if (playback.currentSong == null || radio || preview) {
                                coordination.withdrawSnapshot()
                            } else if (connected && pending == null) {
                                val snapshot = rpc.playback.exportHandoffSnapshot()
                                // The core exports nothing while the queue holds a Companion
                                // preview, which stays on this device: withdraw the snapshot
                                // rather than keep the last library one. A null export can
                                // also be a song still loading, so the queue decides.
                                when {
                                    snapshot != null -> coordination.publishSnapshot(snapshot)
                                    rpc.queue.getState().toNative().holdsCompanionPreview() ->
                                        coordination.withdrawSnapshot()
                                }
                            }
                        }
                    }
            }
            operations.withLock {
                owner = account
                runSuspendCatching {
                    val key = checkNotNull(configKey)
                    val migrated = preferences.getBoolean(migrationKey(key), false)
                    if (migrated) retireLegacy(account)
                    val saved = preferences.getString(key, null)?.let {
                        CoordinationJson.decodeFromString(CoordinationConnectInput.serializer(), it)
                    }
                    val config = saved ?: if (migrated) null else importLegacy(runtime, account)
                    if (config != null) {
                        _state.update { it.copy(serverUrl = config.serverUrl, identityUrl = config.identityUrl.orEmpty()) }
                        val validated = validate(config)
                        coordination.connect(validated)
                        saveConfig(validated)
                        retireLegacy(account)
                    }
                }.onFailure {
                    Log.w(TAG, "Could not restore coordination configuration", it)
                    _state.update { state -> state.copy(
                        connection = CoordinationConnection.Error,
                        error = "invalid_identity",
                        rejectedSavedConfig = configKey?.let(preferences::contains) == true,
                    ) }
                }
            }
            starting.complete(Unit)
            launch { network.isOnline.collect { if (it) refreshConnection() } }
        }.also { job ->
            job.invokeOnCompletion { error ->
                if (error != null) starting.completeExceptionally(error)
                else starting.cancel()
            }
        }
    }

    suspend fun end() {
        session?.cancelAndJoin()
        session = null
        handoffClear?.cancel()
        snapshotJob?.cancel()
        player.hideRemote()
        showSystemMedia(null) {}
        client = null
        owner = null
        input = null
        pending = null
        _state.value = CoordinationState()
        _handoff.value = HandoffState()
    }

    fun onForeground() = reconnect()

    fun reconnect() {
        scope.launch(session ?: return) { refreshConnection() }
    }

    private suspend fun refreshConnection() = operations.withLock {
        val coordination = client ?: return@withLock
        val config = input ?: return@withLock
        runSuspendCatching {
            when (coordination.getState().connectionState) {
                CoordinationStateConnectionState.Connected -> coordination.refreshDevices()
                CoordinationStateConnectionState.Disconnected, CoordinationStateConnectionState.Error -> coordination.connect(config)
                else -> Unit
            }
        }.onFailure { Log.w(TAG, "Coordination refresh failed", it) }
        Unit
    }

    suspend fun connect(serverUrl: String, identityUrl: String, deviceName: String) {
        check(session?.isActive == true) { "Coordination session unavailable" }
        ready.await()
        val config = validate(CoordinationConnectInput(
            capabilities = COORDINATION_CAPABILITIES.toLong(), clientVersion = BuildConfig.APP_VERSION,
            deviceName = deviceName.trim(), identityUrl = identityUrl.trim().trimEnd('/'),
            platform = PLATFORM, serverUrl = serverUrl.trim().trimEnd('/'),
        ))
        operations.withLock {
            val coordination = requireClient()
            val previous = state.value
            _state.update { it.copy(connection = CoordinationConnection.Connecting, error = null) }
            try {
                coordination.connect(config)
            } catch (error: Exception) {
                _state.value = previous
                throw error
            }
            saveConfig(config)
            owner?.let(retireLegacy)
        }
        val result = withTimeout(30_000) {
            state.first { it.isConnected || it.connection == CoordinationConnection.Error }
        }
        check(result.isConnected) { result.error ?: "Coordination connection failed" }
    }

    suspend fun disconnectThisDevice() = operations.withLock {
        val coordination = requireClient()
        removeSavedConfig()
        val id = state.value.deviceId
        if (id != null) runSuspendCatching { coordination.revokeDevice(CoordinationRevokeDevicePayload(id)) }
            .onFailure { Log.w(TAG, "Could not revoke this device", it) }
        coordination.forgetDevice()
        forgetConfig()
    }

    suspend fun deleteAccount() = operations.withLock {
        requireClient().deleteAccount()
        forgetConfig()
    }

    suspend fun renameDevice(id: String, name: String) = operations.withLock {
        val coordination = requireClient()
        coordination.renameDevice(CoordinationRenameDevicePayload(id, name.trim()))
        apply(coordination.getState())
    }

    suspend fun revokeDevice(id: String) = operations.withLock {
        val coordination = requireClient()
        coordination.revokeDevice(CoordinationRevokeDevicePayload(id))
        if (id == state.value.deviceId) forgetConfig()
        else apply(coordination.getState())
    }

    suspend fun forgetRegistration() {
        operations.withLock {
            removeSavedConfig()
            client?.forgetDevice()
            forgetConfig()
        }
        end()
    }

    private fun requireClient() = checkNotNull(client) { "Coordination session unavailable" }

    private fun saveConfig(config: CoordinationConnectInput) {
        val key = checkNotNull(configKey)
        check(preferences.edit()
            .putString(key, CoordinationJson.encodeToString(CoordinationConnectInput.serializer(), config))
            .putBoolean(migrationKey(key), true).commit())
        input = config
        _state.update { it.copy(
            serverUrl = config.serverUrl, identityUrl = config.identityUrl.orEmpty(), rejectedSavedConfig = false,
        ) }
    }

    private fun removeSavedConfig() {
        configKey?.let { check(preferences.edit().remove(it).putBoolean(migrationKey(it), true).commit()) }
        input = null
        owner?.let(retireLegacy)
    }

    private suspend fun forgetConfig() {
        removeSavedConfig()
        player.hideRemote()
        showSystemMedia(null) {}
        _state.update { CoordinationState(serverUrl = it.serverUrl, identityUrl = it.identityUrl, error = it.error) }
    }

    /** The name this device suggests for itself: the one set in the system, or its model. */
    fun defaultDeviceName(): String {
        val name = if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.N_MR1) {
            runCatching {
                Settings.Global.getString(context.contentResolver, Settings.Global.DEVICE_NAME)
            }.getOrNull()
        } else {
            null
        }
        return name?.takeIf { it.isNotBlank() } ?: Build.MODEL?.takeIf { it.isNotBlank() } ?: PLATFORM
    }

    private suspend fun apply(value: CoreState) {
        val previous = state.value
        val devices = value.devices.map {
            DeviceDto(it.id, it.rpcName, it.platform, it.clientVersion, it.capabilities.toInt(),
                it.createdAt, it.lastOnlineAt, it.revokedAt, it.isControlling ?: false)
        }
        val wall = System.currentTimeMillis()
        val elapsed = SystemClock.elapsedRealtime()
        val snapshots = value.deviceSnapshots.mapValues { (id, projection) ->
            val old = previous.snapshots[id]
            if (old != null && old.snapshotRevision.toLong() == projection.snapshotRevision &&
                old.generation.toLong() == projection.generation && old.isOnline == projection.isOnline &&
                old.snapshot.sessionId == projection.sessionId
            ) old else DeviceSnapshot(
                projection.snapshot.toUi(), projection.isOnline, projection.generation.toInt(),
                projection.snapshotRevision.toInt(), (projection.lastConfirmedAt * 1000).toLong(),
                if (projection.isOnline) (wall / 1000.0 - projection.snapshot.sampledAt).coerceAtLeast(0.0) else 0.0,
                elapsed,
            )
        }
        val connection = when (value.connectionState) {
            CoordinationStateConnectionState.Authenticating -> CoordinationConnection.Connecting
            else -> CoordinationConnection.fromValue(value.connectionState.name.lowercase())
        }
        if (previous.rejectedSavedConfig && connection == CoordinationConnection.Disconnected) return
        val target = previous.controlledDeviceId
        _state.value = previous.copy(
            deviceId = value.deviceId, connection = connection, devices = devices, snapshots = snapshots,
            error = when (val error = value.lastError) {
                CoordinationEventHandoffFailedCode.DeviceRevoked -> DevicePlayback.handoffError(strings(), "device_revoked")
                else -> error?.wireName(CoordinationEventHandoffFailedCode.serializer())
            },
            lastSyncAt = if (devices != previous.devices) wall else previous.lastSyncAt,
        )
        if (target != null) {
            val device = devices.firstOrNull { it.id == target && it.revokedAt == null && !it.isControlling }
            val snapshot = snapshots[target]?.takeIf { it.isOnline && it.snapshot.hasSong }
            if (device == null || snapshot == null || connection != CoordinationConnection.Connected) {
                exitRemoteControl(notify = previous.isConnected && connection == CoordinationConnection.Connected,
                    message = DevicePlayback.handoffError(strings(), "target_offline"))
            } else if (snapshot != previous.snapshots[target]) {
                showRemote(device, snapshot)
            }
        }
        if (connection == CoordinationConnection.Connected && !previous.isConnected) {
            snapshotJob?.cancel()
            snapshotJob = scope.launch(session ?: return) {
                runSuspendCatching { client?.refreshDevices() }
            }
        }
    }

    fun enterRemoteControl(deviceId: String) {
        val current = state.value
        if (current.controlledDeviceId == deviceId || current.deviceId == deviceId || !current.isConnected) return
        val device = current.devices.firstOrNull { it.id == deviceId && !it.isControlling && it.revokedAt == null } ?: return
        val entry = current.snapshots[deviceId]?.takeIf { it.isOnline && it.snapshot.hasSong } ?: return
        _state.update { it.copy(controlledDeviceId = deviceId) }
        player.showRemote(RemotePlayback(device.id, device.name, entry), ::sendRemote)
        controlReady = scope.launch(session ?: return) {
            operations.withLock {
                if (state.value.controlledDeviceId != deviceId) return@withLock
                runSuspendCatching {
                    val coordination = requireClient()
                    player.pauseForRemote()
                    if (current.controlledDeviceId != null) coordination.controlDevice(CoordinationControlDevicePayload(null))
                    coordination.controlDevice(CoordinationControlDevicePayload(deviceId))
                    showRemote(device, state.value.snapshots[deviceId] ?: entry)
                }.onSuccess {
                    toaster.success(strings().t("settings.crossDevice.toast.remoteControlSuccess", "name" to device.name))
                }.onFailure {
                    Log.w(TAG, "Could not enter remote control", it)
                    if (state.value.controlledDeviceId == deviceId) exitRemoteControl(notify = false)
                }
            }
        }
    }

    fun exitRemoteControl(notify: Boolean = true, message: String? = null) {
        if (state.value.controlledDeviceId == null) return
        _state.update { it.copy(controlledDeviceId = null) }
        player.hideRemote()
        scope.launch(session ?: return) {
            operations.withLock {
                if (state.value.controlledDeviceId == null) {
                    showSystemMedia(null) {}
                    runSuspendCatching { client?.controlDevice(CoordinationControlDevicePayload(null)) }
                }
            }
        }
        if (notify) toaster.info(message ?: strings().t("settings.crossDevice.toast.exitRemoteControl"))
    }

    private suspend fun showRemote(device: DeviceDto, entry: DeviceSnapshot) {
        if (state.value.controlledDeviceId != device.id) return
        player.showRemote(RemotePlayback(device.id, device.name, entry), ::sendRemote)
        showSystemMedia(entry) { command ->
            sendRemote(when (command) {
                HostSystemMediaCommand.Play -> RemoteCommand.Play
                HostSystemMediaCommand.Pause, HostSystemMediaCommand.Stop -> RemoteCommand.Pause
                HostSystemMediaCommand.TogglePlayPause -> RemoteCommand.TogglePlayPause
                HostSystemMediaCommand.Next -> RemoteCommand.Next
                HostSystemMediaCommand.Previous -> RemoteCommand.Previous
                is HostSystemMediaCommand.Seek -> RemoteCommand.Seek(command.positionSec)
            })
        }
    }

    private fun sendRemote(command: RemoteCommand) {
        val target = state.value.controlledDeviceId ?: return
        val control = controlReady
        scope.launch(session ?: return) {
            control?.join()
            commands.withLock {
                if (state.value.controlledDeviceId != target) return@withLock
                val entry = state.value.snapshots[target] ?: return@withLock
                runSuspendCatching {
                    requireClient().sendCommand(CoordinationSendCommandPayload(command.toCore(), entry.generation.toLong(), target))
                }.onFailure { Log.w(TAG, "Remote command failed: ${command.type}", it) }
            }
        }
    }

    /**
     * Continues [deviceId]'s playback here. Asks first (through
     * [HandoffState.pendingDeviceId]) when this device is playing.
     */
    fun requestHandoff(deviceId: String) = requestHandoff(
        deviceId = deviceId,
        askFirst = player.local.value.isPlaying && _state.value.controlledDeviceId == null,
    )

    /** [askFirst]: something plays here that the handoff would replace. */
    internal fun requestHandoff(deviceId: String, askFirst: Boolean) {
        val entry = _state.value.snapshots[deviceId]
        if (entry != null && !entry.snapshot.hasSong) return
        if (askFirst) {
            _handoff.update { it.copy(pendingDeviceId = deviceId) }
            return
        }
        startHandoff(deviceId)
    }

    fun confirmHandoff() {
        val deviceId = _handoff.value.pendingDeviceId ?: return
        _handoff.update { it.copy(pendingDeviceId = null) }
        startHandoff(deviceId)
    }

    fun dismissHandoff() {
        _handoff.update { it.copy(pendingDeviceId = null) }
    }

    private fun startHandoff(deviceId: String) {
        val entry = state.value.snapshots[deviceId]
        if (entry == null) {
            handoffFailed("snapshot_expired")
            return
        }
        exitRemoteControl(notify = false)
        handoffClear?.cancel()
        _handoff.value = HandoffState(phase = HandoffPhase.Prepare)
        toaster.info(strings().t("settings.crossDevice.toast.preparingRelay"))
        scope.launch(session ?: return) {
            runSuspendCatching {
                requireClient().requestHandoff(CoordinationRequestHandoffPayload(
                    entry.generation.toLong(), entry.snapshotRevision.toLong(), deviceId,
                ))
            }.onFailure { error ->
                val code = (error as? CoordinationRequestHandoffErrorException)?.error
                    as? CoordinationRequestHandoffError.CoordinationError
                handoffFailed(code?.code?.wireName(CoordinationEventHandoffFailedCode.serializer()) ?: "not_connected")
            }
        }
    }

    private suspend fun handleEvent(event: CoordinationEvent, coordination: CoordinationClient) {
        when (event) {
            is CoordinationEvent.RemoteCommand -> {
                // A queue with a Companion preview is not controlled from elsewhere.
                val result = if (player.holdsCompanionPreview.value) {
                    Result.failure(IllegalStateException("The queue holds a Companion preview"))
                } else {
                    runSuspendCatching { player.executeCoreRemote(event.command) }
                }
                runSuspendCatching {
                    coordination.acknowledgeCommand(CoordinationAcknowledgeCommandPayload(event.messageId, result.isSuccess))
                }
            }
            is CoordinationEvent.HandoffPrepared -> {
                val target = event.role == CoordinationEventHandoffPreparedRole.Target
                if (!target && player.holdsCompanionPreview.value) {
                    // A Companion preview stays on this device: it is no handoff source.
                    runSuspendCatching { coordination.cancelHandoff(CoordinationCancelHandoffPayload(event.transactionId)) }
                    return
                }
                runSuspendCatching {
                    player.withPlayback { rpc ->
                        val playback = rpc.playback
                        val transaction = PendingHandoff(event.transactionId, playback.exportHandoffSnapshot(), target)
                        pending = transaction
                        if (target) {
                            val songs = player.handoffSongs(event.snapshot)
                            transaction.songs = songs
                            transaction.restoreRadio = player.leaveRadio()
                            playback.applyHandoffSnapshot(PlaybackApplyHandoffSnapshotPayload(true, event.snapshot, songs))
                            coordination.targetReady(CoordinationTargetReadyPayload(event.snapshot.isPlaying, event.transactionId))
                        } else {
                            playback.pause()
                            val relinquished = checkNotNull(playback.exportHandoffSnapshot())
                            coordination.relinquish(CoordinationRelinquishPayload(relinquished, event.transactionId))
                        }
                    }
                }.onFailure {
                    rollback(event.transactionId)
                    runSuspendCatching { coordination.cancelHandoff(CoordinationCancelHandoffPayload(event.transactionId)) }
                    handoffFailed("internal")
                }
            }
            is CoordinationEvent.HandoffCommitted -> {
                val result = runSuspendCatching {
                    player.withPlayback { rpc ->
                        val playback = rpc.playback
                        val transaction = pending ?: PendingHandoff(event.transactionId, playback.exportHandoffSnapshot(), true)
                        check(transaction.id == event.transactionId) { "A different handoff is active" }
                        pending = transaction
                        val ids = event.snapshot.contextQueue + event.snapshot.userQueue +
                            event.snapshot.restorePrevious + event.snapshot.songId
                        val songs = transaction.songs?.takeIf { prepared ->
                            prepared.map { it.id }.toSet().containsAll(ids)
                        } ?: player.handoffSongs(event.snapshot)
                        transaction.songs = songs
                        player.leaveRadio()?.let { transaction.restoreRadio = it }
                        playback.applyCommittedHandoffSnapshot(CommittedHandoffInput(
                            event.autoplay, event.newGeneration, event.snapshot, songs,
                        ))
                    }
                }
                if (result.isSuccess) {
                    pending = null
                    exitRemoteControl(notify = false)
                    _handoff.value = HandoffState(phase = HandoffPhase.Committed)
                    toaster.success(strings().t("settings.crossDevice.toast.relaySuccess"))
                    handoffClear = scope.launch(session ?: return) {
                        delay(1000)
                        _handoff.update { it.copy(phase = null) }
                    }
                } else {
                    rollback(event.transactionId)
                    handoffFailed("internal")
                }
            }
            is CoordinationEvent.HandoffFailed -> {
                val waitingForSource = pending == null
                (event.transactionId ?: pending?.id)?.let { rollback(it, event.rollbackSnapshot) }
                val code = event.code.wireName(CoordinationEventHandoffFailedCode.serializer())
                handoffFailed(if (code == "timeout" && waitingForSource) "source_pause_timeout" else code)
            }
            is CoordinationEvent.SessionSuperseded -> {
                pending = null
                val name = state.value.devices.firstOrNull { it.id == event.transferredToDevice }?.name
                if (name != null) toaster.info(strings().t("settings.crossDevice.toast.sessionSuperseded", "deviceName" to name))
            }
            is CoordinationEvent.DeviceRevoked -> {
                pending?.id?.let { rollback(it) }
                _state.update { it.copy(error = DevicePlayback.handoffError(strings(), "device_revoked")) }
                forgetConfig()
            }
        }
    }

    private suspend fun rollback(id: String, fallback: CoreSnapshot? = null) {
        val transaction = pending?.takeIf { it.id == id } ?: return
        pending = null
        player.withPlayback { rpc ->
            val snapshot = transaction.rollback ?: fallback.takeUnless { transaction.target }
            val restoreRadio = transaction.restoreRadio
            val result = runSuspendCatching {
                if (restoreRadio != null) {
                    rpc.playback.clear()
                    restoreRadio()
                } else if (snapshot != null) {
                    rpc.playback.applyHandoffSnapshot(PlaybackApplyHandoffSnapshotPayload(
                        null, snapshot, player.handoffSongs(snapshot),
                    ))
                } else if (transaction.target && transaction.songs != null) {
                    rpc.playback.clear()
                }
            }
            if (result.isFailure && transaction.target) runSuspendCatching { rpc.playback.clear() }
        }
    }

    private fun handoffFailed(code: String) {
        val message = DevicePlayback.handoffError(strings(), code)
        _handoff.value = HandoffState(error = message)
        toaster.error(message)
    }

    companion object {
        private const val TAG = "Coordination"
        const val PLATFORM = "android"

        internal fun accountParts(vararg parts: String): String =
            JsonArray(parts.map(::JsonPrimitive)).toString()

        private fun migrationKey(accountKey: String) = "legacy-migrated.v1:$accountKey"

        internal fun canonicalAddress(raw: String): String? =
            if ('?' in raw || '#' in raw) null else SessionManager.canonicalUrl(raw)

        private fun validate(config: CoordinationConnectInput) = config.copy(
            serverUrl = requireNotNull(canonicalAddress(config.serverUrl)) { "Invalid coordination server URL" },
            identityUrl = config.identityUrl?.let {
                requireNotNull(canonicalAddress(it)) { "Invalid library identity URL" }
            },
        )
    }
}

private fun <T> T.wireName(serializer: KSerializer<T>): String =
    (CoordinationJson.encodeToJsonElement(serializer, this) as JsonPrimitive).content

private fun CoreSnapshot.toUi() = PlaybackSnapshot(
    sessionId = sessionId,
    mediaKind = mediaKind.name.lowercase(),
    songId = songId,
    progressSeconds = progressSeconds,
    durationSeconds = durationSeconds,
    isPlaying = isPlaying,
    isWaiting = isPlaying && isWaiting == true,
    sampledAt = sampledAt,
    contextQueue = contextQueue,
    contextIndex = contextIndex?.toInt(),
    sourceId = sourceId,
    sourceName = sourceName,
    userQueue = userQueue,
    inUserQueue = inUserQueue,
    restorePrevious = restorePrevious,
    shuffle = shuffle,
    repeat = rpcRepeat.name.lowercase(),
    volume = volume,
)

private fun RemoteCommand.toCore(): CoreCommand = when (this) {
    RemoteCommand.Play -> CoreCommand.Play
    RemoteCommand.Pause -> CoreCommand.Pause
    RemoteCommand.TogglePlayPause -> CoreCommand.TogglePlayPause
    RemoteCommand.Previous -> CoreCommand.Previous
    RemoteCommand.Next -> CoreCommand.Next
    is RemoteCommand.Seek -> CoreCommand.Seek(seconds)
    is RemoteCommand.SetVolume -> CoreCommand.SetVolume(volume)
    is RemoteCommand.SetShuffle -> CoreCommand.SetShuffle(enabled)
    is RemoteCommand.SetRepeat -> CoreCommand.SetRepeat(PlaybackSnapshotRepeat.entries.first { it.name.equals(mode, true) })
    RemoteCommand.ToggleLike -> CoreCommand.ToggleLike
    is RemoteCommand.PlaySong -> CoreCommand.PlaySong(songId)
    is RemoteCommand.PlayAlbum -> CoreCommand.PlayAlbum(albumId, index.toLong(), shuffle)
    is RemoteCommand.PlayPlaylist -> CoreCommand.PlayPlaylist(index.toLong(), playlistId, shuffle)
    is RemoteCommand.AddToQueueNext -> CoreCommand.AddToQueueNext(songIds)
    is RemoteCommand.AddToQueueLast -> CoreCommand.AddToQueueLast(songIds)
    RemoteCommand.ClearQueue -> CoreCommand.ClearQueue
    is RemoteCommand.PlayAtIndex -> CoreCommand.PlayAtIndex(index.toLong(), songIds)
}

/** What decides whether this device publishes its playback snapshot. */
private data class SnapshotInputs(
    val playback: PlaybackState,
    val radio: Boolean,
    val connected: Boolean,
    val holdsPreview: Boolean,
)

private fun AudioQueueSnapshot.holdsCompanionPreview(): Boolean =
    currentSong?.isCompanionPreview == true ||
        listOf(contextSongs, userQueue, playedUserQueueHistory).any { songs -> songs.any { it.isCompanionPreview } }
