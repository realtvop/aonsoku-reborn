package github.realtvop.aonsoku.ui.player

import androidx.compose.animation.core.AnimationSpec
import androidx.compose.animation.core.animate
import androidx.compose.animation.core.spring
import androidx.compose.foundation.gestures.detectHorizontalDragGestures
import androidx.compose.foundation.layout.Box
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.runtime.Composable
import androidx.compose.runtime.LaunchedEffect
import androidx.compose.runtime.SideEffect
import androidx.compose.runtime.Stable
import androidx.compose.runtime.getValue
import androidx.compose.runtime.key
import androidx.compose.runtime.mutableFloatStateOf
import androidx.compose.runtime.mutableIntStateOf
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.remember
import androidx.compose.runtime.rememberCoroutineScope
import androidx.compose.runtime.rememberUpdatedState
import androidx.compose.runtime.setValue
import androidx.compose.runtime.snapshotFlow
import androidx.compose.runtime.staticCompositionLocalOf
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.draw.drawWithContent
import androidx.compose.ui.graphics.drawscope.clipRect
import androidx.compose.ui.graphics.graphicsLayer
import androidx.compose.ui.hapticfeedback.HapticFeedbackType
import androidx.compose.ui.input.pointer.pointerInput
import androidx.compose.ui.input.pointer.util.VelocityTracker
import androidx.compose.ui.input.pointer.util.addPointerInputChange
import androidx.compose.ui.layout.onSizeChanged
import androidx.compose.ui.platform.LocalDensity
import androidx.compose.ui.platform.LocalHapticFeedback
import androidx.compose.ui.platform.LocalLayoutDirection
import androidx.compose.ui.semantics.clearAndSetSemantics
import androidx.compose.ui.unit.Density
import androidx.compose.ui.unit.Dp
import androidx.compose.ui.unit.LayoutDirection
import androidx.compose.ui.unit.dp
import androidx.lifecycle.compose.collectAsStateWithLifecycle
import github.realtvop.aonsoku.LocalAppGraph
import github.realtvop.aonsoku.player.PlayerController
import github.realtvop.aonsoku.player.PlayerState
import github.realtvop.aonsoku.plugins.audio.QueueSong
import kotlin.math.abs
import kotlin.math.max
import kotlinx.coroutines.CoroutineScope
import kotlinx.coroutines.Job
import kotlinx.coroutines.flow.first
import kotlinx.coroutines.launch
import kotlinx.coroutines.withTimeoutOrNull

/** The two lines that name a song; [isDevice] when the second one is where it plays. */
internal data class TrackLabel(val title: String, val subtitle: String, val isDevice: Boolean = false)

private val QueueSong.label: TrackLabel get() = TrackLabel(title, artist)

/** The songs a swipe goes between, as they were when it began. */
internal class TrackPages(val current: TrackLabel, val previous: QueueSong?, val next: QueueSong?)

/**
 * Changing the song by a sideways swipe, as on iOS (`PlayerTrackPager`): the
 * song's name follows the finger with the names of its neighbors beside it, and
 * the cover and the controls stay. Dragged to the left (in reading direction)
 * it brings the next queued song, to the right the one before in the queue.
 * All distances are in pixels in reading direction.
 */
