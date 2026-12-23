package github.realtvop.aonsoku.ui.navigation

import android.os.SystemClock
import androidx.activity.BackEventCompat
import androidx.compose.runtime.Stable
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.setValue
import androidx.compose.ui.geometry.Offset
import androidx.navigation.NavBackStackEntry
import androidx.navigation.NavHostController
import kotlinx.coroutines.CoroutineScope
import kotlinx.coroutines.CoroutineStart
import kotlinx.coroutines.Job
import kotlinx.coroutines.launch

/**
 * Moves the pages that [PageHost] shows. A motion starts in the same call that
 * changes the back stack, so no frame shows the new page out of place.
 */
@Stable
class PageStage(
    internal val pages: PageNavigator,
    private val controller: NavHostController,
    private val scope: CoroutineScope,
) {
    /** The pages that were opened by zooming out of their artwork. */
    internal val zooms = PageZooms()
    internal var metrics by mutableStateOf(StageMetrics())
    internal var motion: PageMotion? by mutableStateOf(null)
        private set

    private var job: Job? = null

    /** Whether a back gesture holds the pages, and where its finger went down. */
    internal var isHeld = false
        private set
    private var origin: Offset? = null

    internal fun open(front: NavBackStackEntry, back: NavBackStackEntry, source: ZoomSource?) {
        val zoom = source?.let { zooms.start(front.id, it) }
        val next = if (zoom != null && zoom.attach(back.id)) {
            ZoomMotion(front, back, ::metrics, zoom, opening = true)
        } else {
            SlideMotion(front, back, ::metrics, opening = true)
        }
        play(next) { open() }
    }

    /** Plays [front] away, which was just taken off the back stack. */
    internal fun close(front: NavBackStackEntry, back: NavBackStackEntry) {
        val next = motion?.takeIf { it.isBetween(front, back) } ?: closing(front, back)
        next.closing = true
        play(next) { close() }
    }

    /** Shows the current page as it is. */
    internal fun stop() {
        isHeld = false
        replace(null)
    }

    internal fun drag(event: BackEventCompat) {
        val touch = Offset(event.touchX.orZero(), event.touchY.orZero())
        if (!isHeld) {
            grab() ?: return
            origin = touch
        }
        motion?.move(
            progress = BackGestureEasing.transform(event.progress.coerceIn(0f, 1f)),
            edge = event.swipeEdge,
            drag = touch - (origin ?: touch),
            timeMillis = SystemClock.uptimeMillis(),
        )
    }

    /** The gesture was taken back. */
    internal fun release() {
        if (!isHeld) return
        motion?.let { held -> play(held) { cancel() } }
    }

    private fun grab(): PageMotion? {
        val front = controller.currentBackStackEntry ?: return null
        val back = controller.previousBackStackEntry ?: return null
        pages.prepareForTransition(back)
        val next = motion?.takeIf { it.isBetween(front, back) } ?: closing(front, back)
        replace(next)
        // A page that is still zooming open goes on doing so under the finger.
        if (next is SlideMotion) {
            job?.cancel()
            job = null
        }
        isHeld = true
        next.grab()
        return next
    }

    private fun closing(front: NavBackStackEntry, back: NavBackStackEntry): PageMotion {
        val zoom = zooms[front.id]
        return if (zoom != null && zoom.attach(back.id)) {
            ZoomMotion(front, back, ::metrics, zoom, opening = false)
        } else {
            SlideMotion(front, back, ::metrics, opening = false)
        }
    }

    private fun play(next: PageMotion, block: suspend PageMotion.() -> Unit) {
        isHeld = false
        replace(next)
        val previous = job
        // Takes over the running animation, with its speed, before that is cancelled.
        job = scope.launch(start = CoroutineStart.UNDISPATCHED) {
            next.block()
            if (motion === next && !isHeld) {
                next.finish()
                motion = null
            }
        }
        previous?.cancel()
    }

    private fun replace(next: PageMotion?) {
        val current = motion
        if (current === next) return
        job?.cancel()
        job = null
        current?.finish()
        motion = next
    }

    /** Back events without a finger, such as from the button, have no position. */
    private fun Float.orZero(): Float = if (isNaN()) 0f else this
}
