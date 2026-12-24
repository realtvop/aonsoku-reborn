package github.realtvop.aonsoku.ui.player

import androidx.compose.animation.AnimatedContentScope
import androidx.compose.animation.EnterExitState
import androidx.compose.animation.core.Transition
import androidx.compose.animation.core.animateFloat
import androidx.compose.animation.core.spring
import androidx.compose.foundation.layout.Box
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.material3.MaterialTheme
import androidx.compose.runtime.Composable
import androidx.compose.runtime.DisposableEffect
import androidx.compose.runtime.Stable
import androidx.compose.runtime.State
import androidx.compose.runtime.mutableStateListOf
import androidx.compose.runtime.remember
import androidx.compose.runtime.staticCompositionLocalOf
import androidx.compose.ui.Modifier
import androidx.compose.ui.geometry.Offset
import androidx.compose.ui.graphics.GraphicsLayerScope
import androidx.compose.ui.graphics.graphicsLayer
import androidx.compose.ui.layout.LayoutCoordinates
import androidx.compose.ui.layout.onGloballyPositioned
import androidx.compose.ui.platform.LocalLayoutDirection
import androidx.compose.ui.unit.LayoutDirection
import androidx.compose.ui.unit.dp
import github.realtvop.aonsoku.ui.navigation.ramp
import kotlin.math.abs
import kotlin.math.sign

/**
 * The change from one tab of the player to another. The cover flies between
 * the large artwork and the current song's row. Around it, the tabs rise over
 * the playing view, and move sideways among themselves in the order of their
 * buttons. What two tabs have in common stays where it is.
 */
@Stable
class PlayerTabMotion internal constructor(
    private val transition: Transition<PlayerTab>,
    /** 0 where the cover is the large artwork, 1 where it is in the song's row. */
    private val compact: State<Float>,
) {
    /** Where the tabs have the song's name, for [MovingSongLine]. */
    internal val songLines = HashMap<PlayerTab, LayoutCoordinates>()

    /** The tabs that are composed; the one that is opened is so a frame late. */
    internal val present = mutableStateListOf<PlayerTab>()

    /** How far the change to a tab that is not the playing view is, a little beyond it while it bounces. */
    internal val away: Float get() = compact.value

    internal val from: PlayerTab get() = transition.currentState
    internal val to: PlayerTab get() = transition.targetState
    internal val isMoving: Boolean get() = from != to

    /** The tab that [tab] comes from or makes way for. */
    internal fun other(tab: PlayerTab): PlayerTab = if (tab == to) from else to

    /** The tab whose row the cover flies to or from. */
    internal val row: PlayerTab get() = if (to == PlayerTab.Playing) from else to

    /** The cover on its way, when both tabs show it. */
    internal fun <T> cover(slot: (PlayerTab) -> T?, near: (T, T) -> Boolean, mix: (T, T, Float) -> T): T? {
        // A tab that is opened while the cover still flies may turn it around
        // with a kick; its spring alone never goes further than this.
        val away = compact.value.coerceIn(-MAX_BOUNCE, 1f + MAX_BOUNCE)
        val amongRows = from != PlayerTab.Playing && to != PlayerTab.Playing
        // The next row is where the last one was, until it is laid out.
        val row = slot(row) ?: slot(from).takeIf { amongRows } ?: return null
        if (amongRows && !near(slot(from) ?: return null, row)) return null
        if (amongRows && abs(1f - away) < 0.001f) return row
        return mix(slot(PlayerTab.Playing) ?: return null, row, away)
    }
}

/** With a [motion] the cover flies between the tabs; without one it is not on them. */
@Composable
fun rememberPlayerTabMotion(transition: Transition<PlayerTab>, motion: PlayerMotion?): PlayerTabMotion {
    val compact = transition.animateFloat(
        transitionSpec = { CoverSpec },
        label = "playerTabCover",
    ) { if (it == PlayerTab.Playing) 0f else 1f }
    val tabs = remember(transition, compact) { PlayerTabMotion(transition, compact) }
    DisposableEffect(motion, tabs) {
        motion?.tabs = tabs
        onDispose { if (motion != null && motion.tabs === tabs) motion.tabs = null }
    }
    return tabs
}

/** One tab while it comes or goes. */
@Stable
class PlayerTabPresence internal constructor(
    internal val tab: PlayerTab,
    internal val tabs: PlayerTabMotion,
    private val place: State<Float>,
    private val visibility: State<Float>,
) {
    /** 1 out of place, 0 in place, and a little beyond it while it bounces. */
    internal val away: Float get() = 1f - place.value

    /** One tab has gone before the other shows. */
    internal val alpha: Float get() = ramp(visibility.value, 0.45f, 1f)

    /** The alpha of something that both tabs have in the same place: only one of them draws it. */
    internal val sharedAlpha: Float get() = if (tab != tabs.to && tabs.to in tabs.present) 0f else 1f
}

