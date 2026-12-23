package github.realtvop.aonsoku.ui.shell

import androidx.compose.animation.AnimatedVisibility
import androidx.compose.animation.animateColorAsState
import androidx.compose.animation.core.animateFloatAsState
import androidx.compose.animation.expandHorizontally
import androidx.compose.animation.fadeIn
import androidx.compose.animation.fadeOut
import androidx.compose.animation.shrinkHorizontally
import androidx.compose.foundation.background
import androidx.compose.foundation.interaction.MutableInteractionSource
import androidx.compose.foundation.interaction.collectIsPressedAsState
import androidx.compose.foundation.layout.Box
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.Spacer
import androidx.compose.foundation.layout.fillMaxHeight
import androidx.compose.foundation.layout.height
import androidx.compose.foundation.layout.size
import androidx.compose.foundation.layout.width
import androidx.compose.foundation.selection.selectable
import androidx.compose.foundation.shape.CircleShape
import androidx.compose.foundation.shape.RoundedCornerShape
import androidx.compose.material.icons.Icons
import androidx.compose.material.icons.outlined.Explore
import androidx.compose.material.icons.outlined.Home
import androidx.compose.material.icons.outlined.LibraryMusic
import androidx.compose.material.icons.rounded.Explore
import androidx.compose.material.icons.rounded.Home
import androidx.compose.material.icons.rounded.LibraryMusic
import androidx.compose.material.icons.rounded.Search
import androidx.compose.material3.Icon
import androidx.compose.material3.MaterialTheme
import androidx.compose.material3.Surface
import androidx.compose.material3.Text
import androidx.compose.material3.ripple
import androidx.compose.runtime.Composable
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.remember
import androidx.compose.runtime.saveable.rememberSaveable
import androidx.compose.runtime.setValue
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.graphics.graphicsLayer
import androidx.compose.ui.graphics.vector.ImageVector
import androidx.compose.ui.platform.LocalConfiguration
import androidx.compose.ui.semantics.Role
import androidx.compose.ui.semantics.clearAndSetSemantics
import androidx.compose.ui.semantics.contentDescription
import androidx.compose.ui.semantics.semantics
import androidx.compose.ui.text.style.TextOverflow
import androidx.compose.ui.unit.IntSize
import androidx.compose.ui.unit.dp
import androidx.compose.ui.unit.lerp
import androidx.compose.ui.util.lerp
import github.realtvop.aonsoku.i18n.t
import github.realtvop.aonsoku.ui.navigation.TopLevelTab

/** Height of the floating bar surfaces, used to pad scrolling content. */
val FloatingNavBarHeight = 56.dp

// Around the 40 dp tabs inside the bar, half of the horizontal space each.
private val BarInset = 6.dp
private val TabInset = 2.dp
private val BarVerticalInset = 8.dp

private val TabCorner = 20.dp

/**
 * Corners of the collapsed bar. A rounded square, as Material's floating
 * buttons are, sets it apart from the round player and Search beside it.
 */
private val CollapsedCorner = 18.dp

/**
 * Floating bottom navigation: a pill holding the Home and Library tabs. Only
 * the selected tab has an icon beside its label, which keeps the bar small.
 * [showDiscover] adds the Discover tab between them while a Companion Server is
 * set up; where three labels do not fit, the other tabs then show their icon
 * instead.
 *
 * As [collapse] goes to 1 the bar shrinks into a button that shows the current
 * tab and calls [onExpand].
 */
