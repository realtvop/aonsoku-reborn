package github.realtvop.aonsoku.ui.overlays

import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.layout.size
import androidx.compose.foundation.text.KeyboardOptions
import androidx.compose.foundation.text.input.TextFieldLineLimits
import androidx.compose.foundation.text.input.rememberTextFieldState
import androidx.compose.material.icons.Icons
import androidx.compose.material.icons.automirrored.rounded.QueueMusic
import androidx.compose.material.icons.rounded.Add
import androidx.compose.material.icons.rounded.Search
import androidx.compose.material3.Icon
import androidx.compose.material3.MaterialTheme
import androidx.compose.material3.OutlinedTextField
import androidx.compose.material3.Text
import androidx.compose.runtime.Composable
import androidx.compose.runtime.getValue
import androidx.compose.runtime.produceState
import androidx.compose.runtime.remember
import androidx.compose.ui.Modifier
import androidx.compose.ui.text.input.ImeAction
import androidx.compose.ui.unit.dp
import github.realtvop.aonsoku.LocalAppGraph
import github.realtvop.aonsoku.data.Loadable
import github.realtvop.aonsoku.data.model.Playlist
import github.realtvop.aonsoku.i18n.t
import github.realtvop.aonsoku.ui.components.ActionDivider
import github.realtvop.aonsoku.ui.components.ActionItem
import github.realtvop.aonsoku.ui.components.ActionSheet
import github.realtvop.aonsoku.ui.components.ListLoadingFooter
import github.realtvop.aonsoku.ui.components.ListMessage
import github.realtvop.aonsoku.ui.components.SheetTitle
import github.realtvop.aonsoku.ui.components.rememberLibraryMatches

/** Picks the playlist that songs are added to, or creates a new one for them. */
@Composable
fun AddToPlaylistSheet(overlay: Overlay.AddToPlaylist, controller: OverlayController) {
    val graph = LocalAppGraph.current
    val queryField = rememberTextFieldState()
    val query = queryField.text.toString()
    val playlists by produceState<List<Playlist>?>(initialValue = null) {
        val username = graph.session.credentials?.username
        graph.library.playlists().collect { loaded ->
            when (loaded) {
                is Loadable.Ready -> value = loaded.value.filter { it.isEditableBy(username) }
                is Loadable.Failed -> value = value.orEmpty()
                Loadable.Loading -> Unit
            }
        }
    }
    val matchingIds by rememberLibraryMatches(query) { playlistIds(it) }
    val filtered = remember(playlists, query, matchingIds) {
        val needle = query.trim()
        playlists?.filter { it.name.contains(needle, ignoreCase = true) || it.id in matchingIds }
    }

    fun add(playlist: Playlist?) {
        val album = overlay.album
        when {
            album != null -> graph.actions.addAlbumToPlaylist(album, playlist)
            playlist == null ->
                graph.actions.createPlaylistWith(overlay.suggestedName, overlay.songIds)
            else -> graph.actions.addToPlaylist(playlist, overlay.songIds)
        }
    }

    ActionSheet(onDismiss = controller::dismiss) {
        SheetTitle(t("options.playlist.add"))
        OutlinedTextField(
            state = queryField,
            modifier = Modifier
                .fillMaxWidth()
                .padding(start = 20.dp, end = 20.dp, bottom = 8.dp),
            placeholder = { Text(t("options.playlist.search")) },
            leadingIcon = {
                Icon(Icons.Rounded.Search, contentDescription = null, Modifier.size(20.dp))
            },
            lineLimits = TextFieldLineLimits.SingleLine,
            shape = MaterialTheme.shapes.extraLarge,
            keyboardOptions = KeyboardOptions(imeAction = ImeAction.Search),
        )
        ActionItem(
            icon = Icons.Rounded.Add,
            label = t("options.playlist.create"),
            onClick = { add(null) },
        )
        ActionDivider()
        when {
            filtered == null -> ListLoadingFooter()
            filtered.isEmpty() -> ListMessage(t("options.playlist.notFound"))
            else -> filtered.forEach { playlist ->
                ActionItem(
                    icon = Icons.AutoMirrored.Rounded.QueueMusic,
                    label = playlist.name,
                    onClick = { add(playlist) },
                )
            }
        }
    }
}
