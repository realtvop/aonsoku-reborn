package github.realtvop.aonsoku.ui.player

import androidx.compose.animation.core.Animatable
import androidx.compose.animation.core.EaseInOut
import androidx.compose.animation.core.EaseOut
import androidx.compose.animation.core.LinearEasing
import androidx.compose.animation.core.animateDpAsState
import androidx.compose.animation.core.animateFloat
import androidx.compose.animation.core.animateFloatAsState
import androidx.compose.animation.core.infiniteRepeatable
import androidx.compose.animation.core.rememberInfiniteTransition
import androidx.compose.animation.core.tween
import androidx.compose.foundation.Canvas
import androidx.compose.foundation.gestures.awaitEachGesture
import androidx.compose.foundation.gestures.awaitFirstDown
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.height
import androidx.compose.material3.MaterialTheme
import androidx.compose.runtime.Composable
import androidx.compose.runtime.LaunchedEffect
import androidx.compose.runtime.Stable
import androidx.compose.runtime.State
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableFloatStateOf
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.remember
import androidx.compose.runtime.rememberCoroutineScope
import androidx.compose.runtime.rememberUpdatedState
import androidx.compose.runtime.setValue
import androidx.compose.runtime.withFrameNanos
import androidx.compose.ui.Modifier
import androidx.compose.ui.geometry.Offset
import androidx.compose.ui.geometry.RoundRect
import androidx.compose.ui.geometry.Size
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.graphics.Path
import androidx.compose.ui.graphics.drawscope.DrawScope
import androidx.compose.ui.graphics.drawscope.clipPath
import androidx.compose.ui.graphics.drawscope.clipRect
import androidx.compose.ui.graphics.drawscope.scale
import androidx.compose.ui.hapticfeedback.HapticFeedbackType
import androidx.compose.ui.input.pointer.pointerInput
import androidx.compose.ui.platform.LocalHapticFeedback
import androidx.compose.ui.platform.LocalLayoutDirection
import androidx.compose.ui.semantics.ProgressBarRangeInfo
import androidx.compose.ui.semantics.contentDescription
import androidx.compose.ui.semantics.disabled
import androidx.compose.ui.semantics.progressBarRangeInfo
import androidx.compose.ui.semantics.semantics
import androidx.compose.ui.semantics.setProgress
import androidx.compose.ui.semantics.stateDescription
import androidx.compose.ui.unit.LayoutDirection
import androidx.compose.ui.unit.dp
import github.realtvop.aonsoku.LocalAppGraph
import kotlinx.coroutines.Job
import kotlinx.coroutines.launch
import kotlin.math.abs
import kotlin.math.cos
import kotlin.math.exp
import kotlin.math.min
import kotlin.math.sin
import kotlin.math.sqrt

private val SliderHeight = 32.dp
private val TrackHeight = 7.dp
private val HeldTrackHeight = 12.dp
private const val RANGE_ALPHA = 0.8f
private const val DISABLED_ALPHA = 0.38f

/** How long the bar takes to a volume that was changed elsewhere. */
private const val FOLLOW_MS = 180

/** A finger that rests this long before it lifts throws nothing. */
private const val REST_MS = 80L

// The buffering stripes every player shares: bands 6dp across at 45°, a
// light and a dark one, moving toward the end of the track by one period
// every 0.6s, faded in and out over 0.25s.
private val BufferingBand = 6.dp
private val BufferingLight = Color.White.copy(alpha = 0.26f)
private val BufferingDark = Color.Black.copy(alpha = 0.3f)
private const val BUFFERING_CYCLE_MS = 600
private const val BUFFERING_FADE_MS = 250

/**
 * How a bar moves under the finger and after it, in fractions of the bar and
 * seconds, like the slider of the iOS players: a throw coasts to a stop, and
 * one that runs into an end stretches the bar and springs back.
 */
internal class SliderMotion {
    var position = 0f
        private set
    private var velocity = 0f

    /** The end it bounces off. */
    private var boundary: Float? = null

    /** The value; it stays at the end while the bar bounces. */
    val progress: Float get() = boundary ?: position.coerceIn(0f, 1f)

    fun reset(to: Float) {
        position = to.coerceIn(0f, 1f)
        velocity = 0f
        boundary = null
    }

