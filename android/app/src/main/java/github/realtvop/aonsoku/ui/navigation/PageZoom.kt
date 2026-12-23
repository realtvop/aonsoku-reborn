package github.realtvop.aonsoku.ui.navigation

import android.os.SystemClock
import androidx.compose.animation.core.Animatable
import androidx.compose.animation.core.Spring
import androidx.compose.animation.core.VectorConverter
import androidx.compose.animation.core.VisibilityThreshold
import androidx.compose.animation.core.animate
import androidx.compose.animation.core.spring
import androidx.compose.foundation.shape.CornerBasedShape
import androidx.compose.runtime.Composable
import androidx.compose.runtime.DisposableEffect
import androidx.compose.runtime.SideEffect
import androidx.compose.runtime.Stable
import androidx.compose.runtime.compositionLocalOf
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableFloatStateOf
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.neverEqualPolicy
import androidx.compose.runtime.remember
import androidx.compose.runtime.setValue
import androidx.compose.ui.Modifier
import androidx.compose.ui.geometry.CornerRadius
import androidx.compose.ui.geometry.Offset
import androidx.compose.ui.geometry.Rect
import androidx.compose.ui.geometry.RoundRect
import androidx.compose.ui.geometry.Size
import androidx.compose.ui.geometry.isSpecified
import androidx.compose.ui.geometry.lerp
import androidx.compose.ui.graphics.GraphicsLayerScope
import androidx.compose.ui.graphics.Outline
import androidx.compose.ui.graphics.Path
import androidx.compose.ui.graphics.Shape
import androidx.compose.ui.graphics.TransformOrigin
import androidx.compose.ui.graphics.drawscope.DrawScope
import androidx.compose.ui.graphics.drawscope.clipPath
import androidx.compose.ui.graphics.drawscope.translate
import androidx.compose.ui.graphics.graphicsLayer
import androidx.compose.ui.graphics.painter.Painter
import androidx.compose.ui.input.pointer.util.VelocityTracker
import androidx.compose.ui.layout.LayoutCoordinates
import androidx.compose.ui.layout.onGloballyPositioned
import androidx.compose.ui.unit.Density
import androidx.compose.ui.unit.LayoutDirection
import androidx.compose.ui.unit.Velocity
import androidx.compose.ui.unit.toSize
import androidx.compose.ui.util.lerp
import androidx.navigation.NavBackStackEntry
import github.realtvop.aonsoku.data.image.CoverArt
import github.realtvop.aonsoku.ui.components.CoverKind
import kotlin.math.max
import kotlin.math.min
import kotlinx.coroutines.coroutineScope
import kotlinx.coroutines.launch

/** The navigation entry of the page being composed. */
val LocalPageId = compositionLocalOf<String?> { null }

/** The zoom the page being composed was opened with, if it was. */
val LocalPageZoom = compositionLocalOf<PageZoom?> { null }

/** Artwork on a page that the page behind [route] zooms out of. */
@Stable
class ZoomSource internal constructor(val route: Any, internal val pageId: String?) {
    /** What the artwork shows; null when it is not the cover the page has. */
    internal var art: CoverArt? = null
    internal var kind = CoverKind.Album
    internal var shape: Shape? = null

    /** The loaded artwork, which flies between the pages. */
    var cover: Painter? by mutableStateOf(null)

    internal var coordinates: LayoutCoordinates? = null

    /** Out of sight while its page flies to or from it. */
    internal var hidden by mutableStateOf(false)
}

/** Remembers artwork that opens [route]; null when it opens no page that zooms. */
@Composable
fun rememberZoomSource(
    route: Any?,
    art: CoverArt?,
    kind: CoverKind,
    shape: Shape,
): ZoomSource? {
    if (route == null) return null
    val zooms = LocalNavigator.current.stage.zooms
    val pageId = LocalPageId.current
    val source = remember(zooms, pageId, route) { ZoomSource(route, pageId) }
    SideEffect {
        source.art = art
        source.kind = kind
        source.shape = shape
    }
    DisposableEffect(zooms, source) {
        zooms.add(source)
        onDispose { zooms.remove(source) }
    }
    return source
}

