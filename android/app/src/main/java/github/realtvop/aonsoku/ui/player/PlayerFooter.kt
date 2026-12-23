package github.realtvop.aonsoku.ui.player

import androidx.compose.animation.AnimatedVisibility
import androidx.compose.animation.core.animateFloatAsState
import androidx.compose.animation.core.spring
import androidx.compose.animation.expandVertically
import androidx.compose.animation.fadeIn
import androidx.compose.animation.fadeOut
import androidx.compose.animation.shrinkVertically
import androidx.compose.foundation.gestures.ScrollableState
import androidx.compose.foundation.gestures.awaitEachGesture
import androidx.compose.foundation.gestures.awaitFirstDown
import androidx.compose.foundation.gestures.awaitVerticalTouchSlopOrCancellation
import androidx.compose.foundation.gestures.verticalDrag
import androidx.compose.foundation.layout.Box
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.ColumnScope
import androidx.compose.foundation.layout.WindowInsets
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.layout.safeDrawing
import androidx.compose.runtime.Composable
import androidx.compose.runtime.Stable
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.setValue
import androidx.compose.ui.Modifier
import androidx.compose.ui.geometry.Offset
import androidx.compose.ui.input.nestedscroll.NestedScrollConnection
import androidx.compose.ui.input.nestedscroll.NestedScrollSource
import androidx.compose.ui.input.pointer.PointerEventPass
import androidx.compose.ui.input.pointer.pointerInput
import androidx.compose.ui.input.pointer.positionChange
import androidx.compose.ui.input.pointer.positionChangeIgnoreConsumed
import androidx.compose.ui.input.pointer.util.VelocityTracker
import androidx.compose.ui.layout.Layout
import androidx.compose.ui.semantics.clearAndSetSemantics
import androidx.compose.ui.unit.Constraints
import androidx.compose.ui.unit.Velocity
import androidx.compose.ui.unit.dp
import github.realtvop.aonsoku.player.PlayerState
import kotlin.math.abs
import kotlin.math.roundToInt

/** Space at the sides of everything in the player, which lines up with its bars. */
val PlayerInset = 30.dp

/** A pan over the lyrics this fast hides or shows the controls. */
private val FooterPanSpeed = 450.dp

/**
 * Whether the controls below the tabs show. As on iOS only the lyrics hide
 * them: on a fast pan up, and once by themselves when the lyrics move on with
 * the song. A fast pan down, a tap, another song or another tab bring them back.
 */
@Stable
class PlayerFooterState {
    private var wantsHidden by mutableStateOf(false)
    private var hidByItself = false

    /** The lyrics are shown, with the controls below them. */
    internal var canHide by mutableStateOf(false)

    val isHidden: Boolean get() = canHide && wantsHidden

    /** Whether the touch on the lyrics began with the controls hidden: it may bring them back, no more. */
    internal var touchedHidden = false

    fun show() {
        wantsHidden = false
    }

    fun hide() {
        if (canHide) wantsHidden = true
    }

    /** The lyrics moved on with the song. */
    fun lyricsFollowed() {
        if (!canHide || hidByItself) return
        hidByItself = true
        wantsHidden = true
    }

    /** Another tab, or the player opens: the lyrics may hide the controls by themselves again. */
    fun reset() {
        wantsHidden = false
        hidByItself = false
    }
}

/** [body] above [footer], taking its room while that is hidden below the screen. */
@Composable
internal fun PlayerPages(
    state: PlayerFooterState,
    modifier: Modifier = Modifier,
    body: @Composable () -> Unit,
    footer: @Composable ColumnScope.() -> Unit,
) {
    val hidden = animateFloatAsState(
        targetValue = if (state.isHidden) 1f else 0f,
        // Without a bounce, which would show a gap below the controls.
        animationSpec = spring(1f, 500f, 0.0005f),
        label = "playerFooter",
    )
    val insets = WindowInsets.safeDrawing
    Layout(
        content = {
            Box(propagateMinConstraints = true) { body() }
            Column(
                modifier = Modifier
                    .then(if (state.isHidden) Modifier.clearAndSetSemantics { } else Modifier)
                    .padding(horizontal = PlayerInset),
                content = footer,
            )
        },
        modifier = modifier,
    ) { (page, controls), constraints ->
        val width = constraints.maxWidth
        val height = constraints.maxHeight
        val below = controls.measure(Constraints(minWidth = width, maxWidth = width, maxHeight = height))
        val room = (height - below.height * (1f - hidden.value)).roundToInt().coerceIn(0, height)
        val above = page.measure(Constraints.fixed(width, room))
        layout(width, height) {
            above.place(0, 0)
            below.placeWithLayer(0, height - below.height) {
                translationY = hidden.value * (below.height + insets.getBottom(this))
            }
        }
    }
}