    fun drag(by: Float, stretches: Boolean) {
        position += by
        if (!stretches) position = progress
    }

    /** Lets go at [speed]; false when it rests right there. */
    fun release(speed: Float): Boolean {
        velocity = speed.coerceIn(-MAX_SPEED, MAX_SPEED)
        if (position < 0f || position > 1f) boundary = progress
        return boundary != null || abs(velocity) > MIN_SPEED
    }

    /** Moves on by [seconds]; false once it rests. */
    fun advance(seconds: Float): Boolean {
        val dt = seconds.coerceIn(0f, 1f / 30)
        val end = boundary
        if (end != null) {
            // A damped spring solved exactly, so that every frame rate looks alike.
            val frequency = sqrt(STIFFNESS - DAMPING * DAMPING)
            val away = position - end
            val decay = exp(-DAMPING * dt)
            val sine = sin(frequency * dt)
            val cosine = cos(frequency * dt)
            position = end + decay * (away * cosine + (velocity + DAMPING * away) / frequency * sine)
            velocity = decay * (velocity * cosine - (DAMPING * velocity + STIFFNESS * away) / frequency * sine)
            if (abs(position - end) < 0.0001f && abs(velocity) < 0.002f) {
                reset(end)
                return false
            }
            return true
        }
        val decay = exp(-FRICTION * dt)
        position += velocity * (1f - decay) / FRICTION
        velocity *= decay
        if (position < 0f || position > 1f) {
            boundary = progress
        } else if (abs(velocity) < MIN_SPEED) {
            velocity = 0f
            return false
        }
        return true
    }

    /** How far a bar of [width] reaches past its end, giving way less and less up to [limit]. */
    fun stretch(width: Float, limit: Float): Float {
        val distance = (position - progress) * width
        val resisted = abs(distance) * 0.55f
        val amount = limit * resisted / (limit + resisted)
        return if (distance < 0f) -amount else amount
    }

    /** The end that is stretched: -1 the start, 1 the end, 0 neither. */
    val edge: Int
        get() = when {
            boundary == 0f || (boundary == null && position < 0f) -> -1
            boundary == 1f || (boundary == null && position > 1f) -> 1
            else -> 0
        }

    private companion object {
        const val MAX_SPEED = 5f
        const val MIN_SPEED = 0.02f
        const val FRICTION = 8f
        const val DAMPING = 12f
        const val STIFFNESS = 240f
    }
}

/** What a [PlayerSlider] is doing, for what is drawn around it. */
@Stable
class PlayerSliderState {
    /** Held by a finger. */
    var isHeld by mutableStateOf(false)
        internal set

    /** The value while it is dragged or still moves by itself. */
    internal var own by mutableStateOf<Float?>(null)

    /** How far the start and the end of the bar are off their places, in pixels toward the end. */
    var startOffset by mutableFloatStateOf(0f)
        private set
    var endOffset by mutableFloatStateOf(0f)
        private set

    internal val motion = SliderMotion()
    internal var coasting: Job? = null

    internal fun stretch(width: Float, limit: Float) {
        val amount = motion.stretch(width, limit)
        startOffset = if (motion.edge < 0) amount else 0f
        endOffset = if (motion.edge > 0) amount else 0f
    }
}

/**
 * A bar without a thumb, as on iOS: it is not set to where the finger is but
 * moved by as much as the finger moves, from anywhere along it, and grows
 * while it is held. [value] goes from 0 to 1. [onValueChange] follows the
 * finger; [onValueChangeFinished] commits, and only when it was moved.
 *
 * An [elastic] bar coasts on after a throw, stretches at its ends, and eases
 * to a value that changes by itself. While [waiting], moving stripes cover
 * what is not played yet, except while the bar is held.
 */
