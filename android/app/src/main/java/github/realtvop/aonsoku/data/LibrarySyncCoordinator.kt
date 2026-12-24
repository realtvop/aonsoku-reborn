package github.realtvop.aonsoku.data

import github.realtvop.aonsoku.plugins.data.LibrarySyncState
import github.realtvop.aonsoku.sdk.generated.SyncClient
import github.realtvop.aonsoku.sdk.generated.SyncProgressPhase
import github.realtvop.aonsoku.sdk.generated.SyncRunPayload
import github.realtvop.aonsoku.sdk.generated.SyncRunPayloadMode
import github.realtvop.aonsoku.settings.SettingsRepository
import kotlinx.coroutines.CancellationException
import kotlinx.coroutines.CoroutineScope
import kotlinx.coroutines.CoroutineStart
import kotlinx.coroutines.Job
import kotlinx.coroutines.cancelAndJoin
import kotlinx.coroutines.flow.MutableStateFlow
import kotlinx.coroutines.flow.StateFlow
import kotlinx.coroutines.flow.asStateFlow
import kotlinx.coroutines.flow.first
import kotlinx.coroutines.launch
import java.util.Locale

/** Schedules metadata sync and projects core progress into the existing UI state. */
class LibrarySyncCoordinator(
    private val core: suspend () -> SyncClient,
    private val network: NetworkMonitor,
    private val settings: SettingsRepository,
    private val scope: CoroutineScope,
    private val onSynced: () -> Unit = {},
) {
    private val idle = LibrarySyncState("idle", null, false, 0, 0, 0)
    private val _state = MutableStateFlow(idle)
    private var sessionJob: Job? = null
    private var syncJob: Job? = null
    private var startedForSession = false
    private var lastAutomaticSyncAt = 0L

    /** Songs arrived on the server while a sync was under way, which may have missed them. */
    private var syncsArrivals = false

    val state: StateFlow<LibrarySyncState> = _state.asStateFlow()

    fun onSessionStarted() {
        sessionJob?.cancel()
        startedForSession = false
        lastAutomaticSyncAt = 0L
        sessionJob = scope.launch {
            network.isOnline.first { it }
            startedForSession = true
            // Keep the existing metered exception for an unpopulated library.
            if (!network.isMetered.value || settings.current.cache.lastSyncedAt == null) {
                start(SyncRunPayloadMode.Full)
            }
        }
    }

    suspend fun onSessionEnded() {
        sessionJob?.cancelAndJoin()
        sessionJob = null
        startedForSession = false
        syncJob?.cancelAndJoin()
        syncJob = null
        syncsArrivals = false
        _state.value = idle
    }

    fun onForeground() {
        if (!startedForSession || !network.online || network.isMetered.value) return
        if (System.currentTimeMillis() - lastAutomaticSyncAt >= FOCUS_THROTTLE_MS) {
            start(SyncRunPayloadMode.Incremental)
        }
    }

    fun syncNow(full: Boolean = false): Boolean {
        if (!network.online || sessionJob == null) return false
        return start(if (full) SyncRunPayloadMode.Full else SyncRunPayloadMode.Incremental)
    }

    /** Fetches songs that were just added on the server, once more after a sync under way. */
    fun syncArrivals() {
        if (!syncNow() && syncJob?.isCompleted == false) syncsArrivals = true
    }

    fun cancel() {
        syncsArrivals = false
        syncJob?.cancel()
    }

    private fun start(mode: SyncRunPayloadMode): Boolean {
        if (syncJob?.isCompleted == false) return false
        lastAutomaticSyncAt = System.currentTimeMillis()
        _state.value = idle.copy(isSyncing = true)
        syncJob = scope.launch(start = CoroutineStart.UNDISPATCHED) {
            var completed = false
            try {
                core().run(SyncRunPayload(mode)).collect { progress ->
                    completed = progress.phase == SyncProgressPhase.Done
                    _state.value = LibrarySyncState(
                        phase = progress.phase.name.lowercase(Locale.ROOT),
                        tier = progress.tier?.name?.lowercase(Locale.ROOT),
                        isSyncing = progress.isSyncing,
                        progress = progress.progress.toInt(),
                        processedItems = progress.processedItems.toInt(),
                        totalItems = progress.totalItems.toInt(),
                    )
                }
                if (completed) {
                    settings.update { it.copy(cache = it.cache.copy(lastSyncedAt = System.currentTimeMillis())) }
                    onSynced()
                }
            } catch (error: CancellationException) {
                _state.value = idle.copy(phase = "cancelled")
                throw error
            } catch (error: Exception) {
                android.util.Log.w("LibrarySync", "Core metadata sync failed (${error.javaClass.simpleName})")
                _state.value = idle.copy(phase = "error")
            }
        }
        syncJob?.invokeOnCompletion {
            if (!syncsArrivals) return@invokeOnCompletion
            syncsArrivals = false
            scope.launch { syncNow() }
        }
        return true
    }

    private companion object {
        const val FOCUS_THROTTLE_MS = 5 * 60 * 1000L
    }
}
