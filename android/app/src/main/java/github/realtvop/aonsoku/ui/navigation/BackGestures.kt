package github.realtvop.aonsoku.ui.navigation

import androidx.activity.compose.PredictiveBackHandler
import androidx.compose.animation.core.CubicBezierEasing
import androidx.compose.animation.core.Easing
import androidx.compose.animation.core.FiniteAnimationSpec
import androidx.compose.animation.core.animate
import androidx.compose.material3.MaterialTheme
import androidx.compose.runtime.Composable
import androidx.compose.runtime.CompositionLocalProvider
import androidx.compose.runtime.DisposableEffect
import androidx.compose.runtime.LaunchedEffect
import androidx.compose.runtime.remember
import androidx.compose.runtime.rememberCoroutineScope
import androidx.compose.ui.geometry.Offset
import androidx.navigation.compose.currentBackStackEntryAsState
import androidx.navigationevent.DirectNavigationEventInput
import androidx.navigationevent.NavigationEvent
import androidx.navigationevent.NavigationEventDispatcher
import androidx.navigationevent.NavigationEventDispatcherOwner
import androidx.navigationevent.compose.LocalNavigationEventDispatcherOwner
import kotlinx.coroutines.CancellationException
import kotlinx.coroutines.CoroutineScope
import kotlinx.coroutines.Job
import kotlinx.coroutines.launch

/** How Material 3 maps the raw progress of a back gesture: quick at first, then settling. */
val BackGestureEasing: Easing = CubicBezierEasing(0.1f, 0.1f, 0f, 1f)

/**
 * How far a gesture alone moves through a page's back transition. The rest
 * plays once the gesture is committed, however far the finger went.
 */
private const val PAGE_REACH = 0.9f

/** The zoom only lifts the page off; it lands on its artwork after the commit. */
private const val ZOOM_REACH = 0.15f

/**
 * Stands between the system's back gesture and the `NavHost` in [content].
 * A `NavHost` seeks its transition by the raw progress of the gesture and
 * snaps back when it is cancelled; this eases the progress, keeps part of the
 * transition for the commit, and springs back.
 *
 * Back handlers inside [content] would register with the `NavHost`'s private
 * dispatcher: put them beside this, as the full-screen player's is.
 */
@Composable
fun BackGestureHost(navigator: AppNavigator, content: @Composable () -> Unit) {
    val entry = navigator.controller.currentBackStackEntryAsState().value
    val canGoBack = entry != null && navigator.controller.previousBackStackEntry != null
    val scope = rememberCoroutineScope()
    val settle = MaterialTheme.motionScheme.defaultEffectsSpec<Float>()
    val gesture = remember(navigator, scope) { BackGesture(navigator, scope) }
    DisposableEffect(gesture) { onDispose { gesture.dispose() } }
    // A page opened while a cancelled gesture still settles takes over.
    LaunchedEffect(entry?.id) { gesture.stopSettling() }

    PredictiveBackHandler(enabled = canGoBack) { events ->
        gesture.begin()
        var start: Offset? = null
        try {
            events.collect { event ->
                val touch = Offset(event.touchX, event.touchY)
                val origin = start ?: touch.also { start = it }
                gesture.move(event.progress, event.swipeEdge, touch - origin)
            }
            gesture.commit()
        } catch (cancelled: CancellationException) {
            gesture.cancel(settle)
            throw cancelled
        }
    }

    CompositionLocalProvider(
        LocalNavigationEventDispatcherOwner provides gesture.owner,
        content = content,
    )
}

/** Feeds the `NavHost`'s own dispatcher from the gestures of the system's. */
private class BackGesture(
    private val navigator: AppNavigator,
    private val scope: CoroutineScope,
) {
    private val input = DirectNavigationEventInput()

    val owner = object : NavigationEventDispatcherOwner {
        override val navigationEventDispatcher =
            NavigationEventDispatcher().also { it.addInput(input) }
    }

    private var zoom: PageZoom? = null
    private var progress = 0f
    private var edge = NavigationEvent.EDGE_NONE
    private var running = false
    private var settling: Job? = null

    fun begin() {
        settling?.cancel()
        settling = null
        zoom = navigator.currentZoom
    }

    fun move(raw: Float, swipeEdge: Int, drag: Offset) {
        edge = swipeEdge
        zoom?.drag = drag * DRAG_FOLLOW
        send(BackGestureEasing.transform(raw) * if (zoom != null) ZOOM_REACH else PAGE_REACH)
    }

    fun commit() {
        running = false
        progress = 0f
        input.backCompleted()
    }

    fun cancel(spec: FiniteAnimationSpec<Float>) {
        if (!running) return
        settling = scope.launch {
            animate(progress, 0f, animationSpec = spec) { value, _ -> send(value.coerceAtLeast(0f)) }
            settling = null
            finishCancel()
        }
    }

    fun stopSettling() {
        val job = settling ?: return
        settling = null
        job.cancel()
        finishCancel()
    }

    fun dispose() {
        settling?.cancel()
        owner.navigationEventDispatcher.dispose()
    }

    private fun send(value: Float) {
        progress = value
        val event = NavigationEvent(swipeEdge = edge, progress = value)
        if (running) {
            input.backProgressed(event)
        } else {
            running = true
            input.backStarted(event)
        }
    }

    private fun finishCancel() {
        if (running) input.backCancelled()
        running = false
        progress = 0f
        zoom?.drag = Offset.Zero
    }

    private companion object {
        /** A zooming page follows the finger at a fraction of its speed. */
        const val DRAG_FOLLOW = 0.35f
    }
}