@Composable
fun PlayerSlider(
    value: Float,
    onValueChange: (Float) -> Unit,
    onValueChangeFinished: (Float) -> Unit,
    label: String,
    modifier: Modifier = Modifier,
    state: PlayerSliderState = remember { PlayerSliderState() },
    secondaryValue: Float? = null,
    enabled: Boolean = true,
    valueText: ((Float) -> String)? = null,
    elastic: Boolean = false,
    waiting: Boolean = false,
) {
    val palette = LocalPlayerPalette.current
    val settings = LocalAppGraph.current.settings
    val haptics = LocalHapticFeedback.current
    val scope = rememberCoroutineScope()
    val rtl = LocalLayoutDirection.current == LayoutDirection.Rtl
    val change by rememberUpdatedState(onValueChange)
    val finish by rememberUpdatedState(onValueChangeFinished)
    val given by rememberUpdatedState(value.coerceIn(0f, 1f))

    val followed = remember { Animatable(value.coerceIn(0f, 1f)) }
    if (elastic) {
        LaunchedEffect(given, state.own == null) {
            if (state.own == null) followed.animateTo(given, tween(FOLLOW_MS, easing = EaseOut))
        }
    }
    val shown = { state.own ?: if (elastic) followed.value else given }

    val stripesAlpha by animateFloatAsState(
        targetValue = if (waiting && !state.isHeld) 1f else 0f,
        animationSpec = tween(BUFFERING_FADE_MS, easing = EaseInOut),
        label = "sliderStripes",
    )
    // The stripes only move while they are shown.
    val stripesShift = if (stripesAlpha > 0f) rememberBufferingShift() else null
    val trackHeight = animateDpAsState(
        targetValue = if (state.isHeld) HeldTrackHeight else TrackHeight,
        animationSpec = MaterialTheme.motionScheme.fastSpatialSpec(),
        label = "sliderTrack",
    )
    val rangeAlpha = animateFloatAsState(
        targetValue = if (state.isHeld) 1f else RANGE_ALPHA,
        animationSpec = MaterialTheme.motionScheme.fastEffectsSpec(),
        label = "sliderRange",
    )
    val trackPath = remember { Path() }

    fun moveTo(progress: Float) {
        val before = state.own
        state.own = progress
        if (before == progress) return
        if ((progress == 0f || progress == 1f) && settings.current.hapticFeedback) {
            haptics.performHapticFeedback(HapticFeedbackType.GestureThresholdActivate)
        }
        change(progress)
    }

    Canvas(
        modifier = modifier
            .fillMaxWidth()
            .height(SliderHeight)
            .semantics(mergeDescendants = true) {
                contentDescription = label
                progressBarRangeInfo = ProgressBarRangeInfo(given, 0f..1f)
                if (valueText != null) stateDescription = valueText(given)
                if (!enabled) disabled()
                setProgress { target ->
                    if (!enabled) return@setProgress false
                    val coerced = target.coerceIn(0f, 1f)
                    onValueChange(coerced)
                    onValueChangeFinished(coerced)
                    true
                }
            }
            .pointerInput(enabled, rtl, elastic) {
                if (!enabled) return@pointerInput
                val stretchLimit = MaxStretch.toPx()
                awaitEachGesture {
                    // Consumed from the start: a finger on the bar neither
                    // pulls the player down nor scrolls anything.
                    val down = awaitFirstDown()
                    down.consume()
                    val from = shown()
                    val motion = state.motion
                    state.coasting?.cancel()
                    motion.reset(from)
                    state.stretch(size.width.toFloat(), stretchLimit)
                    state.own = from
                    state.isHeld = true
                    var time = down.uptimeMillis
                    var movedAt = time
                    var speed = 0f
                    var moved = false
                    var lifted = false
                    try {
                        while (true) {
                            val pointer = awaitPointerEvent().changes.firstOrNull { it.id == down.id } ?: break
                            if (pointer.isConsumed) break
                            val width = size.width.coerceAtLeast(1).toFloat()
                            val by = (pointer.position.x - pointer.previousPosition.x) / width * if (rtl) -1 else 1
                            val seconds = (pointer.uptimeMillis - time) / 1000f
                            if (seconds > 0f) speed += (1f - exp(-seconds / 0.025f)) * (by / seconds - speed)
                            time = pointer.uptimeMillis
                            pointer.consume()
                            if (by != 0f) {
                                movedAt = time
                                moved = true
                                motion.drag(by, stretches = elastic)
                                state.stretch(width, stretchLimit)
                                moveTo(motion.progress)
                            }
                            if (!pointer.pressed) {
                                lifted = true
                                break
                            }
                        }
                    } finally {
                        state.isHeld = false
                        val thrown = if (lifted && time - movedAt <= REST_MS) speed else 0f
                        state.coasting = scope.launch {
                            if (elastic && motion.release(thrown)) {
                                var last = withFrameNanos { it }
                                do {
                                    val now = withFrameNanos { it }
                                    val moves = motion.advance((now - last) / 1e9f)
                                    last = now
                                    state.stretch(size.width.toFloat(), stretchLimit)
                                    moveTo(motion.progress)
                                } while (moves)
                                moved = true
                            }
                            val end = motion.progress
                            if (elastic) followed.snapTo(end)
                            if (moved) finish(end)
                            motion.reset(end)
                            state.stretch(size.width.toFloat(), stretchLimit)
                            state.own = null
                        }
                    }
                }
            },
    ) {
        val stretched = min(maxOf(abs(state.startOffset), abs(state.endOffset)) / MaxStretch.toPx(), 1f)
        val thickness = trackHeight.value.toPx().coerceAtLeast(1f) * (1f - stretched * STRETCH_THINNING)
        val direction = if (rtl) -1f else 1f
        val left = (if (rtl) state.endOffset else state.startOffset) * direction
        val right = size.width + (if (rtl) state.startOffset else state.endOffset) * direction
        val top = (size.height - thickness) / 2f
        val alpha = if (enabled) 1f else DISABLED_ALPHA
        val width = right - left

        fun range(to: Float, color: Color, alpha: Float) {
            val length = width * to.coerceIn(0f, 1f)
            drawRect(color, Offset(if (rtl) right - length else left, top), Size(length, thickness), alpha)
        }

        trackPath.rewind()
        trackPath.addRoundRect(RoundRect(left, top, right, top + thickness, thickness / 2f, thickness / 2f))
        clipPath(trackPath) {
            range(1f, palette.sliderTrack, alpha)
            if (secondaryValue != null) range(secondaryValue, palette.sliderTrack, alpha)
            val played = shown()
            if (stripesShift != null) {
                drawBufferingStripes(
                    shift = stripesShift.value,
                    alpha = stripesAlpha * alpha,
                    from = if (rtl) right - width * played else left + width * played,
                    left = left,
                    right = right,
                    centerY = size.height / 2f,
                    thickness = thickness,
                    rtl = rtl,
                )
            }
            if (enabled) range(played, palette.sliderRange, rangeAlpha.value)
        }
    }
}

