package github.realtvop.aonsoku.ui.shell

import androidx.compose.animation.AnimatedVisibility
import androidx.compose.animation.core.animateFloatAsState
import androidx.compose.animation.core.spring
import androidx.compose.animation.fadeIn
import androidx.compose.animation.fadeOut
import androidx.compose.animation.slideInVertically
import androidx.compose.animation.slideOutVertically
import androidx.compose.foundation.layout.Box
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.shape.RoundedCornerShape
import androidx.compose.material3.MaterialTheme
import androidx.compose.runtime.Composable
import androidx.compose.runtime.Stable
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.remember
import androidx.compose.runtime.setValue
import androidx.compose.ui.Modifier
import androidx.compose.ui.draw.drawBehind
import androidx.compose.ui.geometry.Offset
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.graphics.graphicsLayer
import androidx.compose.ui.input.nestedscroll.NestedScrollConnection
import androidx.compose.ui.input.nestedscroll.NestedScrollSource
import androidx.compose.ui.input.pointer.pointerInput
import androidx.compose.ui.layout.Layout
import androidx.compose.ui.layout.layout
import androidx.compose.ui.layout.layoutId
import androidx.compose.ui.platform.LocalConfiguration
import androidx.compose.ui.platform.LocalDensity
import androidx.compose.ui.unit.Constraints
import androidx.compose.ui.unit.Density
import androidx.compose.ui.unit.Dp
import androidx.compose.ui.unit.IntOffset
import androidx.compose.ui.unit.dp
import androidx.compose.ui.unit.lerp
import androidx.compose.ui.unit.offset
import androidx.compose.ui.util.lerp
import github.realtvop.aonsoku.player.PlayerState
import github.realtvop.aonsoku.ui.navigation.TopLevelTab
import github.realtvop.aonsoku.ui.player.MiniPlayer
import kotlin.math.abs
import kotlin.math.max
import kotlin.math.min
import kotlin.math.roundToInt

/** Space between the floating player, navigation and Search. */
val FloatingBarsSpacing = 8.dp

private val ScreenMargin = 12.dp
private val MaxBarsWidth = 560.dp

/** How far a page scrolls before the bars react. */
private val CollapseDistance = 40.dp
private val ExpandDistance = 24.dp

/** From this width on there is room enough to leave the bars as they are. */
private const val WIDE_SCREEN_DP = 600

/**
 * Whether the floating bars have made way for the page: scrolling down joins
 * them in one row, and scrolling up, reaching the top or another page brings
 * them back. Pages need nothing for it but to scroll inside [scroll].
 */
@Stable
class FloatingBarsState(private val collapseAfter: Float, private val expandAfter: Float) {
    var isCollapsed by mutableStateOf(false)
        private set

    /** Distance scrolled in one direction; negative is down the page. */
    private var travelled = 0f

    fun expand() {
        isCollapsed = false
        travelled = 0f
    }

    val scroll = object : NestedScrollConnection {
        override fun onPostScroll(
            consumed: Offset,
            available: Offset,
            source: NestedScrollSource,
        ): Offset {
            val moved = consumed.y
            when {
                moved < 0f -> {
                    travelled = min(travelled, 0f) + moved
                    if (travelled < -collapseAfter) isCollapsed = true
                }
                moved > 0f -> {
                    travelled = max(travelled, 0f) + moved
                    if (travelled > expandAfter) isCollapsed = false
                }
                // Pulled at the top of the page.
                available.y > 0f -> expand()
            }
            return Offset.Zero
        }
    }
}

@Composable
fun rememberFloatingBarsState(): FloatingBarsState {
    val density = LocalDensity.current
    return remember(density) {
        with(density) { FloatingBarsState(CollapseDistance.toPx(), ExpandDistance.toPx()) }
    }
}

/**
 * The floating mini player above the navigation bar and Search. Collapsed, the
 * navigation shrinks into a button for the current tab, and the player drops
 * into the row between it and Search.
 */
