package github.realtvop.aonsoku.ui.detail

import androidx.compose.animation.core.animateDpAsState
import androidx.compose.foundation.background
import androidx.compose.foundation.layout.Box
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.Spacer
import androidx.compose.foundation.layout.fillMaxSize
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.height
import androidx.compose.foundation.layout.heightIn
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.layout.size
import androidx.compose.foundation.layout.statusBarsPadding
import androidx.compose.foundation.layout.width
import androidx.compose.foundation.lazy.LazyColumn
import androidx.compose.foundation.lazy.LazyItemScope
import androidx.compose.foundation.lazy.itemsIndexed
import androidx.compose.foundation.lazy.rememberLazyListState
import androidx.compose.material.icons.Icons
import androidx.compose.material.icons.rounded.DragHandle
import androidx.compose.material3.Icon
import androidx.compose.material3.MaterialTheme
import androidx.compose.material3.Text
import androidx.compose.material3.TextButton
import androidx.compose.runtime.Composable
import androidx.compose.runtime.Immutable
import androidx.compose.runtime.LaunchedEffect
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.rememberUpdatedState
import androidx.compose.runtime.setValue
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.draw.drawBehind
import androidx.compose.ui.draw.shadow
import androidx.compose.ui.hapticfeedback.HapticFeedbackType
import androidx.compose.ui.platform.LocalHapticFeedback
import androidx.compose.ui.text.style.TextAlign
import androidx.compose.ui.text.style.TextOverflow
import androidx.compose.ui.unit.dp
import androidx.lifecycle.ViewModel
import androidx.lifecycle.compose.collectAsStateWithLifecycle
import androidx.lifecycle.viewModelScope
import github.realtvop.aonsoku.AppGraph
import github.realtvop.aonsoku.LocalAppGraph
import github.realtvop.aonsoku.data.Loadable
import github.realtvop.aonsoku.data.api.ApiException
import github.realtvop.aonsoku.data.model.Playlist
import github.realtvop.aonsoku.data.model.Song
import github.realtvop.aonsoku.data.runSuspendCatching
import github.realtvop.aonsoku.i18n.t
import github.realtvop.aonsoku.ui.components.CoverImage
import github.realtvop.aonsoku.ui.components.CoverKind
import github.realtvop.aonsoku.ui.components.ReorderState
import github.realtvop.aonsoku.ui.components.SubPageBarHeight
import github.realtvop.aonsoku.ui.components.detailPageContentPadding
import github.realtvop.aonsoku.ui.components.graphViewModel
import github.realtvop.aonsoku.ui.components.moveActions
import github.realtvop.aonsoku.ui.components.rememberReorderState
import github.realtvop.aonsoku.ui.components.reorderHandle
import github.realtvop.aonsoku.ui.components.reorderItem
import github.realtvop.aonsoku.ui.components.songCoverArt
import github.realtvop.aonsoku.ui.navigation.LocalNavigator
import github.realtvop.aonsoku.ui.navigation.PlaylistOrderRoute
import kotlinx.coroutines.Job
import kotlinx.coroutines.launch

/**
 * A song of the playlist being put in order. [key] is its place and id when
 * the playlist loaded, so it stays with the row while it moves and stays
 * unique when the playlist holds a song more than once.
 */
@Immutable
data class OrderRow(val key: String, val song: Song)

/**
 * The order editor: loads the playlist from the server, keeps the order on
 * screen while rows are dragged, and saves it with one write.
 */
class PlaylistOrderViewModel(private val graph: AppGraph, private val playlistId: String) : ViewModel() {
    /** The playlist as the server had it when the editor loaded it. */
    var playlist by mutableStateOf<Loadable<Playlist>>(Loadable.Loading)
        private set

    /** The order on screen. */
    var rows by mutableStateOf<List<OrderRow>>(emptyList())
        private set

    var saving by mutableStateOf(false)
        private set

    /** True once there is nothing left to do here: saved, or nothing changed. */
    var finished by mutableStateOf(false)
        private set

