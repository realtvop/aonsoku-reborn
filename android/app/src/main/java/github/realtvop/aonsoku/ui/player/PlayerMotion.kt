package github.realtvop.aonsoku.ui.player

import androidx.compose.animation.core.Animatable
import androidx.compose.animation.core.AnimationVector1D
import androidx.compose.animation.core.spring
import androidx.compose.foundation.shape.CornerBasedShape
import androidx.compose.runtime.Composable
import androidx.compose.runtime.LaunchedEffect
import androidx.compose.runtime.Stable
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.setValue
import androidx.compose.runtime.staticCompositionLocalOf
import androidx.compose.ui.Modifier
import androidx.compose.ui.geometry.CornerRadius
import androidx.compose.ui.geometry.Offset
import androidx.compose.ui.geometry.Rect
import androidx.compose.ui.geometry.RoundRect
import androidx.compose.ui.geometry.Size
import androidx.compose.ui.geometry.lerp
import androidx.compose.ui.graphics.Path
import androidx.compose.ui.graphics.Shape
import androidx.compose.ui.graphics.drawscope.DrawScope
import androidx.compose.ui.graphics.drawscope.clipPath
import androidx.compose.ui.graphics.drawscope.translate
import androidx.compose.ui.graphics.graphicsLayer
import androidx.compose.ui.graphics.layer.GraphicsLayer
import androidx.compose.ui.graphics.layer.drawLayer
import androidx.compose.ui.graphics.painter.Painter
import androidx.compose.ui.layout.LayoutCoordinates
import androidx.compose.ui.layout.layout
import androidx.compose.ui.layout.onGloballyPositioned
import androidx.compose.ui.platform.LocalContext
import androidx.compose.ui.platform.LocalDensity
import androidx.compose.ui.platform.LocalResources
import androidx.compose.ui.unit.Density
import androidx.compose.ui.unit.dp
import androidx.compose.ui.util.lerp
import coil3.SingletonImageLoader
import coil3.compose.asPainter
import coil3.request.ImageRequest
import coil3.request.SuccessResult
import github.realtvop.aonsoku.data.image.CoverArt
import github.realtvop.aonsoku.data.runSuspendCatching
import github.realtvop.aonsoku.ui.navigation.drawCropped
import github.realtvop.aonsoku.ui.navigation.ramp
import kotlin.math.abs
import kotlin.math.exp
import kotlin.math.max
import kotlin.math.min
import kotlinx.coroutines.CoroutineScope
import kotlinx.coroutines.CoroutineStart
import kotlinx.coroutines.Job
import kotlinx.coroutines.launch

/** Where a tab of the player shows the cover of the current song. */
class PlayerCoverSlot {
    // Observed: what waits for a tab to be laid out has to be drawn again then.
    internal var coordinates: LayoutCoordinates? by mutableStateOf(null)
    internal var shape: Shape? = null

    /** Where it last was, for a tab that is gone before the cover has landed. */
    internal var last: Rect? = null
}

/**
 * The mini player growing into the full-screen player and back. One surface
 * goes between the two, their contents fade into each other on it, and a
 * single cover flies from one place to the other. A finger can take hold of it
 * at any time: pulling up on the mini player, or down on the open one, which
 * keeps its size until it is let go.
 */
