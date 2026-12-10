package github.realtvop.aonsoku.data

import android.util.Log
import github.realtvop.aonsoku.sdk.generated.CoordinationSetShuffleExclusionsPayload
import github.realtvop.aonsoku.sdk.generated.CoordinationShuffleExclusionKind
import github.realtvop.aonsoku.sdk.generated.CoordinationShuffleExclusions
import github.realtvop.aonsoku.sdk.generated.CoreRpcClient
import kotlinx.coroutines.CoroutineScope
import kotlinx.coroutines.Job
import kotlinx.coroutines.cancelAndJoin
import kotlinx.coroutines.flow.MutableStateFlow
import kotlinx.coroutines.flow.StateFlow
import kotlinx.coroutines.flow.asStateFlow
import kotlinx.coroutines.flow.update
import kotlinx.coroutines.launch
import kotlinx.coroutines.sync.Mutex
import kotlinx.coroutines.sync.withLock

/**
 * The songs and albums of the signed-in account marked "skip when shuffling".
 * The core keeps the sets in the account's storage, erases them with the
 * account and syncs them over coordination when the server supports it; this
 * projects them for the app. The core's queue learns them from
 * `PlayerController` (`Queue.setShuffleSkip`).
 */
class ShuffleExclusions(
    private val client: suspend () -> CoreRpcClient,
    private val scope: CoroutineScope,
) {
    private val _songIds = MutableStateFlow<Set<String>>(emptySet())
    private val _albumIds = MutableStateFlow<Set<String>>(emptySet())
    val songIds: StateFlow<Set<String>> = _songIds.asStateFlow()
    val albumIds: StateFlow<Set<String>> = _albumIds.asStateFlow()

    private val writes = Mutex()
    private var watch: Job? = null

    /** Follows the account's sets; safe to call repeatedly. */
    fun start() {
        if (watch?.isActive == true) return
        watch = scope.launch {
            runSuspendCatching {
                client().coordination.watchShuffleExclusions().collect { show(it) }
            }.onFailure { Log.w(TAG, "Could not watch the shuffle exclusions", it) }
        }
    }

    /** Stops following the account before its scope closes. */
    suspend fun stop() {
        watch?.cancelAndJoin()
        watch = null
        _songIds.value = emptySet()
        _albumIds.value = emptySet()
    }

    /** Whether [song] is left out of shuffles: it or its album is marked. */
    fun isMarked(songId: String, albumId: String?): Boolean =
        songId in _songIds.value || (!albumId.isNullOrEmpty() && albumId in _albumIds.value)

    /** Marks [ids] of [kind] or unmarks them, showing the change at once. */
    fun set(kind: CoordinationShuffleExclusionKind, ids: List<String>, enabled: Boolean) {
        val changed = ids.filter { it.isNotEmpty() }.distinct()
        if (changed.isEmpty()) return
        val target = if (kind == CoordinationShuffleExclusionKind.Song) _songIds else _albumIds
        target.update { if (enabled) it + changed else it - changed.toSet() }
        scope.launch {
            writes.withLock {
                runSuspendCatching {
                    client().coordination.setShuffleExclusions(
                        CoordinationSetShuffleExclusionsPayload(enabled = enabled, ids = changed, kind = kind),
                    )
                }.onFailure { error ->
                    Log.w(TAG, "Could not save the shuffle exclusions", error)
                    // Show what the core kept rather than the change it refused.
                    runSuspendCatching { client().coordination.getShuffleExclusions() }
                        .onSuccess(::show)
                }
            }
        }
    }

    private fun show(exclusions: CoordinationShuffleExclusions) {
        _songIds.value = exclusions.songIds.toSet()
        _albumIds.value = exclusions.albumIds.toSet()
    }

    private companion object {
        const val TAG = "ShuffleExclusions"
    }
}
