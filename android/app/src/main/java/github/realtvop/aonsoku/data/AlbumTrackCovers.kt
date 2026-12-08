package github.realtvop.aonsoku.data

import android.util.Log
import github.realtvop.aonsoku.sdk.generated.CoordinationSetAlbumTrackCoverPayload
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
 * The albums of the signed-in account whose songs keep their own covers while
 * "always use album covers" is on ("always use track covers"). The core keeps
 * the set in the account's storage, erases it with the account and syncs it
 * over coordination when the server supports it; this projects it for the app.
 */
class AlbumTrackCovers(
    private val client: suspend () -> CoreRpcClient,
    private val scope: CoroutineScope,
) {
    private val _albumIds = MutableStateFlow<Set<String>>(emptySet())
    val albumIds: StateFlow<Set<String>> = _albumIds.asStateFlow()

    private val writes = Mutex()
    private var watch: Job? = null

    /** Follows the account's set; safe to call repeatedly. */
    fun start() {
        if (watch?.isActive == true) return
        watch = scope.launch {
            runSuspendCatching {
                client().coordination.watchAlbumTrackCovers().collect {
                    _albumIds.value = it.albumIds.toSet()
                }
            }.onFailure { Log.w(TAG, "Could not watch the album track covers", it) }
        }
    }

    /** Stops following the account before its scope closes. */
    suspend fun stop() {
        watch?.cancelAndJoin()
        watch = null
        _albumIds.value = emptySet()
    }

    /** Adds [albumId] to the set or removes it, showing the change at once. */
    fun set(albumId: String, enabled: Boolean) {
        if (albumId.isEmpty()) return
        _albumIds.update { if (enabled) it + albumId else it - albumId }
        scope.launch {
            writes.withLock {
                runSuspendCatching {
                    client().coordination.setAlbumTrackCover(
                        CoordinationSetAlbumTrackCoverPayload(albumId = albumId, enabled = enabled),
                    )
                }.onFailure { error ->
                    Log.w(TAG, "Could not save the album track cover choice", error)
                    // Show what the core kept rather than the change it refused.
                    runSuspendCatching { client().coordination.getAlbumTrackCovers() }
                        .onSuccess { _albumIds.value = it.albumIds.toSet() }
                }
            }
        }
    }

    private companion object {
        const val TAG = "AlbumTrackCovers"
    }
}
