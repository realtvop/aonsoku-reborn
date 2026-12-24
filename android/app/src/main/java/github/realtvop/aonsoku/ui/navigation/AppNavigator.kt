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
import github.realtvop.aonsoku.plugins.data.CompanionPreviewIds
import kotlin.reflect.KClass

/**
 * Navigation entry point handed to screens. Each top-level tab keeps its own
 * back stack; detail pages are pushed onto the stack of the tab they were
 * opened from.
 */
@Stable
class AppNavigator(
    val controller: NavHostController,
    val stage: PageStage,
    initialTab: TopLevelTab = TopLevelTab.Home,
) {
    var currentTab by mutableStateOf(initialTab)
        private set

    /**
     * Runs whenever a page is requested, also when it is already open. The
     * shell uses it to close what covers the pages, such as the player.
     */
    var onOpen: () -> Unit = {}

    private var openingFrom: ZoomSource? = null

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
     * The album or artist of a Companion preview opens at its source.
     */
    fun open(route: Any) = openPage(atSource(route))

    private fun openPage(route: Any) {
        onOpen()
        val current = controller.currentBackStackEntry
        val type: KClass<out Any> = route::class
        val alreadyOpen = current != null &&
            current.destination.hasRoute(type) &&
            runCatching { current.toRoute<Any>(type) == route }.getOrDefault(false)
        if (alreadyOpen) return
        controller.navigate(route)
        val page = controller.currentBackStackEntry ?: return
        if (current == null || page.id == current.id) return
        stage.open(page, current, openingFrom?.takeIf { it.route == route })
    }

    fun back() {
        val closed = controller.currentBackStackEntry
        if (controller.popBackStack()) {
            playClose(closed)
        } else {
            selectTab(TopLevelTab.Home)
        }
    }

    /** Goes back for the system: its button, or a gesture that was let go. */
    internal fun commitBack() {
        val closed = controller.currentBackStackEntry
        if (controller.popBackStack()) playClose(closed) else stage.release()
    }

    private fun playClose(closed: NavBackStackEntry?) {
        val current = controller.currentBackStackEntry
        // Back leads from the root of one tab to another's: as if it was selected.
        val betweenTabs = closed != null && current != null && isTabRoot(closed) && isTabRoot(current)
        if (closed == null || current == null || (betweenTabs && !stage.isHeld)) {
            stage.stop()
        } else {
            stage.close(closed, current)
        }
    }

    /** Switch tabs, or return to the tab root when it is already selected. */
    fun selectTab(tab: TopLevelTab) {
        val route = tab.route()
        if (tab == currentTab) {
            val closed = controller.currentBackStackEntry
            if (closed != null && !isTabRoot(closed) &&
                controller.popBackStack(route, inclusive = false)
            ) {
                playClose(closed)
            }
            return
        }
        currentTab = tab
        controller.navigate(route) {
            popUpTo(controller.graph.findStartDestination().id) { saveState = true }
            launchSingleTop = true
            restoreState = true
        }
        stage.stop()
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

    private fun isTabRoot(entry: NavBackStackEntry): Boolean = tabOf(entry.destination) != null

    /** Keeps [currentTab] in sync when system back lands on another tab root. */
    fun onDestinationChanged(destination: NavDestination) {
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

val LocalNavigator = staticCompositionLocalOf<AppNavigator> {
    error("AppNavigator is not provided")
}

/** The source's own page for the album or artist ID of a Companion preview; any other route as it is. */
private fun atSource(route: Any): Any {
    val id = when (route) {
        is AlbumRoute -> route.id
        is ArtistRoute -> route.id
        else -> return route
    }
    val (provider, kind, externalId) = CompanionPreviewIds.itemPage(id) ?: return route
    return CompanionItemRoute(provider, kind, externalId)
}