@Stable
internal class TrackSwipeState(
    private val scope: CoroutineScope,
    private val player: PlayerController,
    private val density: Density,
    private val onArmed: () -> Unit,
) {
    var offset by mutableFloatStateOf(0f)
        private set

    /** Not null while the names are out of their place. */
    var pages: TrackPages? by mutableStateOf(null)
        private set

    /** Counts the songs swiped to, whose names are in place already and must not come in again. */
    var landings by mutableIntStateOf(0)
        private set

    /** What the screen shows, which is a little later than what the player has. */
    var label = TrackLabel("", "")
    var songId: String? by mutableStateOf(null)

    /** The width of a name. */
    var width = 0

    private var dragged = 0f
    private var isDragging = false
    private var isSettling = false

    /** Which way letting go would change the song: -1 to the next, 1 to the previous, 0 neither. */
    private var armed = 0
    private var motion: Job? = null

    internal val stride: Float get() = max(width, 1) + with(density) { TrackSpacing.toPx() }

    private val threshold: Float
        get() = with(density) { (width * 0.24f).coerceIn(MinThreshold.toPx(), MaxThreshold.toPx()) }

    fun begin() {
        if (isSettling || width == 0) return
        motion?.cancel()
        val state = player.state.value
        pages = TrackPages(
            current = label,
            previous = state.previousContextIndex?.let(state.contextSongs::getOrNull),
            next = state.nextSong,
        )
        // On its way back from another swipe, it is caught where it is.
        dragged = offset
        armed = 0
        isDragging = true
    }

    fun dragBy(delta: Float) {
        if (!isDragging) return
        dragged += delta
        val limited = dragged.coerceIn(-stride, stride)
        val hasSong = destination() != null
        offset = if (hasSong) limited else limited * RUBBER_BAND
        val crossed = if (hasSong && abs(dragged) >= threshold) side() else 0
        if (crossed != 0 && crossed != armed) onArmed()
        armed = crossed
    }

    /** Lets go at [velocity] in pixels per second. */
    fun release(velocity: Float) {
        if (!isDragging) return
        isDragging = false
        val song = destination()
        val distance = abs(dragged)
        // About where the finger would have come to rest.
        val projected = side() * (dragged + velocity * PROJECTION_SECONDS)
        val commits = distance >= threshold || with(density) {
            distance >= MinFlingDistance.toPx() && projected >= max(width * 0.65f, MinProjection.toPx())
        }
        if (song == null || !commits) return comeBack()
        val previous = side() > 0
        // Forward the core passes over songs it cannot load by itself.
        if (previous && player.refuseUnavailable(song.id)) return comeBack()
        if (armed == 0) onArmed()
        settle(song, previous, velocity)
    }

    fun cancel() {
        if (!isDragging) return
        isDragging = false
        comeBack()
    }

    /** The song changed by itself: what the finger holds is no longer the current one. */
    fun onSongChanged() {
        if (isSettling || pages == null) return
        motion?.cancel()
        isDragging = false
        rest()
    }

    private fun side(): Int = if (dragged < 0f) -1 else 1

    private fun destination(): QueueSong? = if (dragged < 0f) pages?.next else pages?.previous

    private fun settle(song: QueueSong, previous: Boolean, velocity: Float) {
        isSettling = true
        motion = scope.launch {
            try {
                if (previous) {
                    player.state.value.previousContextIndex?.let(player::playFromContext)
                } else {
                    player.next()
                }
                slide(if (previous) stride else -stride, SettleSpec, velocity)
                // The name that slid in stands for the song until the player has moved on to it.
                withTimeoutOrNull(ARRIVAL_MS) { snapshotFlow { songId }.first { it == song.id } }
                landings++
            } finally {
                isSettling = false
                rest()
            }
        }
    }

    private fun comeBack() {
        motion = scope.launch {
            slide(0f, ReturnSpec)
            rest()
        }
    }

    private fun rest() {
        offset = 0f
        pages = null
    }

    private suspend fun slide(target: Float, spec: AnimationSpec<Float>, velocity: Float = 0f) =
        animate(offset, target, velocity, spec) { value, _ -> offset = value }

    private companion object {
        val TrackSpacing = 32.dp
        val MinThreshold = 36.dp
        val MaxThreshold = 72.dp
        val MinFlingDistance = 12.dp
        val MinProjection = 60.dp

        /** How much of a drag shows when there is no song in its direction. */
        const val RUBBER_BAND = 0.12f
        const val PROJECTION_SECONDS = 0.25f

        /** How long to wait for the song after its name has slid in. */
        const val ARRIVAL_MS = 600L

        // The springs of the iOS player: 0.24s and 0.22s with hardly a bounce.
        val SettleSpec = spring(0.95f, 685f, 1f)
        val ReturnSpec = spring(0.92f, 815f, 1f)
    }
}