@Stable
class PlayerMotion(
    private val scope: CoroutineScope,
    open: Boolean,
    internal val screenCorner: () -> Float,
) {
    /** 0 is open, 1 is the mini player; a little beyond either while it bounces. */
    private val flight = Animatable(if (open) 0f else 1f, FRACTION_THRESHOLD)

    /** How far a finger or a back gesture pulled the open player down, in pixels. */
    private val pulled = Animatable(0f, 0.5f)

    internal val pull: Float get() = pulled.value

    /** At rest as the mini player, which then draws itself. */
    var isDocked by mutableStateOf(!open)
        private set

    /** Where the player is going, or is. */
    var isOpening = open
        private set

    /** Comes from below the screen: there is no mini player to grow out of. */
    private var isSliding by mutableStateOf(false)
    private var settling: Job? = null

    /** The area of the whole shell, which the open player fills. */
    internal var host: LayoutCoordinates? = null

    internal var miniPlayer: LayoutCoordinates? = null
    internal var miniCoverSlot: LayoutCoordinates? = null
    internal var miniCoverShape: Shape? = null
    internal var miniCorner: Density.() -> Float = { 0f }
    internal var miniContent: GraphicsLayer? = null
    private var lastMini: Rect? = null

    /** The cover as the mini player has loaded it, which is small. */
    internal var miniCover: Painter? by mutableStateOf(null)

    /** The cover of [coverArt] in the size of the open player. */
    internal var cover: Painter? by mutableStateOf(null)
    internal var coverArt: CoverArt? by mutableStateOf(null)

    private val slots = PlayerTab.entries.associateWith { PlayerCoverSlot() }
    internal var tab = PlayerTab.Playing
    internal var tabs: PlayerTabMotion? by mutableStateOf(null)
    internal var content: LayoutCoordinates? = null
    private val coverPath = Path()

    /** The mini player leaves its place to the moving surface. */
    val hidesMiniPlayer: Boolean get() = !isDocked && !isSliding

    /** 0 while the player is open, 1 while it is the mini player. */
    val closed: Float get() = flight.value.coerceIn(0f, 1f)

    internal fun slot(tab: PlayerTab): PlayerCoverSlot = slots.getValue(tab)

    /** The large cover, when it is the one of [art]. */
    fun coverOf(art: CoverArt): Painter? = cover.takeIf { coverArt == art }

    /**
     * The size of [host]. Observed: when the screen turns, the surface is cropped
     * anew though nothing moves it.
     */
    internal var size: Size by mutableStateOf(Size.Zero)

    private fun boundsOf(element: LayoutCoordinates?): Rect? {
        val host = host?.takeIf { it.isAttached } ?: return null
        return element?.takeIf { it.isAttached && it.size.width > 0 }
            ?.let { host.localBoundingBoxOf(it, clipBounds = false) }
    }

    /** The place of the mini player, or where it last was. */
    private fun mini(): Rect? {
        boundsOf(miniPlayer)?.let { lastMini = it }
        return lastMini
    }

    /** The open player as it is held by a finger or a back gesture. */
    private fun held(): Rect = Rect(Offset(0f, max(pulled.value, 0f)), size)

    /** The surface of the player. */
    internal fun Density.surface(): Rect {
        val held = held()
        if (isSliding) return held.translate(0f, closed * size.height)
        val mini = mini() ?: return held
        return lerp(held, mini, closed)
            .translate(0f, bounce(flight.value - 1f, mini.top, LandingBounce.toPx()))
    }

    internal fun Density.corner(): Float {
        val moved = max(flight.value * CORNER_SPEED, pulled.value / CornerDistance.toPx())
        val lifted = max(screenCorner(), LiftedCorner.toPx()) * moved.coerceIn(0f, 1f)
        return if (isSliding) lifted else lerp(lifted, miniCorner(), closed)
    }

    /** The open player's content sticks to the top of the surface and follows its width. */
    internal fun Density.contentOffset(surface: Rect): Offset =
        surface.topLeft - Offset(0f, bounce(-flight.value, size.height, OpeningBounce.toPx()))

    internal fun contentScale(surface: Rect): Float = if (size.width > 0f) surface.width / size.width else 1f

    internal val contentAlpha: Float
        get() = if (isSliding) 1f else 1f - ramp(flight.value, 0f, 0.4f)

    /** How much of the mini player's color the surface has. */
    internal val miniTint: Float
        get() = if (isSliding) 0f else ramp(flight.value, 0.2f, 0.9f)

    internal val scrim: Float
        get() {
            val height = size.height
            val away = if (height > 0f) (pulled.value / height).coerceIn(0f, 1f) else 0f
            return SCRIM * (1f - closed) * (1f - away)
        }

    /** The status bar is over the player. */
    internal val coversTop: Boolean
        get() = with(Density(1f)) { !isDocked && surface().top <= size.height * TOP_FRACTION }

    /** The place of the cover on [tab], within the open player, unless it has scrolled away. */
    private fun coverOn(tab: PlayerTab): Rect? {
        val slot = slots.getValue(tab)
        val content = content?.takeIf { it.isAttached } ?: return null
        val place = slot.coordinates?.takeIf { it.isAttached }
            ?: return slot.last.takeIf { tabs?.isMoving == true }
        val whole = content.localBoundingBoxOf(place, clipBounds = false)
        val visible = content.localBoundingBoxOf(place, clipBounds = true)
        return whole.takeIf { whole.height > 0f && visible.height >= whole.height / 2f }
            .also { slot.last = it }
    }

    /** The cover's place within the open player, also between two tabs. */
    private fun coverInContent(): Rect? {
        val moving = tabs?.takeIf { it.isMoving } ?: return coverOn(tab)
        return moving.cover(
            slot = ::coverOn,
            near = { one, other -> abs(one.top - other.top) < one.height / 8f },
            mix = ::lerp,
        )
    }

    /** How far the flying cover reaches past its place in the current song's row. */
    internal val coverBesideRow: Float
        get() {
            val row = tabs?.row?.let(::coverOn) ?: return 0f
            return max((coverInContent() ?: return 0f).right - row.right, 0f)
        }

    private fun Density.coverCorner(): Float {
        val corner = { tab: PlayerTab ->
            val slot = slots.getValue(tab)
            coverOn(tab)?.let {
                // Measured at its full size: a cover may be drawn smaller.
                val width = slot.coordinates?.size?.width?.toFloat() ?: it.width
                val scale = if (width > 0f) it.width / width else 1f
                slot.shape.corner(it.size / scale, this) * scale
            }
        }
        val moving = tabs?.takeIf { it.isMoving }
        val value = if (moving != null) moving.cover(corner, { _, _ -> true }, ::lerp) else corner(tab)
        return max(value ?: 0f, 0f)
    }

    /** Whether one cover flies between the two players or two tabs, which then hide theirs. */
    internal val coverFlies: Boolean
        get() {
            if (isDocked || (cover ?: miniCover) == null) return false
            val leaves = flight.value != 0f && !isSliding
            if (!leaves && tabs?.isMoving != true) return false
            return coverInContent() != null && (!leaves || boundsOf(miniCoverSlot) != null)
        }

    /** The flying cover. */
    private fun Density.coverInFlight(): Rect? {
        val from = coverInContent() ?: return null
        // From where the cover is while the player is held, not from the
        // surface that moves away with the rest of the content.
        val held = if (isSliding) surface() else held()
        val scale = contentScale(held)
        val open = Rect(contentOffset(held) + from.topLeft * scale, from.size * scale)
        if (isSliding || flight.value == 0f) return open
        val to = boundsOf(miniCoverSlot) ?: return null
        val landing = to.translate(0f, bounce(flight.value - 1f, to.top, LandingBounce.toPx()))
        return lerp(open, landing, closed)
    }

    /** The mini player's content, beside the cover all the way and not under it. */
    internal fun DrawScope.drawMiniContent() {
        val layer = miniContent?.takeIf { !it.isReleased && it.size.width > 0 } ?: return
        val alpha = ramp(flight.value, 0.65f, 0.95f)
        if (isSliding || alpha <= 0f) return
        val cover = if (coverFlies) coverInFlight() else null
        val slot = boundsOf(miniCoverSlot)
        val mini = mini()
        val place = if (cover != null && slot != null && mini != null) {
            mini.topLeft + cover.centerRight - slot.centerRight
        } else {
            surface().topLeft
        }
        layer.alpha = alpha
        translate(place.x, place.y) { drawLayer(layer) }
    }

    internal fun DrawScope.drawCover() {
        if (!coverFlies) return
        val large = cover
        val small = miniCover
        val target = coverInFlight() ?: return
        val corner = lerp(
            coverCorner() * contentScale(held()),
            miniCoverShape.corner(target.size, this),
            if (isSliding) 0f else closed,
        )
        coverPath.rewind()
        coverPath.addRoundRect(RoundRect(target, CornerRadius(corner)))
        clipPath(coverPath) {
            (large ?: small)?.let { drawCropped(it, target, 1f) }
            // Ends on the very pixels of the mini player's smaller copy.
            if (large != null && small != null && !isSliding) {
                val landed = ramp(flight.value, 0.6f, 0.95f)
                if (landed > 0f) drawCropped(small, target, landed)
            }
        }
    }

    /** Sends the player on its way, at [velocity] in pixels per second. */
    fun settle(open: Boolean, velocity: Float = 0f, hasMiniPlayer: Boolean = true) {
        isOpening = open
        settling?.cancel()
        if (isDocked && !open) return
        if (isDocked || flight.value == 0f) isSliding = !hasMiniPlayer || boundsOf(miniPlayer) == null
        isDocked = false
        val spec = if (open) OpenSpec else CloseSpec
        val speed = (velocity / travel()).coerceIn(-MAX_SPEED, MAX_SPEED)
        settling = scope.launch {
            if (open) {
                // Pulled down but not away, only the pull has to be undone.
                val held = flight.value == 0f
                launch { pulled.animateTo(0f, HeldSpec, if (held) velocity else 0f) }
                if (!held) flight.animateTo(0f, spec, speed)
            } else {
                flight.animateTo(1f, spec, speed)
                pulled.snapTo(0f)
                isDocked = true
            }
        }
    }

    /** Moves with the finger, from wherever the player is. */
    fun dragBy(delta: Float) {
        settling?.cancel()
        if (isDocked) {
            isSliding = false
            isDocked = false
        }
        val from = flight.value.coerceIn(0f, 1f)
        if (from > 0f) {
            flight.follow((from + delta / travel()).coerceIn(0f, 1f))
        } else {
            if (flight.value != 0f) flight.follow(0f)
            pulled.follow((pulled.value + delta).coerceIn(0f, size.height))
        }
    }

    /** Follows a back gesture, which pulls the open player down like a finger. */
    fun followBack(progress: Float) {
        settling?.cancel()
        pulled.follow(progress * BACK_PULL * size.height)
    }

    /** Whether letting go of the open player at [velocity] closes it. */
    internal fun closesAt(velocity: Float, fling: Float): Boolean {
        val away = pulled.value / max(size.height, 1f) + closed
        return velocity > fling || (velocity >= 0f && away > CLOSE_FRACTION)
    }

    /** Whether letting go of the mini player at [velocity] opens it. */
    internal fun opensAt(velocity: Float, fling: Float, distance: Float): Boolean =
        velocity < -fling || (velocity <= 0f && (1f - closed) * travel() > distance)

    private fun travel(): Float {
        val height = max(size.height, 1f)
        val end = if (isSliding) height else mini()?.top ?: height
        return max(end - pulled.value, height / 4f)
    }

    // Undispatched: the player has to follow the finger in the same frame.
    private fun Animatable<Float, AnimationVector1D>.follow(value: Float) {
        scope.launch(start = CoroutineStart.UNDISPATCHED) { snapTo(value) }
    }

    private fun Shape?.corner(size: Size, density: Density): Float =
        (this as? CornerBasedShape)?.topStart?.toPx(size, density) ?: 0f

    /** [beyond] its end the player gives way a little, however hard it was thrown. */
    private fun bounce(beyond: Float, travel: Float, limit: Float): Float =
        if (beyond <= 0f || limit <= 0f) 0f else limit * (1f - exp(-beyond * travel / (2f * limit)))

    private companion object {
        const val SCRIM = 0.32f

        /** How far a back gesture goes, as a share of the screen. */
        const val BACK_PULL = 0.25f
        const val CORNER_SPEED = 8f
        const val TOP_FRACTION = 0.03f

        /** Dragged past this fraction of the screen, the player closes when let go. */
        const val CLOSE_FRACTION = 0.2f

        /** Ways per second. */
        const val MAX_SPEED = 8f

        /** Half a pixel on a tall screen; the default would end with a visible jump. */
        const val FRACTION_THRESHOLD = 0.0005f

        val LiftedCorner = 28.dp
        val CornerDistance = 24.dp
        val LandingBounce = 6.dp
        val OpeningBounce = 12.dp

        // The expressive scheme's slow spatial spring, for what fills the
        // screen, and a quicker one for the way out.
        val OpenSpec = spring(0.8f, 200f, FRACTION_THRESHOLD)
        val CloseSpec = spring(0.8f, 280f, FRACTION_THRESHOLD)

        /** Without a bounce, which would show the page below the open player. */
        val HeldSpec = spring<Float>(1f, 380f)
    }
}

