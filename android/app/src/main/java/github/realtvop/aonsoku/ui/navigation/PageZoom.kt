package github.realtvop.aonsoku.ui.navigation

import androidx.compose.animation.AnimatedVisibilityScope
import androidx.compose.animation.EnterExitState
import androidx.compose.animation.core.animateFloat
import androidx.compose.foundation.layout.Box
import androidx.compose.foundation.layout.fillMaxSize
import androidx.compose.foundation.shape.CornerBasedShape
import androidx.compose.material3.MaterialTheme
import androidx.compose.runtime.Composable
import androidx.compose.runtime.DisposableEffect
import androidx.compose.runtime.SideEffect
import androidx.compose.runtime.Stable
import androidx.compose.runtime.State
import androidx.compose.runtime.compositionLocalOf
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.neverEqualPolicy
import androidx.compose.runtime.remember
import androidx.compose.runtime.setValue
import androidx.compose.ui.Modifier
import androidx.compose.ui.draw.drawBehind
import androidx.compose.ui.geometry.CornerRadius
import androidx.compose.ui.geometry.Offset
import androidx.compose.ui.geometry.Rect
import androidx.compose.ui.geometry.RoundRect
import androidx.compose.ui.geometry.Size
import androidx.compose.ui.geometry.lerp
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.graphics.GraphicsLayerScope
import androidx.compose.ui.graphics.Outline
import androidx.compose.ui.graphics.Shape
import androidx.compose.ui.graphics.TransformOrigin
import androidx.compose.ui.graphics.graphicsLayer
import androidx.compose.ui.layout.LayoutCoordinates
import androidx.compose.ui.layout.onGloballyPositioned
import androidx.compose.ui.layout.positionInRoot
import androidx.compose.ui.unit.Density
import androidx.compose.ui.unit.LayoutDirection
import androidx.compose.ui.unit.dp
import androidx.compose.ui.unit.toSize
import androidx.compose.ui.util.lerp
import coil3.memory.MemoryCache
import github.realtvop.aonsoku.data.image.CoverArt
import github.realtvop.aonsoku.ui.components.CoverKind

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

    /** The decoded artwork, for the page to show until it has loaded its own. */
    var memoryKey: MemoryCache.Key? = null

    internal var coordinates: LayoutCoordinates? = null
    internal var zoom: PageZoom? by mutableStateOf(null)

    internal val bounds: Rect?
        get() = coordinates?.takeIf { it.isAttached && it.size.width > 0 }
            ?.let { Rect(it.positionInRoot(), it.size.toSize()) }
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
    val zooms = LocalNavigator.current.zooms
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

/** Marks the artwork of [source]. It is out of sight while the page flies to or from it. */
fun Modifier.zoomSource(source: ZoomSource?): Modifier =
    if (source == null) {
        this
    } else {
        this
            .graphicsLayer { alpha = if (source.zoom?.hidesSource == true) 0f else 1f }
            .onGloballyPositioned { source.coordinates = it }
    }

/** Marks the cover of a page that lands on the artwork the page was opened from. */
fun Modifier.zoomDestination(zoom: PageZoom?): Modifier =
    if (zoom == null) this else onGloballyPositioned { zoom.destination = it }

/** The artwork on screen that pages can zoom out of, and the pages that did. */
@Stable
class PageZooms {
    private val sources = mutableListOf<ZoomSource>()
    private val zooms = mutableMapOf<String, PageZoom>()

    operator fun get(pageId: String): PageZoom? = zooms[pageId]

    internal fun start(pageId: String, source: ZoomSource) {
        val bounds = source.bounds ?: return
        zooms[pageId] = PageZoom(this, source, bounds)
    }

    internal fun add(source: ZoomSource) {
        sources += source
    }

    internal fun remove(source: ZoomSource) {
        sources -= source
    }

    /** A page shown again has new artwork: the one for [route] nearest to [near]. */
    internal fun find(route: Any, pageId: String?, near: Rect): ZoomSource? =
        sources
            .filter { it.route == route && it.pageId == pageId && it.bounds != null }
            .minByOrNull { (it.bounds!!.center - near.center).getDistanceSquared() }
}

/**
 * A page that grew out of the artwork it was opened from, as on iOS: the whole
 * page shrinks back with its cover lined up on that artwork. A back gesture
 * lifts the page off and lets it follow the finger.
 */
