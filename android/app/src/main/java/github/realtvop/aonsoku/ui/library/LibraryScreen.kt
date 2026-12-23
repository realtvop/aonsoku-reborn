package github.realtvop.aonsoku.ui.library

import androidx.compose.foundation.background
import androidx.compose.foundation.combinedClickable
import androidx.compose.foundation.layout.Box
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.Spacer
import androidx.compose.foundation.layout.fillMaxSize
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.height
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.layout.size
import androidx.compose.foundation.layout.width
import androidx.compose.foundation.lazy.LazyColumn
import androidx.compose.foundation.lazy.items
import androidx.compose.material.icons.Icons
import androidx.compose.material.icons.automirrored.rounded.KeyboardArrowRight
import androidx.compose.material.icons.automirrored.rounded.QueueMusic
import androidx.compose.material.icons.rounded.Add
import androidx.compose.material.icons.rounded.Album
import androidx.compose.material.icons.rounded.Mic
import androidx.compose.material.icons.rounded.MusicNote
import androidx.compose.material.icons.rounded.Radio
import androidx.compose.material3.Icon
import androidx.compose.material3.IconButton
import androidx.compose.material3.MaterialTheme
import androidx.compose.material3.Text
import androidx.compose.runtime.Composable
import androidx.compose.runtime.getValue
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.draw.clip
import androidx.compose.ui.graphics.vector.ImageVector
import androidx.compose.ui.hapticfeedback.HapticFeedbackType
import androidx.compose.ui.platform.LocalHapticFeedback
import androidx.compose.ui.text.style.TextOverflow
import androidx.compose.ui.unit.dp
import androidx.lifecycle.ViewModel
import androidx.lifecycle.compose.collectAsStateWithLifecycle
import androidx.lifecycle.viewModelScope
import github.realtvop.aonsoku.AppGraph
import github.realtvop.aonsoku.LocalAppGraph
import github.realtvop.aonsoku.data.LibraryChange
import github.realtvop.aonsoku.data.Loadable
import github.realtvop.aonsoku.data.image.CoverArt
import github.realtvop.aonsoku.data.model.Playlist
import github.realtvop.aonsoku.i18n.t
import github.realtvop.aonsoku.plugins.data.FAVORITES_PLAYLIST_ID
import github.realtvop.aonsoku.ui.components.CoverImage
import github.realtvop.aonsoku.ui.components.CoverKind
import github.realtvop.aonsoku.ui.components.LoadableSource
import github.realtvop.aonsoku.ui.components.RootHeader
import github.realtvop.aonsoku.ui.components.graphViewModel
import github.realtvop.aonsoku.ui.navigation.AlbumsRoute
import github.realtvop.aonsoku.ui.navigation.ArtistsRoute
import github.realtvop.aonsoku.ui.navigation.LocalNavigator
import github.realtvop.aonsoku.ui.navigation.PlaylistRoute
import github.realtvop.aonsoku.ui.navigation.PlaylistsRoute
import github.realtvop.aonsoku.ui.navigation.RadiosRoute
import github.realtvop.aonsoku.ui.navigation.SongsRoute
import github.realtvop.aonsoku.ui.navigation.rememberZoomSource
import github.realtvop.aonsoku.ui.navigation.zoomSource
import github.realtvop.aonsoku.ui.overlays.LocalOverlays
import github.realtvop.aonsoku.ui.overlays.Overlay
import github.realtvop.aonsoku.ui.shell.floatingBarsContentPadding
import kotlinx.coroutines.flow.drop
import kotlinx.coroutines.launch

class LibraryViewModel(graph: AppGraph) : ViewModel() {
    val playlists = LoadableSource(viewModelScope) { graph.library.playlists() }
    val favorites = LoadableSource(viewModelScope) { graph.library.playlist(FAVORITES_PLAYLIST_ID) }

    init {
        viewModelScope.launch {
            graph.library.changes.collect { change ->
                if (change == LibraryChange.Playlists || change == LibraryChange.Library) {
                    playlists.reload()
                }
                if (change == LibraryChange.Favorites || change == LibraryChange.Library) {
                    favorites.reload()
                }
            }
        }
        viewModelScope.launch {
            graph.network.isOnline.drop(1).collect { online ->
                if (online) favorites.reload()
            }
        }
    }
}

@Composable
internal fun LibraryViewModel.displayedPlaylists(): List<Playlist> {
    val playlists by this.playlists.state.collectAsStateWithLifecycle()
    val favorites by this.favorites.state.collectAsStateWithLifecycle()
    val name = t("favorites.playlistTitle")
    val favorite = (favorites as? Loadable.Ready<Playlist>)?.value?.copy(name = name)
        ?: Playlist.favorites(name)
    val real = (playlists as? Loadable.Ready<List<Playlist>>)?.value.orEmpty()
    return listOf(favorite) + real.filterNot { it.isFavorites }
}

