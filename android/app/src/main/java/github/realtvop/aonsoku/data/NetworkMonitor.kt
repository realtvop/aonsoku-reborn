package github.realtvop.aonsoku.data

import android.content.Context
import android.net.ConnectivityManager
import android.net.Network
import android.net.NetworkCapabilities
import kotlinx.coroutines.CoroutineScope
import kotlinx.coroutines.Job
import kotlinx.coroutines.delay
import kotlinx.coroutines.flow.MutableStateFlow
import kotlinx.coroutines.flow.StateFlow
import kotlinx.coroutines.flow.asStateFlow
import kotlinx.coroutines.launch

/**
 * Tracks whether the configured server is reachable ("online") and whether
 * the current connection is metered. Online means an authenticated ping to a
 * configured URL succeeded, not merely that the device has connectivity:
 * a home server can be unreachable while the phone is on mobile data.
 */
class NetworkMonitor(
    context: Context,
    private val scope: CoroutineScope,
    /** Authenticated reachability probe; true when any configured URL answers. */
    private val probe: suspend () -> Boolean,
) {
    private val connectivity =
        context.applicationContext.getSystemService(Context.CONNECTIVITY_SERVICE)
            as? ConnectivityManager
    private val _isOnline = MutableStateFlow(true)
    private val _isMetered = MutableStateFlow(false)
    private var checkJob: Job? = null
    private var registered = false

    /** While the app is on screen an unreachable server is asked for again and again. */
    private var inForeground = false

    val isOnline: StateFlow<Boolean> = _isOnline.asStateFlow()
    val isMetered: StateFlow<Boolean> = _isMetered.asStateFlow()

    val online: Boolean get() = _isOnline.value

    private val callback = object : ConnectivityManager.NetworkCallback() {
        override fun onAvailable(network: Network) {
            scheduleCheck(RECONNECT_CHECK_DELAY_MS)
        }

        override fun onLost(network: Network) {
            if (connectivity?.activeNetwork == null) {
                checkJob?.cancel()
                _isOnline.value = false
            } else {
                scheduleCheck(RECONNECT_CHECK_DELAY_MS)
            }
        }

        override fun onCapabilitiesChanged(network: Network, capabilities: NetworkCapabilities) {
            _isMetered.value = isMetered(capabilities)
        }
    }

    fun start() {
        if (registered) return
        registered = true
        runCatching { connectivity?.registerDefaultNetworkCallback(callback) }
        connectivity?.let { manager ->
            manager.getNetworkCapabilities(manager.activeNetwork)?.let {
                _isMetered.value = isMetered(it)
            }
        }
        scheduleCheck(0)
    }

    fun clearReachability() {
        checkJob?.cancel()
        _isOnline.value = false
    }

    /** Re-probe when the app returns to the foreground while offline. */
    fun onForeground(signedIn: Boolean) {
        inForeground = true
        if (signedIn && !_isOnline.value) scheduleCheck(0)
    }

    fun onBackground() {
        inForeground = false
    }

    /**
     * Called when a request failed at the transport level. The server is asked
     * first: one request that timed out does not make every song unavailable.
     */
    fun onRequestFailed() {
        if (!_isOnline.value || checkJob?.isActive == true) return
        scheduleCheck(0)
    }

    /** Takes over what the core found out by asking the server itself. */
    fun setServerReachable(reachable: Boolean) {
        if (_isOnline.value == reachable) return
        checkJob?.cancel()
        _isOnline.value = reachable
        if (!reachable) scheduleCheck(RETRY_INTERVAL_MS)
    }

    fun scheduleCheck(delayMillis: Long) {
        checkJob?.cancel()
        checkJob = scope.launch {
            if (delayMillis > 0) delay(delayMillis)
            // A probe that was superseded while it ran stops here: its answer
            // would overwrite the one of the newer probe.
            while (true) {
                _isOnline.value = runSuspendCatching { probe() }.getOrDefault(false)
                // A network that appears starts a check by itself.
                if (_isOnline.value || !inForeground || connectivity?.activeNetwork == null) break
                delay(RETRY_INTERVAL_MS)
            }
        }
    }

    /** Runs the probe now and returns the fresh result. */
    suspend fun checkNow(): Boolean {
        checkJob?.cancel()
        val reachable = runSuspendCatching { probe() }.getOrDefault(false)
        _isOnline.value = reachable
        return reachable
    }

    private fun isMetered(capabilities: NetworkCapabilities): Boolean =
        !capabilities.hasCapability(NetworkCapabilities.NET_CAPABILITY_NOT_METERED)

    private companion object {
        const val RECONNECT_CHECK_DELAY_MS = 200L
        const val RETRY_INTERVAL_MS = 15_000L
    }
}
