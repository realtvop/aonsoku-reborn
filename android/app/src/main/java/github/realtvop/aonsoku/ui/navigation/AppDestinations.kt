package github.realtvop.aonsoku.ui.navigation

import androidx.compose.animation.AnimatedContentScope
import androidx.compose.foundation.background
import androidx.compose.foundation.layout.Box
import androidx.compose.foundation.layout.fillMaxSize
import androidx.compose.material3.MaterialTheme
import androidx.compose.runtime.Composable
import androidx.compose.runtime.CompositionLocalProvider
import androidx.compose.runtime.LaunchedEffect
import androidx.compose.ui.Modifier
import androidx.navigation.NavBackStackEntry
import androidx.navigation.NavGraphBuilder
import androidx.navigation.compose.composable
import androidx.navigation.toRoute
import github.realtvop.aonsoku.plugins.data.FAVORITES_PLAYLIST_ID
import github.realtvop.aonsoku.ui.companion.CompanionFeedScreen
import github.realtvop.aonsoku.ui.companion.CompanionItemScreen
import github.realtvop.aonsoku.ui.companion.DiscoverScreen
import github.realtvop.aonsoku.ui.detail.AlbumScreen
import github.realtvop.aonsoku.ui.detail.ArtistScreen
import github.realtvop.aonsoku.ui.detail.PlaylistScreen
import github.realtvop.aonsoku.ui.home.HomeScreen
import github.realtvop.aonsoku.ui.library.AlbumsScreen
import github.realtvop.aonsoku.ui.library.ArtistsScreen
import github.realtvop.aonsoku.ui.library.LibraryScreen
import github.realtvop.aonsoku.ui.library.PlaylistsScreen
import github.realtvop.aonsoku.ui.library.RadiosScreen
import github.realtvop.aonsoku.ui.library.SongsScreen
import github.realtvop.aonsoku.ui.search.SearchScreen
import github.realtvop.aonsoku.ui.settings.SettingsScreen

/** Registers every destination of the signed-in app. */
fun NavGraphBuilder.appDestinations() {
    page<HomeRoute> { HomeScreen() }
    page<LibraryRoute> { LibraryScreen() }
    page<SearchRoute> { SearchScreen() }
    page<DiscoverRoute> { DiscoverScreen() }

    page<ArtistsRoute> { ArtistsScreen() }
    page<SongsRoute> { SongsScreen(it.toRoute()) }
    page<AlbumsRoute> { AlbumsScreen(it.toRoute()) }
    page<FavoritesRoute> { entry ->
        val navigator = LocalNavigator.current
        LaunchedEffect(entry) {
            navigator.controller.navigate(PlaylistRoute(FAVORITES_PLAYLIST_ID)) {
                popUpTo(entry.destination.id) { inclusive = true }
            }
        }
    }
    page<PlaylistsRoute> { PlaylistsScreen() }
    page<RadiosRoute> { RadiosScreen() }

    page<AlbumRoute> { AlbumScreen(it.toRoute()) }
    page<ArtistRoute> { ArtistScreen(it.toRoute()) }
    page<PlaylistRoute> { PlaylistScreen(it.toRoute()) }

    page<CompanionFeedRoute> { CompanionFeedScreen(it.toRoute()) }
    page<CompanionItemRoute> { CompanionItemScreen(it.toRoute()) }

    page<SettingsRoute> { SettingsScreen(it.toRoute()) }
}

/**
 * Registers a page drawn on the app background, so that a page zooming out of
 * its artwork or back hides the one below it wherever it still covers it.
 */
private inline fun <reified T : Any> NavGraphBuilder.page(
    noinline content: @Composable (NavBackStackEntry) -> Unit,
) {
    composable<T> { entry -> Page(entry, content) }
}

@Composable
private fun AnimatedContentScope.Page(
    entry: NavBackStackEntry,
    content: @Composable (NavBackStackEntry) -> Unit,
) {
    val zoom = LocalNavigator.current.zooms[entry.id]
    CompositionLocalProvider(LocalPageId provides entry.id, LocalPageZoom provides zoom) {
        if (zoom == null) {
            PageBackground { content(entry) }
        } else {
            ZoomingPage(zoom, entry.id) { PageBackground { content(entry) } }
        }
    }
}

@Composable
private fun PageBackground(content: @Composable () -> Unit) {
    Box(
        modifier = Modifier
            .fillMaxSize()
            .background(MaterialTheme.colorScheme.background),
    ) {
        content()
    }
}