@Composable
fun FloatingNavBar(
    currentTab: TopLevelTab,
    onSelect: (TopLevelTab) -> Unit,
    modifier: Modifier = Modifier,
    showDiscover: Boolean = false,
    collapsed: Boolean = false,
    collapse: () -> Float = { 0f },
    onExpand: () -> Unit = {},
) {
    val configuration = LocalConfiguration.current
    val iconsOnly = showDiscover &&
        configuration.screenWidthDp < LABELS_WIDTH_DP * configuration.fontScale
    // Search is not in the bar: there the tab it was opened from stands for it.
    var lastTab by rememberSaveable { mutableStateOf(TopLevelTab.Home) }
    if (currentTab != TopLevelTab.Search && currentTab != lastTab) lastTab = currentTab

    val tab = @Composable { tab: TopLevelTab, label: String, icon: ImageVector, selectedIcon: ImageVector ->
        NavPill(
            label = label,
            icon = icon,
            selectedIcon = selectedIcon,
            selected = currentTab == tab,
            onClick = { if (collapsed) onExpand() else onSelect(tab) },
            iconOnly = iconsOnly,
            stays = tab == lastTab,
            collapsed = collapsed,
            collapse = collapse,
        )
    }
    Row(
        modifier = modifier
            .floatingBarSurface(MaterialTheme.colorScheme.surfaceContainerHigh) {
                lerp(FloatingNavBarHeight / 2, CollapsedCorner, collapse().coerceIn(0f, 1f))
            }
            .height(FloatingNavBarHeight)
            .collapsePadding(collapse, BarInset to 0.dp, BarVerticalInset to 0.dp),
        verticalAlignment = Alignment.CenterVertically,
    ) {
        tab(TopLevelTab.Home, t("sidebar.home"), Icons.Outlined.Home, Icons.Rounded.Home)
        AnimatedVisibility(
            visible = showDiscover,
            enter = expandHorizontally() + fadeIn(),
            exit = shrinkHorizontally() + fadeOut(),
        ) {
            tab(TopLevelTab.Discover, t("companion.title"), Icons.Outlined.Explore, Icons.Rounded.Explore)
        }
        tab(
            TopLevelTab.Library,
            t("sidebar.library"),
            Icons.Outlined.LibraryMusic,
            Icons.Rounded.LibraryMusic,
        )
    }
}

/** The round Search action beside the navigation bar. */
@Composable
fun FloatingSearchButton(selected: Boolean, onClick: () -> Unit, modifier: Modifier = Modifier) {
    val container by animateColorAsState(
        targetValue = if (selected) {
            MaterialTheme.colorScheme.primary
        } else {
            MaterialTheme.colorScheme.surfaceContainerHigh
        },
        animationSpec = MaterialTheme.motionScheme.defaultEffectsSpec(),
        label = "searchContainer",
    )
    val content by animateColorAsState(
        targetValue = if (selected) {
            MaterialTheme.colorScheme.onPrimary
        } else {
            MaterialTheme.colorScheme.onSurface
        },
        animationSpec = MaterialTheme.motionScheme.defaultEffectsSpec(),
        label = "searchContent",
    )
    val interaction = remember { MutableInteractionSource() }
    val label = t("sidebar.miniSearch")
    Surface(
        onClick = onClick,
        modifier = modifier
            .size(FloatingNavBarHeight)
            .pressScale(interaction)
            .semantics { contentDescription = label },
        shape = CircleShape,
        color = container,
        contentColor = content,
        shadowElevation = 8.dp,
        interactionSource = interaction,
    ) {
        Box(contentAlignment = Alignment.Center) {
            Icon(Icons.Rounded.Search, contentDescription = null)
        }
    }
}