    private var loadJob: Job? = null

    init {
        load()
    }

    private fun load() {
        loadJob?.cancel()
        playlist = Loadable.Loading
        loadJob = viewModelScope.launch {
            runSuspendCatching { graph.library.freshPlaylist(playlistId) }
                .onSuccess { loaded ->
                    rows = loaded.entry.orEmpty().mapIndexed { index, song ->
                        OrderRow("$ROW_KEY$index:${song.id}", song)
                    }
                    playlist = Loadable.Ready(loaded)
                }
                .onFailure { error ->
                    playlist = Loadable.Failed(
                        offline = !graph.network.online || error is ApiException.NetworkUnreachable,
                    )
                }
        }
    }

    /** Moves the row with key [from] to where the row with key [to] is. */
    fun moveKey(from: Any, to: Any) {
        moveAt(rows.indexOfFirst { it.key == from }, rows.indexOfFirst { it.key == to })
    }

    fun moveAt(from: Int, to: Int) {
        if (saving || from !in rows.indices || to !in rows.indices || from == to) return
        rows = rows.toMutableList().apply { add(to, removeAt(from)) }
    }

    fun save() {
        val loaded = (playlist as? Loadable.Ready<Playlist>)?.value ?: return
        if (saving) return
        val songIds = rows.map { it.song.id }
        if (songIds == loaded.entry.orEmpty().map { it.id }) {
            finished = true
            return
        }
        saving = true
        graph.actions.reorderPlaylist(
            id = playlistId,
            songIds = songIds,
            onDone = { finished = true },
            onChanged = {
                saving = false
                load()
            },
            onFailed = { saving = false },
        )
    }

    companion object {
        const val ROW_KEY = "order-row:"
    }
}

@Composable
fun PlaylistOrderScreen(route: PlaylistOrderRoute) {
    val model = graphViewModel { PlaylistOrderViewModel(it, route.id) }
    val navigator = LocalNavigator.current

    if (model.finished) {
        LaunchedEffect(Unit) { navigator.back() }
    }

    when (val current = model.playlist) {
        is Loadable.Ready -> PlaylistOrderEditor(model, current.value.name, onCancel = navigator::back)
        is Loadable.Failed -> DetailFailure(current)
        Loadable.Loading -> DetailLoading()
    }
}

@Composable
private fun PlaylistOrderEditor(model: PlaylistOrderViewModel, title: String, onCancel: () -> Unit) {
    val graph = LocalAppGraph.current
    val haptics = LocalHapticFeedback.current
    val settings by graph.settings.state.collectAsStateWithLifecycle()
    val hapticsEnabled by rememberUpdatedState(settings.hapticFeedback)
    val listState = rememberLazyListState()
    val rows = model.rows
    val saving = model.saving
    val moveUp = t("generic.moveUp")
    val moveDown = t("generic.moveDown")

    val reorder = rememberReorderState(
        listState = listState,
        canMove = { from, to -> !model.saving && from.isOrderRow() && to.isOrderRow() },
        onMove = { from, to -> model.moveKey(from, to) },
        onDrop = {
            if (hapticsEnabled) haptics.performHapticFeedback(HapticFeedbackType.GestureEnd)
        },
        onLift = {
            if (hapticsEnabled) {
                haptics.performHapticFeedback(HapticFeedbackType.GestureThresholdActivate)
            }
        },
    )

    // The bar sits above the list, so a row dragged to the list's top edge scrolls it.
    Column(modifier = Modifier.fillMaxSize()) {
        PlaylistOrderBar(title = title, saving = saving, onCancel = onCancel, onSave = model::save)
        LazyColumn(
            state = listState,
            modifier = Modifier
                .fillMaxWidth()
                .weight(1f),
            contentPadding = detailPageContentPadding(),
        ) {
            itemsIndexed(
                items = rows,
                key = { _, row -> row.key },
                contentType = { _, _ -> "row" },
            ) { index, row ->
                val canMoveUp = !saving && index > 0
                val canMoveDown = !saving && index < rows.lastIndex
                OrderRowItem(
                    row = row,
                    reorder = reorder,
                    moveUpLabel = moveUp,
                    moveDownLabel = moveDown,
                    onMoveUp = if (canMoveUp) ({ model.moveAt(index, index - 1) }) else null,
                    onMoveDown = if (canMoveDown) ({ model.moveAt(index, index + 1) }) else null,
                )
            }
        }
    }
}