@Composable
fun LibraryScreen() {
    val model = graphViewModel { LibraryViewModel(it) }
    val playlists = model.displayedPlaylists()
    val settings by LocalAppGraph.current.settings.state.collectAsStateWithLifecycle()
    val navigator = LocalNavigator.current
    val overlays = LocalOverlays.current

    Column(modifier = Modifier.fillMaxSize()) {
        RootHeader(title = t("sidebar.library"))
        LazyColumn(
            modifier = Modifier.fillMaxSize(),
            contentPadding = floatingBarsContentPadding(),
        ) {
            item(key = "artists") {
                LibraryRow(Icons.Rounded.Mic, t("sidebar.artists")) { navigator.open(ArtistsRoute) }
            }
            item(key = "songs") {
                LibraryRow(Icons.Rounded.MusicNote, t("sidebar.songs")) {
                    navigator.open(SongsRoute())
                }
            }
            item(key = "albums") {
                LibraryRow(Icons.Rounded.Album, t("sidebar.albums")) { navigator.open(AlbumsRoute()) }
            }
            if (!settings.hideRadios) {
                item(key = "radios") {
                    LibraryRow(Icons.Rounded.Radio, t("sidebar.radios")) {
                        navigator.open(RadiosRoute)
                    }
                }
            }
            item(key = "playlists-title") {
                Row(
                    modifier = Modifier
                        .fillMaxWidth()
                        .padding(start = 20.dp, end = 8.dp, top = 20.dp, bottom = 4.dp),
                    verticalAlignment = Alignment.CenterVertically,
                ) {
                    Text(
                        text = t("sidebar.playlists"),
                        style = MaterialTheme.typography.titleLarge,
                        modifier = Modifier.weight(1f),
                    )
                    IconButton(onClick = { navigator.open(PlaylistsRoute) }) {
                        Icon(
                            Icons.AutoMirrored.Rounded.KeyboardArrowRight,
                            contentDescription = t("sidebar.playlists"),
                        )
                    }
                    IconButton(onClick = { overlays.show(Overlay.PlaylistForm()) }) {
                        Icon(
                            Icons.Rounded.Add,
                            contentDescription = t("playlist.form.create.title"),
                        )
                    }
                }
            }
            items(playlists, key = { "playlist-${it.id}" }) { playlist ->
                LibraryPlaylistRow(playlist)
            }
        }
    }
}

@Composable
internal fun LibraryPlaylistRow(playlist: Playlist) {
    val navigator = LocalNavigator.current
    val overlays = LocalOverlays.current
    LibraryRow(
        icon = Icons.AutoMirrored.Rounded.QueueMusic,
        label = playlist.name,
        favoriteArtwork = playlist.isFavorites,
        onLongClick = { overlays.show(Overlay.PlaylistMenu(playlist, showPlay = true)) },
        opens = PlaylistRoute(playlist.id),
        onClick = { navigator.open(PlaylistRoute(playlist.id)) },
    )
}

@Composable
private fun LibraryRow(
    icon: ImageVector,
    label: String,
    favoriteArtwork: Boolean = false,
    onLongClick: (() -> Unit)? = null,
    /** The playlist page [onClick] opens, which zooms out of the row's tile. */
    opens: Any? = null,
    onClick: () -> Unit,
) {
    val haptics = LocalHapticFeedback.current
    val navigator = LocalNavigator.current
    val zoom = rememberZoomSource(
        route = opens,
        // Other rows show an icon, which the page's cover fades into.
        art = if (favoriteArtwork) CoverArt(FAVORITES_PLAYLIST_ID) else null,
        kind = CoverKind.Playlist,
        shape = MaterialTheme.shapes.medium,
    )
    Row(
        modifier = Modifier
            .fillMaxWidth()
            .padding(horizontal = 8.dp, vertical = 2.dp)
            .clip(MaterialTheme.shapes.large)
            .combinedClickable(
                onClick = { navigator.openFrom(zoom, onClick) },
                onLongClick = onLongClick?.let { action ->
                    {
                        haptics.performHapticFeedback(HapticFeedbackType.LongPress)
                        action()
                    }
                },
            )
            .height(56.dp)
            .padding(horizontal = 12.dp),
        verticalAlignment = Alignment.CenterVertically,
    ) {
        if (favoriteArtwork) {
            CoverImage(
                art = CoverArt(FAVORITES_PLAYLIST_ID),
                modifier = Modifier.size(40.dp).zoomSource(zoom),
                kind = CoverKind.Playlist,
                shape = MaterialTheme.shapes.medium,
            )
        } else Box(
            modifier = Modifier
                .size(40.dp)
                .zoomSource(zoom)
                .clip(MaterialTheme.shapes.medium)
                .background(MaterialTheme.colorScheme.surfaceContainerHighest),
            contentAlignment = Alignment.Center,
        ) {
            Icon(icon, contentDescription = null, modifier = Modifier.size(20.dp))
        }
        Spacer(Modifier.width(14.dp))
        Text(
            text = label,
            style = MaterialTheme.typography.bodyLarge,
            maxLines = 1,
            overflow = TextOverflow.Ellipsis,
        )
    }
}