/** The swipe of the full-screen player, which its cover and the song's name share. */
internal val LocalTrackSwipe = staticCompositionLocalOf<TrackSwipeState?> { null }

/** Swipes between the songs around the current one of [state], which is shown as [label]. */
@Composable
internal fun rememberTrackSwipe(state: PlayerState, label: TrackLabel): TrackSwipeState {
    val graph = LocalAppGraph.current
    val scope = rememberCoroutineScope()
    val density = LocalDensity.current
    val haptics = LocalHapticFeedback.current
    val settings by graph.settings.state.collectAsStateWithLifecycle()
    val hapticsEnabled by rememberUpdatedState(settings.hapticFeedback)
    val swipe = remember(graph, scope, density, haptics) {
        TrackSwipeState(scope, graph.player, density) {
            if (hapticsEnabled) haptics.performHapticFeedback(HapticFeedbackType.GestureThresholdActivate)
        }
    }
    val songId = state.current?.id
    SideEffect {
        swipe.label = label
        swipe.songId = songId
    }
    LaunchedEffect(swipe, songId) { swipe.onSongChanged() }
    return swipe
}

/** Where a finger can swipe to another song; without a [swipe], nowhere. */
@Composable
internal fun Modifier.trackSwipe(swipe: TrackSwipeState?): Modifier {
    if (swipe == null) return this
    val direction = readingDirection()
    return pointerInput(swipe, direction) {
        val velocity = VelocityTracker()
        // Not a draggable, which cannot tell a finger that let go from one
        // that the system's back gesture took over.
        detectHorizontalDragGestures(
            onDragStart = {
                velocity.resetTracking()
                swipe.begin()
            },
            onDragEnd = { swipe.release(velocity.calculateVelocity().x * direction) },
            onDragCancel = swipe::cancel,
        ) { change, amount ->
            velocity.addPointerInputChange(change)
            swipe.dragBy(amount * direction)
        }
    }
}

/**
 * The name of the current song, [label], and during a swipe those of the songs
 * around it, each drawn by [page]. They are cut off at the end, and may reach
 * [overflow] past the start, into the space before them.
 */
@Composable
internal fun TrackPager(
    swipe: TrackSwipeState,
    label: TrackLabel,
    overflow: Dp,
    modifier: Modifier = Modifier,
    page: @Composable (TrackLabel) -> Unit,
) {
    val direction = readingDirection()
    val pages = swipe.pages
    Box(
        modifier = modifier
            .onSizeChanged { swipe.width = it.width }
            .drawWithContent {
                val before = overflow.toPx()
                clipRect(
                    left = if (direction > 0f) -before else 0f,
                    top = -size.height,
                    right = size.width + if (direction > 0f) 0f else before,
                    bottom = 2 * size.height,
                ) { this@drawWithContent.drawContent() }
            },
    ) {
        Box(modifier = Modifier.fillMaxWidth().graphicsLayer { translationX = direction * swipe.offset }) {
            key(swipe.landings) { page(pages?.current ?: label) }
        }
        if (pages != null) {
            for ((song, side) in listOf(pages.previous to -1, pages.next to 1)) {
                if (song == null) continue
                Box(
                    modifier = Modifier
                        .matchParentSize()
                        .graphicsLayer { translationX = direction * (swipe.offset + side * swipe.stride) }
                        .clearAndSetSemantics { },
                    contentAlignment = Alignment.CenterStart,
                ) { page(song.label) }
            }
        }
    }
}

@Composable
private fun readingDirection(): Float = if (LocalLayoutDirection.current == LayoutDirection.Rtl) -1f else 1f