@Stable
class PageZoom internal constructor(
    private val zooms: PageZooms,
    source: ZoomSource,
    /** Where the artwork was last seen, in case it is gone when the page closes. */
    private var landing: Rect,
) {
    private val route = source.route
    private val sourcePageId = source.pageId
    private var source: ZoomSource? = source
    private var landingShape = source.shape
    val art: CoverArt? = source.art
    val kind: CoverKind = source.kind
    val memoryKey: MemoryCache.Key? = source.memoryKey

    /** 0 while the page fills the screen, 1 when it is on the artwork. */
    internal var progress: State<Float>? by mutableStateOf(null)
    internal var drag: Offset by mutableStateOf(Offset.Zero)
    internal var page: LayoutCoordinates? = null
    internal var destination: LayoutCoordinates? by mutableStateOf(null, neverEqualPolicy())

    /** The page's cover and the artwork do not match, so the page fades instead. */
    private var fades by mutableStateOf(false)

    init {
        source.zoom = this
    }

    internal val hidesSource: Boolean
        get() {
            val value = progress?.value ?: return false
            return !fades && value > 0f && value < LANDED
        }

    private fun findSource(): Rect? {
        if (source?.bounds == null) {
            source = zooms.find(route, sourcePageId, landing)?.also { it.zoom = this }
        }
        val found = source ?: return null
        found.shape?.let { landingShape = it }
        return found.bounds?.also { landing = it }
    }

    /** The page's cover within the page, unless most of it has scrolled away. */
    private fun coverOnPage(): Rect? {
        val cover = destination?.takeIf { it.isAttached } ?: return null
        val page = page?.takeIf { it.isAttached } ?: return null
        val bounds = page.localBoundingBoxOf(cover, clipBounds = false)
        val visible = bounds.intersect(Rect(Offset.Zero, page.size.toSize()))
        return bounds.takeIf { visible.width > 0 && visible.height >= bounds.height / 2 }
    }

    internal fun GraphicsLayerScope.transformPage() {
        val value = (progress?.value ?: 0f).coerceIn(0f, 1f)
        if (value == 0f || size.width <= 0f) return
        val found = findSource() != null
        val cover = coverOnPage()
        fades = !found || cover == null || art == null

        val whole = Rect(Offset.Zero, size)
        // Without its cover, the top of the page stands in for it.
        val crop = lerp(whole, cover ?: Rect(0f, 0f, size.width, size.width), value)
        val zoomScale = lerp(whole.width, landing.width, value) / crop.width
        val center = lerp(whole.center, landing.center, value) + drag * dragWeight(value)

        transformOrigin = TransformOrigin(0f, 0f)
        scaleX = zoomScale
        scaleY = zoomScale
        translationX = center.x - crop.center.x * zoomScale
        translationY = center.y - crop.center.y * zoomScale
        shape = CropShape(crop, cornerRadius(value) / zoomScale)
        clip = true
        if (fades) alpha = 1f - ((value - FADE_START) / (FADE_END - FADE_START)).coerceIn(0f, 1f)
    }

    /** Rounds quickly as the page comes off the screen, then takes the artwork's corners. */
    private fun GraphicsLayerScope.cornerRadius(value: Float): Float {
        val lifted = LiftedCornerRadius.toPx()
        if (value < LIFTED) return lerp(0f, lifted, value / LIFTED)
        val target = (landingShape as? CornerBasedShape)?.topStart?.toPx(landing.size, this) ?: 0f
        return lerp(lifted, target, (value - LIFTED) / (1f - LIFTED))
    }

    /** Full where a gesture takes the page at most, gone at both ends. */
    private fun dragWeight(value: Float): Float =
        if (value < GESTURE_END) value / GESTURE_END else (1f - value) / (1f - GESTURE_END)

    private companion object {
        const val LANDED = 0.999f
        const val LIFTED = 0.1f

        /** About where `ZOOM_REACH` of the spring leaves the page. */
        const val GESTURE_END = 0.27f
        const val FADE_START = 0.5f
        const val FADE_END = 0.9f
        val LiftedCornerRadius = 28.dp
    }
}

private data class CropShape(val rect: Rect, val radius: Float) : Shape {
    override fun createOutline(size: Size, layoutDirection: LayoutDirection, density: Density) =
        Outline.Rounded(RoundRect(rect, CornerRadius(radius)))
}

private const val ZOOM_SCRIM_ALPHA = 0.32f

/** Draws a page that was opened with [zoom], over the page it came from. */
@Composable
internal fun AnimatedVisibilityScope.ZoomingPage(
    zoom: PageZoom,
    pageId: String,
    content: @Composable () -> Unit,
) {
    val navigator = LocalNavigator.current
    val spec = MaterialTheme.motionScheme.slowSpatialSpec<Float>()
    val progress = transition.animateFloat(transitionSpec = { spec }, label = "pageZoom") { state ->
        when (state) {
            EnterExitState.PreEnter -> if (navigator.isOpening(pageId)) 1f else 0f
            EnterExitState.Visible -> 0f
            // Another page or tab covers it; otherwise the page itself closes.
            EnterExitState.PostExit -> if (navigator.isCovered(pageId)) 0f else 1f
        }
    }
    DisposableEffect(zoom, progress) {
        zoom.progress = progress
        onDispose {
            zoom.progress = null
            zoom.page = null
            zoom.destination = null
        }
    }
    Box(
        modifier = Modifier
            .fillMaxSize()
            .drawBehind {
                val value = progress.value.coerceIn(0f, 1f)
                if (value > 0f) drawRect(Color.Black, alpha = ZOOM_SCRIM_ALPHA * (1f - value))
            }
            .graphicsLayer { with(zoom) { transformPage() } },
    ) {
        Box(modifier = Modifier.fillMaxSize().onGloballyPositioned { zoom.page = it }) { content() }
    }
}