val LocalPlayerMotion = staticCompositionLocalOf<PlayerMotion> { error("PlayerMotion is not provided") }

/** Marks the area that the open player fills. */
fun Modifier.playerHost(motion: PlayerMotion): Modifier = this
    .layout { measurable, constraints ->
        // Known before the player inside is laid out, which is cropped to it.
        motion.size = Size(constraints.maxWidth.toFloat(), constraints.maxHeight.toFloat())
        val area = measurable.measure(constraints)
        layout(area.width, area.height) { area.place(0, 0) }
    }
    .onGloballyPositioned { motion.host = it }

/** Where the tab being composed shows the current song's cover. */
val LocalPlayerCoverSlot = staticCompositionLocalOf<PlayerCoverSlot?> { null }

/** Marks the place of the current song's cover on a tab of the player. */
@Composable
fun Modifier.playerCoverSlot(shape: Shape): Modifier {
    val slot = LocalPlayerCoverSlot.current ?: return this
    return onGloballyPositioned {
        slot.shape = shape
        slot.coordinates = it
    }
}

/** Hides a cover while the one that flies between the players stands for it. */
@Composable
fun Modifier.hiddenInFlight(): Modifier {
    val motion = LocalPlayerMotion.current
    return graphicsLayer { alpha = if (motion.coverFlies) 0f else 1f }
}

/** Comes up from further below the lower it is, so that the controls spread out as the player opens. */
@Composable
fun Modifier.risesWithPlayer(step: Int): Modifier {
    val motion = LocalPlayerMotion.current
    return graphicsLayer { translationY = motion.closed * step * RiseStep.toPx() }
}

private val RiseStep = 36.dp

/**
 * Keeps the cover of [art] loaded in the size of the open player while that is
 * closed too: it has to be sharp from the first frame on.
 */
@Composable
fun PlayerCoverEffect(motion: PlayerMotion, art: CoverArt) {
    val context = LocalContext.current
    val metrics = LocalResources.current.displayMetrics
    val side = min(
        min(metrics.widthPixels, metrics.heightPixels),
        with(LocalDensity.current) { ArtworkMaxSize.roundToPx() },
    )
    LaunchedEffect(art, side) {
        if (motion.coverArt != art) {
            motion.cover = null
            motion.coverArt = art
        }
        if (art.isEmpty) return@LaunchedEffect
        val result = runSuspendCatching {
            SingletonImageLoader.get(context)
                .execute(ImageRequest.Builder(context).data(art).size(side).build())
        }.getOrNull()
        (result as? SuccessResult)?.let { motion.cover = it.image.asPainter(context) }
    }
}