private fun Any.isOrderRow(): Boolean =
    (this as? String)?.startsWith(PlaylistOrderViewModel.ROW_KEY) == true

/** Cancel, the playlist's name, and Save. */
@Composable
private fun PlaylistOrderBar(title: String, saving: Boolean, onCancel: () -> Unit, onSave: () -> Unit) {
    Row(
        modifier = Modifier
            .fillMaxWidth()
            .background(MaterialTheme.colorScheme.background)
            .statusBarsPadding()
            .height(SubPageBarHeight)
            .padding(horizontal = 4.dp),
        verticalAlignment = Alignment.CenterVertically,
    ) {
        TextButton(onClick = onCancel) { Text(t("generic.cancel")) }
        Text(
            text = title,
            modifier = Modifier
                .weight(1f)
                .padding(horizontal = 4.dp),
            style = MaterialTheme.typography.titleMedium,
            textAlign = TextAlign.Center,
            maxLines = 1,
            overflow = TextOverflow.Ellipsis,
        )
        TextButton(onClick = onSave, enabled = !saving) { Text(t("playlist.reorder.save")) }
    }
}

/** Artwork, title and artist of a song, with the handle that drags it. */
@Composable
private fun LazyItemScope.OrderRowItem(
    row: OrderRow,
    reorder: ReorderState,
    moveUpLabel: String,
    moveDownLabel: String,
    onMoveUp: (() -> Unit)?,
    onMoveDown: (() -> Unit)?,
) {
    val lifted = reorder.isLifted(row.key)
    val elevation by animateDpAsState(if (lifted) 8.dp else 0.dp, label = "orderRowElevation")
    val liftedColor = MaterialTheme.colorScheme.surfaceContainerHigh
    val song = row.song
    Row(
        modifier = Modifier
            .reorderItem(this, reorder, row.key)
            .moveActions(moveUpLabel, moveDownLabel, onMoveUp, onMoveDown)
            .fillMaxWidth()
            .padding(horizontal = 8.dp)
            .shadow(elevation, MaterialTheme.shapes.medium, clip = true)
            .drawBehind { if (lifted) drawRect(liftedColor) }
            .heightIn(min = OrderRowHeight)
            .padding(start = 8.dp),
        verticalAlignment = Alignment.CenterVertically,
    ) {
        CoverImage(
            art = songCoverArt(song),
            modifier = Modifier.size(40.dp),
            kind = CoverKind.Song,
            shape = MaterialTheme.shapes.extraSmall,
        )
        Spacer(Modifier.width(12.dp))
        Column(modifier = Modifier.weight(1f).padding(vertical = 8.dp)) {
            Text(
                text = song.title,
                style = MaterialTheme.typography.bodyLarge,
                maxLines = 1,
                overflow = TextOverflow.Ellipsis,
            )
            val artist = song.artistLabel
            if (artist.isNotEmpty()) {
                Text(
                    text = artist,
                    style = MaterialTheme.typography.bodySmall,
                    color = MaterialTheme.colorScheme.onSurfaceVariant,
                    maxLines = 1,
                    overflow = TextOverflow.Ellipsis,
                )
            }
        }
        Box(
            modifier = Modifier
                .size(width = 48.dp, height = OrderRowHeight)
                .reorderHandle(reorder, row.key),
            contentAlignment = Alignment.Center,
        ) {
            Icon(
                Icons.Rounded.DragHandle,
                contentDescription = null,
                tint = MaterialTheme.colorScheme.onSurfaceVariant,
                modifier = Modifier.size(22.dp),
            )
        }
    }
}

private val OrderRowHeight = 60.dp