val LocalPlayerTabPresence = staticCompositionLocalOf<PlayerTabPresence?> { null }

@Composable
fun AnimatedContentScope.rememberTabPresence(tab: PlayerTab, tabs: PlayerTabMotion): PlayerTabPresence {
    val effects = MaterialTheme.motionScheme.defaultEffectsSpec<Float>()
    val place = transition.animateFloat(
        transitionSpec = { CoverSpec },
        label = "playerTabPlace",
    ) { if (it == EnterExitState.Visible) 1f else 0f }
    val visibility = transition.animateFloat(
        transitionSpec = { effects },
        label = "playerTabVisibility",
    ) { if (it == EnterExitState.Visible) 1f else 0f }
    DisposableEffect(tab, tabs) {
        tabs.present += tab
        onDispose { tabs.present -= tab }
    }
    return remember(tab, tabs, place, visibility) { PlayerTabPresence(tab, tabs, place, visibility) }
}

@Composable
private fun Modifier.tabLayer(block: GraphicsLayerScope.(PlayerTabPresence) -> Unit): Modifier {
    val presence = LocalPlayerTabPresence.current ?: return this
    return graphicsLayer { if (presence.tabs.isMoving) block(presence) }
}

/**
 * What a tab shows on its own: it rises over the playing view, a lower [step]
 * from further below, or comes from the side of its button.
 */
@Composable
fun Modifier.tabBody(step: Int = 0): Modifier {
    val direction = if (LocalLayoutDirection.current == LayoutDirection.Rtl) -1f else 1f
    return tabLayer { presence ->
        val other = presence.tabs.other(presence.tab)
        alpha = presence.alpha
        if (other == PlayerTab.Playing) {
            translationY = presence.away * (BodyRise + StepRise * step.coerceIn(0, MAX_STEP)).toPx()
        } else {
            val side = (presence.tab.ordinal - other.ordinal).toFloat().sign * direction
            translationX = presence.away * side * BodySlide.toPx()
        }
    }
}

/** What only fades with its tab. */
@Composable
fun Modifier.tabFade(): Modifier = tabLayer { presence -> alpha = presence.alpha }

/** The name of the song in the playing view, which goes up to the row on the other tabs. */
@Composable
fun Modifier.tabSongLine(): Modifier = tabLayer { presence ->
    alpha = presence.alpha
    translationY = -presence.away * SongLineRise.toPx()
}

/**
 * The same [content] on every tab, the song's name: only one tab draws it, on its
 * way from where the other one has it. It fades where the other has scrolled it away.
 */
@Composable
internal fun MovingSongLine(modifier: Modifier = Modifier, content: @Composable () -> Unit) {
    val presence = LocalPlayerTabPresence.current
    // The place is taken outside the layer that moves the line.
    Box(
        modifier = modifier
            .fillMaxWidth()
            .onGloballyPositioned { place -> presence?.let { it.tabs.songLines[it.tab] = place } },
    ) {
        Box(
            modifier = Modifier.tabLayer { own ->
                val lines = own.tabs.songLines
                val here = lines[own.tab]?.takeIf { it.isAttached }
                val there = lines[own.tabs.other(own.tab)]?.takeIf { it.isAttached }
                if (here == null || there == null) {
                    alpha = own.alpha
                } else {
                    alpha = own.sharedAlpha
                    translationY = own.away * here.localPositionOf(there, Offset.Zero).y
                }
            },
        ) { content() }
    }
}

/** What shows the cover; it goes by itself only to a tab without one, and otherwise the cover flies. */
@Composable
fun Modifier.tabArtwork(): Modifier {
    val motion = LocalPlayerMotion.current
    return tabLayer { presence ->
        alpha = presence.alpha
        if (motion.coverFlies) return@tabLayer
        val scale = 1f - presence.away * ARTWORK_SHRINK
        scaleX = scale
        scaleY = scale
    }
}

/**
 * What is beside the cover in the current song's row, which stays when both
 * tabs have the row. The [name] next to the cover is pushed along by it.
 */
@Composable
fun Modifier.tabSongRow(name: Boolean): Modifier {
    val motion = LocalPlayerMotion.current
    return tabLayer { presence ->
        val flies = motion.coverFlies
        if (flies && presence.tabs.other(presence.tab) != PlayerTab.Playing) {
            alpha = presence.sharedAlpha
        } else {
            alpha = presence.alpha
            if (flies && name) translationX = motion.coverBesideRow
        }
    }
}

private val BodyRise = 56.dp
private val StepRise = 14.dp
private const val MAX_STEP = 8
private val BodySlide = 96.dp
private val SongLineRise = 40.dp
private const val MAX_BOUNCE = 0.02f
private const val ARTWORK_SHRINK = 0.12f

/** The expressive scheme's default spatial spring, precise enough for the cover to land without a jump. */
private val CoverSpec = spring(0.8f, 380f, 0.001f)
