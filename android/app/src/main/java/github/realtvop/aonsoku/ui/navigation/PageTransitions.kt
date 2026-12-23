package github.realtvop.aonsoku.ui.navigation

import androidx.compose.animation.AnimatedContentTransitionScope
import androidx.compose.animation.EnterTransition
import androidx.compose.animation.ExitTransition
import androidx.compose.animation.core.FiniteAnimationSpec
import androidx.compose.animation.core.LinearEasing
import androidx.compose.animation.core.tween
import androidx.compose.animation.fadeIn
import androidx.compose.animation.fadeOut
import androidx.compose.animation.scaleIn
import androidx.compose.animation.scaleOut
import androidx.compose.animation.slideInHorizontally
import androidx.compose.animation.slideOutHorizontally
import androidx.compose.material3.MaterialTheme
import androidx.compose.runtime.Composable
import androidx.compose.runtime.remember
import androidx.compose.ui.platform.LocalDensity
import androidx.compose.ui.platform.LocalLayoutDirection
import androidx.compose.ui.unit.IntOffset
import androidx.compose.ui.unit.LayoutDirection
import androidx.compose.ui.unit.dp
import androidx.navigation.NavBackStackEntry
import androidx.navigationevent.NavigationEvent

private typealias PageScope = AnimatedContentTransitionScope<NavBackStackEntry>

/** Slide of Material's shared axis. */
private val AxisDistance = 30.dp

/** Gap a page keeps to the screen edge while a gesture pushes it there. */
private val PreviewMargin = 8.dp

// Values of Android's predictive back guide for full-screen surfaces.
private const val PREVIEW_MS = 300
private const val PREVIEW_SWAP_MS = PREVIEW_MS * 35 / 100
private const val PREVIEW_EXIT_SCALE = 0.9f
private const val PREVIEW_ENTER_SCALE = 1.1f
private const val PREVIEW_SHIFT_FRACTION = 20

/**
 * How pages replace each other, the same for every page:
 * - opening and closing one moves along Material's shared X axis,
 * - a page opened from its artwork zooms out of it and back (`PageZoom`),
 * - switching tabs has no transition,
 * - a back gesture previews the way back with a fade through.
 */
class PageTransitions(
    private val navigator: AppNavigator,
    private val spatial: FiniteAnimationSpec<IntOffset>,
    private val fadeIn: FiniteAnimationSpec<Float>,
    private val fadeOut: FiniteAnimationSpec<Float>,
    /** Positive towards the end of the screen in the layout direction. */
    private val distance: Int,
    private val previewMargin: Int,
) {
    fun PageScope.enter(): EnterTransition = when {
        navigator.isTabSwitch(targetState) || targetState.zoom != null -> EnterTransition.None
        else -> slideInHorizontally(spatial) { distance } + fadeIn(fadeIn)
    }

    fun PageScope.exit(): ExitTransition = when {
        navigator.isTabSwitch(targetState) -> ExitTransition.None
        // Stays as it is below the page that grows over it.
        targetState.zoom != null -> ExitTransition.KeepUntilTransitionsFinished
        else -> slideOutHorizontally(spatial) { -distance } + fadeOut(fadeOut)
    }

    fun PageScope.popEnter(): EnterTransition = when {
        isBetweenTabs() || initialState.zoom != null -> EnterTransition.None
        else -> slideInHorizontally(spatial) { -distance } + fadeIn(fadeIn)
    }

    fun PageScope.popExit(): ExitTransition = when {
        isBetweenTabs() -> ExitTransition.None
        initialState.zoom != null -> ExitTransition.KeepUntilTransitionsFinished
        else -> slideOutHorizontally(spatial) { distance } + fadeOut(fadeOut)
    }

    fun PageScope.previewEnter(): EnterTransition {
        if (initialState.zoom != null) return EnterTransition.None
        val spec = tween<Float>(PREVIEW_MS - PREVIEW_SWAP_MS, PREVIEW_SWAP_MS, LinearEasing)
        return fadeIn(spec) + scaleIn(spec, initialScale = PREVIEW_ENTER_SCALE)
    }

    fun PageScope.previewExit(swipeEdge: Int): ExitTransition {
        if (initialState.zoom != null) return ExitTransition.KeepUntilTransitionsFinished
        val spec = tween<Float>(PREVIEW_SWAP_MS, easing = LinearEasing)
        val direction = when (swipeEdge) {
            NavigationEvent.EDGE_LEFT -> 1
            NavigationEvent.EDGE_RIGHT -> -1
            else -> 0
        }
        return fadeOut(spec) +
            scaleOut(spec, targetScale = PREVIEW_EXIT_SCALE) +
            slideOutHorizontally(tween(PREVIEW_SWAP_MS, easing = LinearEasing)) { width ->
                direction * (width / PREVIEW_SHIFT_FRACTION - previewMargin).coerceAtLeast(0)
            } +
            ExitTransition.KeepUntilTransitionsFinished
    }

    private val NavBackStackEntry.zoom: PageZoom?
        get() = navigator.zooms[id]

    /** A tab was selected, or back leads from the root of one tab to another's. */
    private fun PageScope.isBetweenTabs(): Boolean =
        navigator.isTabSwitch(targetState) ||
            (navigator.isTabRoot(initialState) && navigator.isTabRoot(targetState))
}

@Composable
fun rememberPageTransitions(navigator: AppNavigator): PageTransitions {
    val motion = MaterialTheme.motionScheme
    val density = LocalDensity.current
    val rtl = LocalLayoutDirection.current == LayoutDirection.Rtl
    return remember(navigator, motion, density, rtl) {
        with(density) {
            PageTransitions(
                navigator = navigator,
                spatial = motion.defaultSpatialSpec(),
                fadeIn = motion.defaultEffectsSpec(),
                fadeOut = motion.fastEffectsSpec(),
                distance = AxisDistance.roundToPx() * if (rtl) -1 else 1,
                previewMargin = PreviewMargin.roundToPx(),
            )
        }
    }
}