private val MaxStretch = 12.dp
private const val STRETCH_THINNING = 0.08f

/**
 * How far the buffering stripes have moved along their period, from 0 to 1,
 * once every 0.6s. With animations removed in the system settings, Compose
 * finishes an infinite transition at once, so the stripes stand still.
 */
@Composable
private fun rememberBufferingShift(): State<Float> =
    rememberInfiniteTransition(label = "bufferingStripes").animateFloat(
        initialValue = 0f,
        targetValue = 1f,
        animationSpec = infiniteRepeatable(tween(BUFFERING_CYCLE_MS, easing = LinearEasing)),
        label = "bufferingShift",
    )

/**
 * Draws the buffering stripes over the track from [from], where the played
 * part ends, to the rounded end of the track: bands leaning forward like "/" that
 * move toward the end of the track, mirrored in right-to-left layouts.
 */
private fun DrawScope.drawBufferingStripes(
    shift: Float,
    alpha: Float,
    from: Float,
    left: Float,
    right: Float,
    centerY: Float,
    thickness: Float,
    rtl: Boolean,
) {
    val band = BufferingBand.toPx()
    // A light and a dark band, measured along the track.
    val period = band * 2f * sqrt(2f)
    val half = thickness / 2f
    clipRect(
        left = if (rtl) left else from,
        top = centerY - half,
        right = if (rtl) from else right,
        bottom = centerY + half,
    ) {
        val middleOfTrack = Offset((left + right) / 2f, centerY)
        scale(scaleX = if (rtl) -1f else 1f, scaleY = 1f, pivot = middleOfTrack) {
            // Each band is a line through the middle of the track at 45°,
            // long enough to reach past its edges.
            val reach = half + band
            fun stripe(middle: Float, color: Color) = drawLine(
                color = color,
                start = Offset(middle - reach, centerY + reach),
                end = Offset(middle + reach, centerY - reach),
                strokeWidth = band,
                alpha = alpha,
            )
            var x = left - period + shift * period
            while (x < right + reach + period) {
                stripe(x, BufferingLight)
                stripe(x + period / 2f, BufferingDark)
                x += period
            }
        }
    }
}