/** Marks the artwork of [source]. */
fun Modifier.zoomSource(source: ZoomSource?): Modifier =
    if (source == null) {
        this
    } else {
        this
            .graphicsLayer { alpha = if (source.hidden) 0f else 1f }
            .onGloballyPositioned { source.coordinates = it }
    }

/** Marks the cover of a page that lands on the artwork the page was opened from. */
fun Modifier.zoomDestination(zoom: PageZoom?, shape: Shape): Modifier =
    if (zoom == null) {
        this
    } else {
        onGloballyPositioned {
            zoom.destinationShape = shape
            zoom.destination = it
        }
    }

/** The artwork on screen that pages can zoom out of, and the pages that did. */
internal class PageZooms {
    private val sources = mutableListOf<ZoomSource>()
    private val zooms = object : LinkedHashMap<String, PageZoom>() {
        override fun removeEldestEntry(eldest: Map.Entry<String, PageZoom>) = size > MAX_ZOOMS
    }

    /** The area that all pages fill. */
    var host: LayoutCoordinates? = null

    operator fun get(pageId: String): PageZoom? = zooms[pageId]

    fun start(pageId: String, source: ZoomSource): PageZoom? {
        val bounds = boundsOf(source) ?: return null
        return PageZoom(this, source, bounds).also { zooms[pageId] = it }
    }

    fun add(source: ZoomSource) {
        sources += source
    }

    fun remove(source: ZoomSource) {
        sources -= source
    }

    /** Where [source] is on the stage; null when it is not on screen. */
    fun boundsOf(source: ZoomSource): Rect? {
        val host = host?.takeIf { it.isAttached } ?: return null
        val artwork = source.coordinates?.takeIf { it.isAttached && it.size.width > 0 } ?: return null
        return host.localBoundingBoxOf(artwork, clipBounds = false)
            .takeIf { it.overlaps(Rect(Offset.Zero, host.size.toSize())) }
    }

    /** The artwork for [route] nearest to [near]: a page can show an item twice. */
    fun find(route: Any, pageId: String, near: Rect): ZoomSource? =
        sources
            .filter { it.route == route && it.pageId == pageId && boundsOf(it) != null }
            .minByOrNull { (boundsOf(it)!!.center - near.center).getDistanceSquared() }

    private companion object {
        /** More pages than anyone goes back through; keeps their artwork from piling up. */
        const val MAX_ZOOMS = 32
    }
}

/** Ties a page to the artwork it was opened from. */
@Stable
class PageZoom internal constructor(
    private val zooms: PageZooms,
    source: ZoomSource,
    landing: Rect,
) {
    private val route = source.route
    private val sourcePageId = source.pageId
    internal var source: ZoomSource = source
        private set
    val art: CoverArt? = source.art
    val kind: CoverKind = source.kind

    /** The artwork as the page's own cover, once that has loaded. */
    var pageCover: Painter? by mutableStateOf(null)

    /** The artwork as it was tapped, to show until then. */
    val tappedCover: Painter? = source.cover

    internal var page: LayoutCoordinates? = null
    internal var destination: LayoutCoordinates? by mutableStateOf(null, neverEqualPolicy())
    internal var destinationShape: Shape? = null

    /** Where the artwork is, or was last seen. */
    internal var landing: Rect = landing
        get() {
            zooms.boundsOf(source)?.let { field = it }
            return field
        }
        private set

    /** Looks the artwork up on the page [backId]; false when it is not on screen. */
    internal fun attach(backId: String): Boolean {
        if (backId != sourcePageId) return false
        source = zooms.find(route, backId, landing) ?: return false
        return true
    }

    /** The page's cover within the page, unless most of it has scrolled away. */
    internal fun coverOnPage(): Rect? {
        val cover = destination?.takeIf { it.isAttached } ?: return null
        val page = page?.takeIf { it.isAttached } ?: return null
        val bounds = page.localBoundingBoxOf(cover, clipBounds = false)
        val visible = bounds.intersect(Rect(Offset.Zero, page.size.toSize()))
        return bounds.takeIf { visible.width > 0 && visible.height >= bounds.height / 2 }
    }
}

