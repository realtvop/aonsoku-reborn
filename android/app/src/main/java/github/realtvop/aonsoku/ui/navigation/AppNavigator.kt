package github.realtvop.aonsoku.ui.navigation

import androidx.compose.runtime.Stable
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.setValue
import androidx.compose.runtime.staticCompositionLocalOf
import androidx.navigation.NavBackStackEntry
import androidx.navigation.NavDestination
import androidx.navigation.NavDestination.Companion.hasRoute
import androidx.navigation.NavGraph.Companion.findStartDestination
import androidx.navigation.NavHostController
import androidx.navigation.toRoute
import kotlin.reflect.KClass

/**
 * Navigation entry point handed to screens. Each top-level tab keeps its own
 * back stack; detail pages are pushed onto the stack of the tab they were
 * opened from.
 */
@Stable
class AppNavigator(
    val controller: NavHostController,
    initialTab: TopLevelTab = TopLevelTab.Home,
) {
    var currentTab by mutableStateOf(initialTab)
        private set

    /**
     * Runs whenever a page is requested, also when it is already open. The
     * shell uses it to close what covers the pages, such as the player.
     */
    var onOpen: () -> Unit = {}

    /** The pages that were opened by zooming out of their artwork. */
    val zooms = PageZooms()

    /** What brought the current page up; decides which transition plays. */
    private var lastMove: Move by mutableStateOf(Move.Pop)
    private var openingFrom: ZoomSource? = null

    /** The zoom of the current page, which back would play in reverse. */
    val currentZoom: PageZoom?
        get() = controller.currentBackStackEntry?.let { zooms[it.id] }

    /** Runs [action], letting the page it opens zoom out of [source]. */
    fun openFrom(source: ZoomSource?, action: () -> Unit) {
        openingFrom = source
        try {
            action()
        } finally {
            openingFrom = null
        }
    }

    /**
     * Pushes [route] unless that exact page is already on top (a second tap
     * on the same link). Another album or artist is a new page, so this must
     * not be a single-top launch, which would replace the page that is open.
     */
    fun open(route: Any) {
        onOpen()
        val current = controller.currentBackStackEntry
        val type: KClass<out Any> = route::class
        val alreadyOpen = current != null &&
            current.destination.hasRoute(type) &&
            runCatching { current.toRoute<Any>(type) == route }.getOrDefault(false)
        if (alreadyOpen) return
        controller.navigate(route)
        val page = controller.currentBackStackEntry ?: return
        lastMove = Move.Open(page.id)
        openingFrom?.takeIf { it.route == route }?.let { zooms.start(page.id, it) }
    }

    fun back() {
        if (!controller.popBackStack()) {
            selectTab(TopLevelTab.Home)
        }
    }

    /** Switch tabs, or return to the tab root when it is already selected. */
    fun selectTab(tab: TopLevelTab) {
        val route = tab.route()
        if (tab == currentTab) {
            controller.popBackStack(route, inclusive = false)
            return
        }
        currentTab = tab
        controller.navigate(route) {
            popUpTo(controller.graph.findStartDestination().id) { saveState = true }
            launchSingleTop = true
            restoreState = true
        }
        controller.currentBackStackEntry?.let { lastMove = Move.Tab(it.id) }
    }

    /**
     * Forgets the pages of a tab that is going away (Discover, once no
     * Companion Server is set up), selecting Home first when it is selected.
     */
    fun closeTab(tab: TopLevelTab) {
        if (tab == TopLevelTab.Home) return
        if (tab == currentTab) selectTab(TopLevelTab.Home)
        controller.clearBackStack(tab.route())
    }

    /** Whether [target] is coming up because its tab was selected. */
    fun isTabSwitch(target: NavBackStackEntry): Boolean = lastMove == Move.Tab(target.id)

    fun isTabRoot(entry: NavBackStackEntry): Boolean = tabOf(entry.destination) != null

    /** Whether the page is coming up because it was just opened. */
    internal fun isOpening(pageId: String): Boolean = lastMove == Move.Open(pageId)

    /**
     * Whether a page that is leaving stays on a back stack, below a page that
     * was opened over it or in a tab that was left. If not, it is closing.
     */
    internal fun isCovered(pageId: String): Boolean = when (val move = lastMove) {
        is Move.Open -> move.pageId != pageId
        is Move.Tab -> move.pageId != pageId
        Move.Pop -> false
    }

    /**
     * Keeps [currentTab] in sync when system back lands on another tab root.
     * Runs within every navigation: [open] and [selectTab] then say what it was.
     */
    fun onDestinationChanged(destination: NavDestination) {
        lastMove = Move.Pop
        tabOf(destination)?.let { currentTab = it }
    }

    private fun tabOf(destination: NavDestination): TopLevelTab? = when {
        destination.hasRoute<HomeRoute>() -> TopLevelTab.Home
        destination.hasRoute<DiscoverRoute>() -> TopLevelTab.Discover
        destination.hasRoute<LibraryRoute>() -> TopLevelTab.Library
        destination.hasRoute<SearchRoute>() -> TopLevelTab.Search
        else -> null
    }

    private fun TopLevelTab.route(): Any = when (this) {
        TopLevelTab.Home -> HomeRoute
        TopLevelTab.Discover -> DiscoverRoute
        TopLevelTab.Library -> LibraryRoute
        TopLevelTab.Search -> SearchRoute
    }
}

private sealed interface Move {
    data class Open(val pageId: String) : Move
    data class Tab(val pageId: String) : Move
    data object Pop : Move
}

val LocalNavigator = staticCompositionLocalOf<AppNavigator> {
    error("AppNavigator is not provided")
}
