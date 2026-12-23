package github.realtvop.aonsoku.ui.navigation

import android.os.SystemClock
import androidx.activity.BackEventCompat
import androidx.compose.animation.core.Animatable
import androidx.compose.animation.core.CubicBezierEasing
import androidx.compose.animation.core.Easing
import androidx.compose.animation.core.LinearEasing
import androidx.compose.animation.core.Spring
import androidx.compose.animation.core.animate
import androidx.compose.animation.core.spring
import androidx.compose.animation.core.tween
import androidx.compose.foundation.shape.RoundedCornerShape
import androidx.compose.runtime.Stable
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.setValue
import androidx.compose.ui.geometry.Offset
import androidx.compose.ui.geometry.Size
import androidx.compose.ui.graphics.GraphicsLayerScope
import androidx.compose.ui.graphics.drawscope.DrawScope
import androidx.compose.ui.input.pointer.util.VelocityTracker1D
import androidx.compose.ui.util.lerp
import androidx.navigation.NavBackStackEntry
import kotlin.math.abs
import kotlin.math.max
import kotlin.math.min
import kotlin.math.sign
import kotlinx.coroutines.coroutineScope
import kotlinx.coroutines.launch

/** How Android maps the raw progress of a back gesture: quick at first, then settling. */
val BackGestureEasing: Easing = CubicBezierEasing(0.1f, 0.1f, 0f, 1f)

/** What the motions need to know about the screen, in pixels. */
internal data class StageMetrics(
    val size: Size = Size.Zero,
    /** Radius of the display's own corners; 0 when it has none. */
    val screenCorner: Float = 0f,
    val enteringOffset: Float = 0f,
    val margin: Float = 0f,
    val liftedCorner: Float = 0f,
    val scrim: Float = 0f,
)

/**
 * The movement of two neighbours on the back stack: [front] opening over
 * [back], or closing and leaving it. One motion can be turned around at any
 * time, by a gesture too, and continues from where it is.
 */
@Stable
internal abstract class PageMotion(val front: NavBackStackEntry, val back: NavBackStackEntry) {
    var closing by mutableStateOf(false)

    /** Darkness over the page behind. */
    abstract val scrim: Float

    fun isBetween(front: NavBackStackEntry, back: NavBackStackEntry): Boolean =
        this.front.id == front.id && this.back.id == back.id

    abstract fun GraphicsLayerScope.placeFront()
    abstract fun GraphicsLayerScope.placeBack()
    open fun contentAlpha(): Float = 1f
    open fun DrawScope.drawOverFront() = Unit

    abstract suspend fun open()
    abstract suspend fun close()

    /** A back gesture takes hold of the pages. */
    abstract fun grab()

    /** [progress] is eased; [drag] is the way of the finger since [grab]. */
    abstract fun move(progress: Float, edge: Int, drag: Offset, timeMillis: Long)
    abstract suspend fun cancel()

    /** The motion is over, or another one replaces it. */
    open fun finish() = Unit

    protected companion object {
        /** A finger that rested this long before it was lifted has no speed. */
        const val REST_MS = 80L
    }
}

/** Position of a page, relative to filling the screen. */
private data class Pose(val scale: Float = 1f, val x: Float = 0f, val y: Float = 0f)

private data class SlideFrame(
    val front: Pose,
    val back: Pose,
    val frontAlpha: Float = 1f,
    val scrim: Float = 0f,
)

private fun lerp(from: Pose, to: Pose, value: Float) = Pose(
    scale = lerp(from.scale, to.scale, value),
    x = lerp(from.x, to.x, value),
    y = lerp(from.y, to.y, value),
)

private fun lerp(from: SlideFrame, to: SlideFrame, value: Float) = SlideFrame(
    front = lerp(from.front, to.front, value),
    back = lerp(from.back, to.back, value),
    frontAlpha = lerp(from.frontAlpha, to.frontAlpha, value),
    scrim = lerp(from.scrim, to.scrim, value),
)

/**
 * Android's own animation between activities, with the values of
 * `CrossActivityBackAnimation` in its window manager: a gesture shrinks the
 * page into a card over the dimmed page behind, which waits to the left. Then
 * the card slides away and fades while the other page takes its place.
 */
