package github.realtvop.aonsoku.ui.library

import androidx.compose.foundation.layout.Box
import androidx.compose.foundation.layout.fillMaxSize
import androidx.compose.foundation.lazy.LazyColumn
import androidx.compose.foundation.lazy.items
import androidx.compose.foundation.lazy.rememberLazyListState
import androidx.compose.material.icons.Icons
import androidx.compose.material.icons.automirrored.rounded.Sort
import androidx.compose.material.icons.rounded.Add
import androidx.compose.material.icons.rounded.Search
import androidx.compose.material3.Icon
import androidx.compose.material3.IconButton
import androidx.compose.runtime.Composable
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.saveable.rememberSaveable
import androidx.compose.runtime.setValue
import androidx.compose.ui.Modifier
import github.realtvop.aonsoku.data.model.Playlist
import github.realtvop.aonsoku.i18n.t
import github.realtvop.aonsoku.ui.components.ActionDivider
import github.realtvop.aonsoku.ui.components.ActionSheet
import github.realtvop.aonsoku.ui.components.ChoiceItem
import github.realtvop.aonsoku.ui.components.ListMessage
import github.realtvop.aonsoku.ui.components.ListSearchBar
import github.realtvop.aonsoku.ui.components.PageTitle
import github.realtvop.aonsoku.ui.components.SubPageTopBar
import github.realtvop.aonsoku.ui.components.graphViewModel
import github.realtvop.aonsoku.ui.components.rememberLibraryMatches
import github.realtvop.aonsoku.ui.components.rememberTitleCollapsed
import github.realtvop.aonsoku.ui.components.subPageContentPadding
import github.realtvop.aonsoku.ui.overlays.LocalOverlays
import github.realtvop.aonsoku.ui.overlays.Overlay

@Composable
fun PlaylistsScreen() {
    val model = graphViewModel { LibraryViewModel(it) }
    val playlists = model.displayedPlaylists()
    val overlays = LocalOverlays.current
    val listState = rememberLazyListState()
    val collapsed by rememberTitleCollapsed(listState)
    val title = t("sidebar.playlists")
    var query by rememberSaveable { mutableStateOf("") }
    var searchOpen by rememberSaveable { mutableStateOf(false) }
    var sortOpen by rememberSaveable { mutableStateOf(false) }
    var sortByCount by rememberSaveable { mutableStateOf(false) }
    var ascending by rememberSaveable { mutableStateOf(true) }

    val byName = compareBy<Playlist> { it.name.lowercase() }
    val order = if (sortByCount) compareBy(Playlist::songCount).then(byName) else byName
    val matchingIds by rememberLibraryMatches(query) { playlistIds(it) }
    val visible = playlists.filter {
        it.name.contains(query.trim(), ignoreCase = true) || it.id in matchingIds
    }
    val ordered = visible.filter { it.isFavorites } + visible.filterNot { it.isFavorites }
        .sortedWith(if (ascending) order else order.reversed())

    Box(Modifier.fillMaxSize()) {
        LazyColumn(
            state = listState,
            modifier = Modifier.fillMaxSize(),
            contentPadding = subPageContentPadding(),
        ) {
            item(key = "title") {
                PageTitle(title = title, count = ordered.size.toString()) {
                    IconButton(onClick = { searchOpen = !searchOpen }) {
                        Icon(Icons.Rounded.Search, contentDescription = t("options.playlist.search"))
                    }
                    IconButton(onClick = { sortOpen = true }) {
                        Icon(Icons.AutoMirrored.Rounded.Sort, contentDescription = t("album.list.filter.label"))
                    }
                    IconButton(onClick = { overlays.show(Overlay.PlaylistForm()) }) {
                        Icon(Icons.Rounded.Add, contentDescription = t("playlist.form.create.title"))
                    }
                }
            }
            item(key = "search") {
                ListSearchBar(
                    open = searchOpen,
                    query = query,
                    onQueryChange = { query = it },
                    placeholder = t("options.playlist.search"),
                )
            }
            if (ordered.isEmpty()) {
                item(key = "empty") { ListMessage(t("options.playlist.notFound")) }
            }
            items(ordered, key = { it.id }) { playlist -> LibraryPlaylistRow(playlist) }
        }
        SubPageTopBar(title = title, collapsed = collapsed)
    }

    if (sortOpen) {
        ActionSheet(onDismiss = { sortOpen = false }) {
            ChoiceItem(t("table.columns.name"), selected = !sortByCount) { sortByCount = false }
            ChoiceItem(t("table.columns.songCount"), selected = sortByCount) { sortByCount = true }
            ActionDivider()
            ChoiceItem(t("table.sort.asc"), selected = ascending) { ascending = true }
            ChoiceItem(t("table.sort.desc"), selected = !ascending) { ascending = false }
        }
    }
}
