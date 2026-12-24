package github.realtvop.aonsoku.ui.navigation

import androidx.compose.runtime.Composable
import androidx.navigation.NavBackStackEntry
import androidx.navigation.NavDestination
import androidx.navigation.NavDestinationBuilder
import androidx.navigation.NavGraphBuilder
import androidx.navigation.NavOptions
import androidx.navigation.Navigator
import androidx.navigation.get
import kotlin.reflect.KClass
import kotlinx.coroutines.flow.StateFlow

/**
 * Keeps the back stack of the pages that [PageHost] shows. Like the navigator
 * of a `NavHost`, whose pages cannot be shown by anything else.
 */
@Navigator.Name("page")
class PageNavigator : Navigator<PageNavigator.Destination>() {
    /** Only available once the controller has its graph. */
    val backStack: StateFlow<List<NavBackStackEntry>>
        get() = state.backStack

    override fun createDestination(): Destination = Destination(this) {}

    override fun navigate(
        entries: List<NavBackStackEntry>,
        navOptions: NavOptions?,
        navigatorExtras: Extras?,
    ) {
        entries.forEach { state.pushWithTransition(it) }
    }

    override fun popBackStack(popUpTo: NavBackStackEntry, savedState: Boolean) {
        state.popWithTransition(popUpTo, savedState)
    }

    /** Starts a page below the current one, which a back gesture is about to reveal. */
    internal fun prepareForTransition(entry: NavBackStackEntry) = state.prepareForTransition(entry)

    /** Resumes the current page, stops the covered ones and destroys those that were closed. */
    internal fun completeTransitions() {
        state.transitionsInProgress.value.forEach { state.markTransitionComplete(it) }
    }

    @NavDestination.ClassType(Composable::class)
    class Destination(
        navigator: PageNavigator,
        internal val content: @Composable (NavBackStackEntry) -> Unit,
    ) : NavDestination(navigator)
}

private class PageDestinationBuilder(
    private val pages: PageNavigator,
    route: KClass<*>,
    private val content: @Composable (NavBackStackEntry) -> Unit,
) : NavDestinationBuilder<PageNavigator.Destination>(pages, route, emptyMap()) {
    override fun instantiateDestination() = PageNavigator.Destination(pages, content)
}

fun NavGraphBuilder.page(route: KClass<*>, content: @Composable (NavBackStackEntry) -> Unit) {
    destination(PageDestinationBuilder(provider[PageNavigator::class], route, content))
}

/** Registers the page for routes of type [T]. */
inline fun <reified T : Any> NavGraphBuilder.page(
    noinline content: @Composable (NavBackStackEntry) -> Unit,
) = page(T::class, content)