internal class SlideMotion(
    front: NavBackStackEntry,
    back: NavBackStackEntry,
    private val metrics: () -> StageMetrics,
    opening: Boolean,
) : PageMotion(front, back) {
    private val waiting get() = Pose(x = -metrics().enteringOffset)

    private var frame by mutableStateOf(
        if (opening) {
            SlideFrame(Pose(x = metrics().enteringOffset), Pose(), frontAlpha = 0f)
        } else {
            SlideFrame(Pose(), waiting)
        },
    )

    /** Shrinks both pages a little more when the gesture was a fling. */
    private val fling = Animatable(1f, FLING_THRESHOLD)
    private var grabbed: SlideFrame? = null
    private var progress = 0f
    private var edge = BackEventCompat.EDGE_LEFT
    private var dragY = 0f
    private var tracker = VelocityTracker1D(isDataDifferential = false)
    private var movedAt = 0L

    override val scrim: Float get() = frame.scrim

    override fun GraphicsLayerScope.placeFront() {
        place(frame.front)
        alpha = frame.frontAlpha
    }

    override fun GraphicsLayerScope.placeBack() = place(frame.back)

    private fun GraphicsLayerScope.place(pose: Pose) {
        val scale = pose.scale * min(fling.value, 1f)
        scaleX = scale
        scaleY = scale
        translationX = pose.x
        translationY = pose.y
        val corner = metrics().screenCorner
        if (corner > 0f) {
            shape = RoundedCornerShape(corner)
            clip = true
        }
    }

    override suspend fun open() {
        val from = frame
        val to = SlideFrame(Pose(), waiting)
        play { time, value ->
            val shown = ((time * DURATION_MS - OPEN_FADE_DELAY_MS) / OPEN_FADE_MS).coerceIn(0f, 1f)
            lerp(from, to, value).copy(frontAlpha = lerp(from.frontAlpha, 1f, shown))
        }
    }

    override suspend fun close() {
        val from = frame
        val metrics = metrics()
        val left = from.front.x + metrics.size.width * (1f - from.front.scale) / 2f
        val to = SlideFrame(Pose(x = left + metrics.enteringOffset), Pose())
        val gesture = grabbed != null && progress > 0f
        val rested = SystemClock.uptimeMillis() - movedAt > REST_MS
        val velocity = if (rested) 0f else tracker.calculateVelocity() * FLING_FACTOR
        coroutineScope {
            val bounce = launch {
                if (!gesture) return@launch
                val least = if (progress < SHORT_GESTURE) SHORT_GESTURE_FLING else 0f
                fling.animateTo(
                    targetValue = 1f,
                    animationSpec = spring(FLING_DAMPING, Spring.StiffnessLow, FLING_THRESHOLD),
                    initialVelocity = -velocity.coerceIn(least, MAX_FLING),
                )
            }
            play { time, value ->
                lerp(from, to, value).copy(
                    frontAlpha = from.frontAlpha * max(1f - time * CLOSE_FADE_SPEED, 0f),
                    scrim = from.scrim * (1f - time),
                )
            }
            bounce.cancel()
        }
    }

    private suspend fun play(frameAt: (time: Float, value: Float) -> SlideFrame) {
        animate(0f, 1f, animationSpec = tween(DURATION_MS, easing = LinearEasing)) { time, _ ->
            frame = frameAt(time, Emphasized.transform(time))
        }
    }

    override fun grab() {
        grabbed = frame
        progress = 0f
        tracker = VelocityTracker1D(isDataDifferential = false)
    }

    override fun move(progress: Float, edge: Int, drag: Offset, timeMillis: Long) {
        this.edge = edge
        dragY = drag.y
        tracker.addDataPoint(timeMillis, progress)
        movedAt = timeMillis
        follow(progress)
    }

    private fun follow(value: Float) {
        progress = value
        val held = gestureFrame(value)
        // Pages caught while they were still moving join the finger on its way.
        frame = grabbed?.let { lerp(it, held, min(1f, value / JOIN_PROGRESS)) } ?: held
    }

    private fun gestureFrame(value: Float): SlideFrame {
        val metrics = metrics()
        val size = metrics.size
        val scale = lerp(1f, GESTURE_SCALE, value)
        // From the left edge the card moves to the right side; otherwise it stays centered.
        val toSide = if (edge == BackEventCompat.EDGE_RIGHT) {
            0f
        } else {
            size.width * (1f - GESTURE_SCALE) / 2f - metrics.margin
        }
        val half = size.height / 2f
        val reach = if (half > 0f) min(half, abs(dragY)) / half else 0f
        val decelerated = 1f - (1f - reach) * (1f - reach)
        val room = max(0f, size.height * (1f - scale) / 2f - metrics.margin)
        val y = room * decelerated * sign(dragY)
        return SlideFrame(
            front = Pose(scale, toSide * value, y),
            back = Pose(scale, -metrics.enteringOffset, y),
            scrim = if (value > 0f) metrics.scrim else 0f,
        )
    }

    override suspend fun cancel() {
        grabbed = null
        animate(
            initialValue = progress,
            targetValue = 0f,
            animationSpec = spring(Spring.DampingRatioNoBouncy, Spring.StiffnessMedium, CANCEL_THRESHOLD),
        ) { value, _ -> follow(value.coerceAtLeast(0f)) }
    }

    private companion object {
        const val GESTURE_SCALE = 0.9f
        const val DURATION_MS = 450
        const val CLOSE_FADE_SPEED = 5f

        // Of the system's activity_open_enter animation.
        const val OPEN_FADE_DELAY_MS = 50f
        const val OPEN_FADE_MS = 83f

        /** Twice the share of the scale that a gesture covers. */
        const val FLING_FACTOR = 0.2f
        const val FLING_DAMPING = 0.75f
        const val FLING_THRESHOLD = 0.0005f
        const val MAX_FLING = 10f
        const val SHORT_GESTURE = 0.1f
        const val SHORT_GESTURE_FLING = 1.2f

        const val JOIN_PROGRESS = 0.15f
        const val CANCEL_THRESHOLD = 0.0005f

        /** The system's emphasized interpolator: a quick start and a long landing. */
        val Emphasized: Easing = run {
            val turnTime = 1f / 6f
            val turnValue = 0.4f
            val start = CubicBezierEasing(0.3f, 0f, 0.8f, 0.15f)
            val landing = CubicBezierEasing(0.05f, 0.7f, 0.1f, 1f)
            Easing { time ->
                if (time < turnTime) {
                    turnValue * start.transform(time / turnTime)
                } else {
                    lerp(turnValue, 1f, landing.transform((time - turnTime) / (1f - turnTime)))
                }
            }
        }
    }
}