/**
 * A page that grows out of the artwork it was opened from, as on iOS: one
 * cover flies between the artwork and its place on the page, while the page
 * around it opens or closes like a window and its content fades. A back
 * gesture lifts the page off and carries it along; letting go sends it on with
 * the speed of the finger.
 */
internal class ZoomMotion(
    front: NavBackStackEntry,
    back: NavBackStackEntry,
    private val metrics: () -> StageMetrics,
    private val zoom: PageZoom,
    opening: Boolean,
) : PageMotion(front, back) {
    /** 0 while the page fills the screen or is held, 1 when it is on the artwork. */
    private val flight = Animatable(if (opening) 1f else 0f, FLIGHT_THRESHOLD)

    /** Carries the speed of the finger into the flight. */
    private val momentum = Animatable(Offset.Zero, Offset.VectorConverter)

    /** How far a gesture has shrunk the page, from 0 to 1, and moved it. */
    private var lift by mutableFloatStateOf(0f)
    private var carried by mutableStateOf(Offset.Zero)

    private var liftAtGrab = 0f
    private var carriedAtGrab = Offset.Zero
    private val tracker = VelocityTracker()
    private var movedAt = 0L
    private val coverPath = Path()

    /** Whether the artwork and the page's cover are the same picture. */
    private val matches = zoom.art != null

    init {
        zoom.source.hidden = matches
    }

    override val scrim: Float
        get() = SCRIM * (1f - flight.value.coerceIn(0f, 1f))

    private val cover: Painter?
        get() = if (matches) zoom.pageCover ?: zoom.source.cover ?: zoom.tappedCover else null

    private class Frame(
        /** The part of the page that is left of it, and the cover, on the page. */
        val crop: Rect,
        val cover: Rect?,
        val scale: Float,
        val center: Offset,
        val landing: Rect,
    )

    private fun frame(size: Size): Frame {
        val value = flight.value
        val within = value.coerceIn(0f, 1f)
        val whole = Rect(Offset.Zero, size)
        val cover = zoom.coverOnPage()
        val landing = zoom.landing
        // Without its cover, the top of the page stands in for it.
        val crop = lerp(whole, cover ?: Rect(0f, 0f, size.width, size.width), within)
        val held = size.width * lerp(1f, LIFTED_SCALE, lift)
        return Frame(
            crop = crop,
            cover = cover,
            scale = max(lerp(held, landing.width, value), 1f) / crop.width,
            center = lerp(whole.center + carried, landing.center, value) + momentum.value,
            landing = landing,
        )
    }

    override fun GraphicsLayerScope.placeFront() {
        if (size.width <= 0f || size.height <= 0f) return
        val frame = frame(size)
        val value = flight.value.coerceIn(0f, 1f)
        transformOrigin = TransformOrigin(0f, 0f)
        scaleX = frame.scale
        scaleY = frame.scale
        translationX = frame.center.x - frame.crop.center.x * frame.scale
        translationY = frame.center.y - frame.crop.center.y * frame.scale
        // Square again where the page fills the screen.
        val lifted = max(metrics().screenCorner, metrics().liftedCorner) *
            min(1f, max(lift * CORNER_SPEED, value * CORNER_SPEED))
        val corner = lerp(lifted, landingCorner(frame, this), value)
        shape = CropShape(frame.crop, corner / frame.scale)
        clip = true
        if (!matches) alpha = 1f - ramp(value, 0.5f, 0.9f)
    }

    /** The page behind stays where it is, so that the artwork does too. */
    override fun GraphicsLayerScope.placeBack() = Unit

    /** What is around the cover goes first when closing and comes last when opening. */
    override fun contentAlpha(): Float =
        if (cover == null || zoom.destination?.isAttached != true) 1f else 1f - ramp(flight.value, 0f, 0.4f)

    override fun DrawScope.drawOverFront() {
        val painter = cover ?: return
        val frame = frame(size)
        val value = flight.value.coerceIn(0f, 1f)
        val target = frame.cover ?: frame.crop
        // A cover that has scrolled away comes back over the page instead.
        val alpha = if (frame.cover != null) 1f else ramp(value, 0.2f, 0.6f)
        if (alpha <= 0f) return
        val corner = lerp(
            zoom.destinationShape.corner(target.size, this),
            landingCorner(frame, this) / frame.scale,
            value,
        )
        coverPath.rewind()
        coverPath.addRoundRect(RoundRect(target, CornerRadius(corner)))
        clipPath(coverPath) {
            drawCropped(painter, target, alpha)
            // Ends on the very pixels of the artwork, which may be a smaller copy.
            val artwork = zoom.source.cover
            if (artwork != null && artwork !== painter) {
                val landed = ramp(value, 0.6f, 0.95f)
                if (landed > 0f) drawCropped(artwork, target, alpha * landed)
            }
        }
    }

    private fun landingCorner(frame: Frame, density: Density): Float =
        zoom.source.shape.corner(frame.landing.size, density)

    private fun Shape?.corner(size: Size, density: Density): Float =
        (this as? CornerBasedShape)?.topStart?.toPx(size, density) ?: 0f

    override suspend fun open() {
        flight.animateTo(0f, FlightSpec)
    }

    override suspend fun close() {
        val rested = SystemClock.uptimeMillis() - movedAt > REST_MS
        val speed = if (rested) Velocity.Zero else tracker.calculateVelocity()
        val limit = metrics().size.width * MAX_SPEED
        val thrown = Offset(
            speed.x.coerceIn(-limit, limit),
            speed.y.coerceIn(-limit, limit),
        ) * DRAG_FOLLOW
        coroutineScope {
            launch { momentum.animateTo(Offset.Zero, MomentumSpec, thrown) }
            flight.animateTo(1f, FlightSpec)
        }
    }

    override fun grab() {
        liftAtGrab = lift
        carriedAtGrab = carried
        tracker.resetTracking()
    }

    override fun move(progress: Float, edge: Int, drag: Offset, timeMillis: Long) {
        tracker.addPosition(timeMillis, drag)
        movedAt = timeMillis
        lift = lerp(liftAtGrab, 1f, progress)
        carried = carriedAtGrab + drag * DRAG_FOLLOW
    }

    override suspend fun cancel() {
        val lifted = lift
        val away = carried
        coroutineScope {
            launch { flight.animateTo(0f, FlightSpec) }
            animate(1f, 0f, animationSpec = FlightSpec) { value, _ ->
                lift = max(lifted * value, 0f)
                carried = away * value
            }
        }
    }

    override fun finish() {
        zoom.source.hidden = false
    }

    private companion object {
        const val SCRIM = 0.32f
        const val LIFTED_SCALE = 0.84f

        /** A held page follows the finger at a fraction of its speed. */
        const val DRAG_FOLLOW = 0.4f

        /** Screen widths per second. */
        const val MAX_SPEED = 6f
        const val CORNER_SPEED = 8f
        const val FLIGHT_THRESHOLD = 0.0005f

        /** Soft at the end, but without a visible bounce. */
        val FlightSpec = spring(0.86f, 320f, FLIGHT_THRESHOLD)
        val MomentumSpec = spring(Spring.DampingRatioNoBouncy, 320f, Offset.VisibilityThreshold)
    }
}

/** Draws [painter] over all of [target], as `ContentScale.Crop` does; clip to [target] first. */
internal fun DrawScope.drawCropped(painter: Painter, target: Rect, alpha: Float) {
    val natural = painter.intrinsicSize.takeIf { it.isSpecified && !it.isEmpty() } ?: target.size
    val scale = max(target.width / natural.width, target.height / natural.height)
    val filled = Size(natural.width * scale, natural.height * scale)
    translate(target.center.x - filled.width / 2f, target.center.y - filled.height / 2f) {
        with(painter) { draw(filled, alpha) }
    }
}

/** 0 up to [from], 1 past [to]. */
internal fun ramp(value: Float, from: Float, to: Float): Float =
    ((value - from) / (to - from)).coerceIn(0f, 1f)

internal data class CropShape(val rect: Rect, val radius: Float) : Shape {
    override fun createOutline(size: Size, layoutDirection: LayoutDirection, density: Density) =
        Outline.Rounded(RoundRect(rect, CornerRadius(radius)))
}