@Composable
private fun NavPill(
    label: String,
    icon: ImageVector,
    selectedIcon: ImageVector,
    selected: Boolean,
    onClick: () -> Unit,
    /** Shows the icon instead of the label while the tab is not selected. */
    iconOnly: Boolean,
    /** The tab that is left when the bar collapses. */
    stays: Boolean,
    collapsed: Boolean,
    collapse: () -> Float,
) {
    val showIcon = selected || iconOnly || (stays && collapsed)
    val showLabel = selected || !iconOnly
    val sizeSpec = MaterialTheme.motionScheme.fastSpatialSpec<IntSize>()
    val fadeSpec = MaterialTheme.motionScheme.fastEffectsSpec<Float>()
    val container by animateColorAsState(
        targetValue = if (selected) {
            MaterialTheme.colorScheme.secondaryContainer
        } else {
            MaterialTheme.colorScheme.secondaryContainer.copy(alpha = 0f)
        },
        animationSpec = MaterialTheme.motionScheme.defaultEffectsSpec(),
        label = "navPillContainer",
    )
    val content by animateColorAsState(
        targetValue = if (selected) {
            MaterialTheme.colorScheme.onSecondaryContainer
        } else {
            MaterialTheme.colorScheme.onSurfaceVariant
        },
        animationSpec = MaterialTheme.motionScheme.defaultEffectsSpec(),
        label = "navPillContent",
    )
    val interaction = remember { MutableInteractionSource() }
    Row(
        modifier = Modifier
            .then(if (stays) Modifier else Modifier.collapseWidth(collapse))
            .then(if (collapsed && !stays) Modifier.clearAndSetSemantics { } else Modifier)
            .collapsePadding(collapse, TabInset to 0.dp)
            .fillMaxHeight()
            .pressScale(interaction)
            .graphicsLayer {
                shape = RoundedCornerShape(lerp(TabCorner, CollapsedCorner, collapse().coerceIn(0f, 1f)))
                clip = true
            }
            .background(container)
            .selectable(
                selected = selected,
                onClick = onClick,
                enabled = stays || !collapsed,
                role = Role.Tab,
                interactionSource = interaction,
                indication = ripple(),
            )
            .then(
                if (showLabel && !collapsed) {
                    Modifier
                } else {
                    Modifier.clearAndSetSemantics { contentDescription = label }
                },
            )
            .collapsePadding(collapse, 12.dp to 18.dp),
        verticalAlignment = Alignment.CenterVertically,
    ) {
        AnimatedVisibility(
            visible = showIcon,
            enter = expandHorizontally(sizeSpec) + fadeIn(fadeSpec),
            exit = shrinkHorizontally(sizeSpec) + fadeOut(fadeSpec),
        ) {
            Icon(
                imageVector = if (selected) selectedIcon else icon,
                contentDescription = null,
                tint = content,
                modifier = Modifier
                    .size(20.dp)
                    .graphicsLayer {
                        val scale = lerp(1f, COLLAPSED_ICON_SCALE, collapse())
                        scaleX = scale
                        scaleY = scale
                    },
            )
        }
        Row(modifier = Modifier.collapseWidth(collapse)) {
            AnimatedVisibility(
                visible = showIcon && showLabel,
                enter = expandHorizontally(sizeSpec),
                exit = shrinkHorizontally(sizeSpec),
            ) {
                Spacer(Modifier.width(8.dp))
            }
            AnimatedVisibility(
                visible = showLabel,
                enter = expandHorizontally(sizeSpec) + fadeIn(fadeSpec),
                exit = shrinkHorizontally(sizeSpec) + fadeOut(fadeSpec),
            ) {
                Text(
                    text = label,
                    style = MaterialTheme.typography.labelLarge,
                    color = content,
                    maxLines = 1,
                    overflow = TextOverflow.Ellipsis,
                )
            }
        }
    }
}

/** From 20 to 24 dp, the size of the Search icon. */
private const val COLLAPSED_ICON_SCALE = 1.2f

/** Below this width, at normal text size, three labels and Search do not fit. */
private const val LABELS_WIDTH_DP = 400

/** Expressive press feedback: the element springs slightly smaller while held. */
@Composable
fun Modifier.pressScale(
    interactionSource: MutableInteractionSource,
    pressedScale: Float = 0.94f,
): Modifier {
    val pressed by interactionSource.collectIsPressedAsState()
    val scale by animateFloatAsState(
        targetValue = if (pressed) pressedScale else 1f,
        animationSpec = MaterialTheme.motionScheme.fastSpatialSpec(),
        label = "pressScale",
    )
    return graphicsLayer {
        scaleX = scale
        scaleY = scale
    }
}