@Composable
fun FloatingBars(
    state: FloatingBarsState,
    playerState: PlayerState,
    onOpenPlayer: () -> Unit,
    onPullPlayer: () -> Unit,
    currentTab: TopLevelTab,
    onSelectTab: (TopLevelTab) -> Unit,
    showDiscover: Boolean,
    modifier: Modifier = Modifier,
) {
    val hasPlayer = playerState.hasMedia
    // Without a player there is only one row to begin with.
    val collapsed = state.isCollapsed && hasPlayer &&
        LocalConfiguration.current.screenWidthDp < WIDE_SCREEN_DP

    // Two springs, so that the bars pass around each other instead of through:
    // they make room sideways before the player comes down, and it rises
    // before they spread out again.
    val follow = MaterialTheme.motionScheme.defaultSpatialSpec<Float>()
    val target = if (collapsed) 1f else 0f
    val across = animateFloatAsState(target, if (collapsed) LeadSpec else follow, label = "barsAcross")
    val down = animateFloatAsState(target, if (collapsed) follow else LeadSpec, label = "barsDown")

    val spatial = MaterialTheme.motionScheme.defaultSpatialSpec<IntOffset>()
    val effects = MaterialTheme.motionScheme.defaultEffectsSpec<Float>()
    Layout(
        modifier = modifier.fillMaxWidth(),
        content = {
            AnimatedVisibility(
                visible = hasPlayer,
                modifier = Modifier.layoutId(BarSlot.Player),
                enter = slideInVertically(spatial) { it / 2 } + fadeIn(effects),
                exit = slideOutVertically(spatial) { it / 2 } + fadeOut(effects),
            ) {
                MiniPlayer(
                    state = playerState,
                    onExpand = onOpenPlayer,
                    onPull = onPullPlayer,
                    collapsed = collapsed,
                    collapse = { across.value },
                )
            }
            Box(Modifier.layoutId(BarSlot.Navigation)) {
                FloatingNavBar(
                    currentTab = currentTab,
                    onSelect = onSelectTab,
                    showDiscover = showDiscover,
                    collapsed = collapsed,
                    collapse = { across.value },
                    onExpand = state::expand,
                )
            }
            Box(Modifier.layoutId(BarSlot.Search)) {
                FloatingSearchButton(
                    selected = currentTab == TopLevelTab.Search,
                    onClick = { onSelectTab(TopLevelTab.Search) },
                )
            }
        },
    ) { measurables, constraints ->
        val width = constraints.maxWidth
        val rowWidth = min(MaxBarsWidth.roundToPx(), width - 2 * ScreenMargin.roundToPx())
        val start = (width - rowWidth) / 2
        val gap = FloatingBarsSpacing.roundToPx()
        val row = FloatingNavBarHeight.roundToPx()
        val slots = measurables.associateBy { it.layoutId }
        val search = slots.getValue(BarSlot.Search).measure(Constraints.fixed(row, row))
        val tabs = slots.getValue(BarSlot.Navigation).measure(
            Constraints(maxWidth = (rowWidth - gap - row).coerceAtLeast(0), minHeight = row, maxHeight = row),
        )

        val spread = across.value
        // Squared, the path is an arc: late down, and early up.
        val drop = down.value * abs(down.value)
        val expandedPlayer = MiniPlayerHeight.roundToPx()
        // Between the button of the current tab, which is as wide as high, and Search.
        val between = (rowWidth - 2 * (row + gap)).coerceAtLeast(0)
        val mini = slots[BarSlot.Player]?.measure(
            Constraints.fixed(
                lerp(rowWidth, between, spread).coerceAtLeast(0),
                lerp(expandedPlayer, row, drop).coerceAtLeast(0),
            ),
        )

        val rowTop = if (mini != null) expandedPlayer + gap else 0
        layout(width, rowTop + row) {
            val centered = (width - tabs.width - gap - search.width) / 2
            val tabsLeft = lerp(centered, start, spread)
            tabs.place(tabsLeft, rowTop)
            search.place(
                lerp(centered + tabs.width + gap, start + rowWidth - search.width, spread),
                rowTop,
            )
            mini?.place(lerp(start, start + row + gap, spread), lerp(0, rowTop, drop), zIndex = 1f)
        }
    }
}

private enum class BarSlot { Player, Navigation, Search }

/** The spring of the expressive scheme for this size, only quicker. */
private val LeadSpec = spring<Float>(dampingRatio = 0.8f, stiffness = 1000f)

/** The surface of a floating bar, whose corners can move without recomposition. */
internal fun Modifier.floatingBarSurface(
    color: Color,
    visible: () -> Boolean = { true },
    corner: Density.() -> Dp,
): Modifier =
    graphicsLayer {
        shape = RoundedCornerShape(corner().coerceAtLeast(0.dp))
        clip = true
        shadowElevation = if (visible()) 8.dp.toPx() else 0f
    }
        .drawBehind { if (visible()) drawRect(color) }
        // Touches beside the controls do not reach the page.
        .pointerInput(Unit) {}

/** Takes the element out of its row as [collapse] goes from 0 to 1. */
internal fun Modifier.collapseWidth(collapse: () -> Float): Modifier =
    graphicsLayer {
        alpha = (1f - collapse() * 2f).coerceIn(0f, 1f)
        clip = true
    }.layout { measurable, constraints ->
        val placeable = measurable.measure(constraints)
        val width = (placeable.width * (1f - collapse())).roundToInt().coerceAtLeast(0)
        layout(width, placeable.height) { placeable.place(0, 0) }
    }

/** Padding that moves with [collapse] without recomposition. */
internal fun Modifier.collapsePadding(
    collapse: () -> Float,
    horizontal: Pair<Dp, Dp>,
    vertical: Pair<Dp, Dp> = 0.dp to 0.dp,
): Modifier = layout { measurable, constraints ->
    val value = collapse().coerceIn(0f, 1f)
    val x = lerp(horizontal.first, horizontal.second, value).roundToPx()
    val y = lerp(vertical.first, vertical.second, value).roundToPx()
    val placeable = measurable.measure(constraints.offset(-2 * x, -2 * y))
    layout(placeable.width + 2 * x, placeable.height + 2 * y) { placeable.place(x, y) }
}