/**
 * Seek bar, transport and volume, in one place below every tab, unless they
 * are not [shown]. On a [short] screen they are lower, and the volume is left to
 * its keys unless there is room for its bar ([volume]).
 */
@Composable
internal fun ColumnScope.PlaybackControls(
    state: PlayerState,
    short: Boolean,
    shown: Boolean,
    visible: Boolean,
    volume: Boolean = !short,
) {
    AnimatedVisibility(
        visible = shown,
        enter = expandVertically() + fadeIn(),
        exit = shrinkVertically() + fadeOut(),
    ) {
        Column {
            val progress = Modifier.risesWithPlayer(2)
            if (state.isRadio) LiveProgress(progress) else PlayerProgress(progress)
            TransportControls(
                state = state,
                modifier = Modifier.risesWithPlayer(3).padding(top = 8.dp),
                short = short,
            )
            if (volume) VolumeBar(modifier = Modifier.risesWithPlayer(4).padding(top = 14.dp), visible = visible)
        }
    }
}

/** Lets pans and taps on the lyrics in [list] hide and show the controls. It only watches the fingers. */
internal fun Modifier.movesFooter(footer: PlayerFooterState, list: ScrollableState): Modifier =
    pointerInput(footer, list) {
        val fast = FooterPanSpeed.toPx()
        awaitEachGesture {
            val down = awaitFirstDown(requireUnconsumed = false, pass = PointerEventPass.Initial)
            footer.touchedHidden = footer.isHidden
            val tracker = VelocityTracker()
            var moved = Offset.Zero
            var panned = false
            tracker.addPosition(down.uptimeMillis, moved)
            while (true) {
                val change = awaitPointerEvent(PointerEventPass.Initial).changes
                    .firstOrNull { it.id == down.id } ?: break
                if (!change.pressed) {
                    if (!panned && !change.isConsumed) footer.show()
                    break
                }
                moved += change.positionChangeIgnoreConsumed()
                tracker.addPosition(change.uptimeMillis, moved)
                panned = panned || moved.getDistance() > viewConfiguration.touchSlop
                if (!panned) continue
                val speed = tracker.calculateVelocity()
                if (abs(speed.y) < fast || abs(speed.y) <= abs(speed.x)) continue
                if (speed.y > 0f) footer.show() else if (list.canScrollForward) footer.hide()
            }
        }
    }

/** Lyrics that are at their top pull the player down with them; [onRelease] gets the speed it is let go at. */
internal class PullFromTop(
    private val motion: PlayerMotion,
    private val footer: PlayerFooterState,
    private val canPull: () -> Boolean,
    private val onRelease: (Float) -> Unit,
) : NestedScrollConnection {
    private var pulling = false

    override fun onPreScroll(available: Offset, source: NestedScrollSource): Offset {
        if (!pulling || source != NestedScrollSource.UserInput) return Offset.Zero
        val by = available.y.coerceAtLeast(-motion.pull)
        motion.dragBy(by)
        if (motion.pull <= 0f) pulling = false
        return Offset(0f, by)
    }

    override fun onPostScroll(consumed: Offset, available: Offset, source: NestedScrollSource): Offset {
        if (pulling || source != NestedScrollSource.UserInput || available.y <= 0f) return Offset.Zero
        if (footer.touchedHidden || !canPull()) return Offset.Zero
        pulling = true
        motion.dragBy(available.y)
        return Offset(0f, available.y)
    }

    override suspend fun onPreFling(available: Velocity): Velocity {
        if (!pulling) return Velocity.Zero
        pulling = false
        onRelease(available.y)
        return available
    }
}

/** A row that pulls the player down where the list around it has nothing left to scroll to. */
internal fun Modifier.pullsPlayer(
    motion: PlayerMotion,
    canPull: () -> Boolean,
    onRelease: (Float) -> Unit,
): Modifier = pointerInput(motion) {
    awaitEachGesture {
        val down = awaitFirstDown(requireUnconsumed = false)
        if (!canPull()) return@awaitEachGesture
        // The row moves along, so the way is added up instead of read off.
        val tracker = VelocityTracker()
        var way = 0f
        tracker.addPosition(down.uptimeMillis, Offset.Zero)
        var over = 0f
        val start = awaitVerticalTouchSlopOrCancellation(down.id) { change, slop ->
            if (slop > 0f) {
                change.consume()
                over = slop
            }
        } ?: return@awaitEachGesture
        motion.dragBy(over)
        val lifted = verticalDrag(start.id) { change ->
            val by = change.positionChange().y
            change.consume()
            way += by
            tracker.addPosition(change.uptimeMillis, Offset(0f, way))
            motion.dragBy(by)
        }
        onRelease(if (lifted) tracker.calculateVelocity().y else 0f)
    }
}
