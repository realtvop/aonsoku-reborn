package github.realtvop.aonsoku.ui.navigation

import androidx.compose.runtime.LaunchedEffect
import androidx.navigation.NavGraphBuilder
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
