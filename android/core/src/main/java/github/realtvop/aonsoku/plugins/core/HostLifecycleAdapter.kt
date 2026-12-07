package github.realtvop.aonsoku.plugins.core

import android.app.Activity
import android.app.Application
import android.content.BroadcastReceiver
import android.content.Context
import android.content.Intent
import android.content.IntentFilter
import android.media.AudioManager
import android.net.ConnectivityManager
import android.net.Network
import android.net.NetworkCapabilities
import android.os.Bundle
import androidx.core.content.ContextCompat
import github.realtvop.aonsoku.sdk.generated.HostLifecycleEvent
import github.realtvop.aonsoku.sdk.generated.HostLifecycleEventsError
import github.realtvop.aonsoku.sdk.generated.HostLifecycleEventsErrorException
import github.realtvop.aonsoku.sdk.generated.HostLifecycleService
import java.io.Closeable
import kotlinx.coroutines.CompletableDeferred
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.channels.BufferOverflow
import kotlinx.coroutines.channels.awaitClose
import kotlinx.coroutines.coroutineScope
import kotlinx.coroutines.flow.Flow
import kotlinx.coroutines.flow.buffer
import kotlinx.coroutines.flow.callbackFlow
import kotlinx.coroutines.flow.distinctUntilChanged
import kotlinx.coroutines.flow.flowOn
import kotlinx.coroutines.flow.merge
import kotlinx.coroutines.launch

internal class HostLifecycleAdapter(private val source: () -> Flow<HostLifecycleEvent>) :
    HostLifecycleService, Closeable {
    private val closed = CompletableDeferred<Unit>()

    override suspend fun events(emit: suspend (List<HostLifecycleEvent>) -> Unit) = hostPortCall(
        { HostLifecycleEventsErrorException(HostLifecycleEventsError.HostError(it)) },
    ) {
        coroutineScope {
            if (closed.isCompleted) return@coroutineScope
            val subscription = launch { source().collect { emit(listOf(it)) } }
            val closing = launch {
                closed.await()
                subscription.cancel()
            }
            try {
                subscription.join()
            } finally {
                closing.cancel()
            }
        }
    }

    override fun close() { closed.complete(Unit) }

    companion object {
        fun production(application: Application, focus: CoreAudioFocus): HostLifecycleAdapter {
            val lifecycle = AndroidCoreLifecycle(application)
            return HostLifecycleAdapter { merge(lifecycle.events(), focus.events) }
        }
    }
}

private class AndroidCoreLifecycle(private val application: Application) {
    private val connectivity = checkNotNull(application.getSystemService(ConnectivityManager::class.java))

    fun events(): Flow<HostLifecycleEvent> = callbackFlow {
        fun networkState() {
            val network = connectivity.activeNetwork
            val capabilities = network?.let(connectivity::getNetworkCapabilities)
            trySend(HostLifecycleEvent.NetworkChanged(
                metered = capabilities?.hasCapability(NetworkCapabilities.NET_CAPABILITY_NOT_METERED) == false,
                online = capabilities != null,
            ))
        }
        val network = object : ConnectivityManager.NetworkCallback() {
            override fun onAvailable(network: Network) = networkState()
            override fun onLost(network: Network) = networkState()
            override fun onCapabilitiesChanged(network: Network, capabilities: NetworkCapabilities) = networkState()
        }
        val activity = object : Application.ActivityLifecycleCallbacks {
            private val started = mutableSetOf<Activity>()
            override fun onActivityStarted(activity: Activity) {
                if (started.add(activity) && started.size == 1) trySend(HostLifecycleEvent.AppState(true))
            }
            override fun onActivityStopped(activity: Activity) {
                started.remove(activity)
                if (started.isEmpty() && !activity.isChangingConfigurations) trySend(HostLifecycleEvent.AppState(false))
            }
            override fun onActivityCreated(activity: Activity, savedInstanceState: Bundle?) {}
            override fun onActivityResumed(activity: Activity) {}
            override fun onActivityPaused(activity: Activity) {}
            override fun onActivitySaveInstanceState(activity: Activity, outState: Bundle) {}
            override fun onActivityDestroyed(activity: Activity) {}
        }
        val route = object : BroadcastReceiver() {
            override fun onReceive(context: Context, intent: Intent) {
                if (intent.action == AudioManager.ACTION_AUDIO_BECOMING_NOISY) {
                    trySend(HostLifecycleEvent.AudioRouteChanged(true))
                }
            }
        }

        connectivity.registerDefaultNetworkCallback(network)
        application.registerActivityLifecycleCallbacks(activity)
        try {
            ContextCompat.registerReceiver(
                application, route, IntentFilter(AudioManager.ACTION_AUDIO_BECOMING_NOISY),
                ContextCompat.RECEIVER_NOT_EXPORTED,
            )
            try {
                networkState()
                awaitClose()
            } finally {
                application.unregisterReceiver(route)
            }
        } finally {
            application.unregisterActivityLifecycleCallbacks(activity)
            connectivity.unregisterNetworkCallback(network)
        }
    }.buffer(64, BufferOverflow.DROP_OLDEST).flowOn(Dispatchers.Main.immediate).distinctUntilChanged()
}
