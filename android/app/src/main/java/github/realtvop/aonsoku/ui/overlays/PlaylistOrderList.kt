package github.realtvop.aonsoku.ui.overlays

import androidx.compose.animation.core.animateDpAsState
import androidx.compose.foundation.layout.Box
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.Spacer
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.heightIn
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.layout.size
import androidx.compose.foundation.layout.width
import androidx.compose.foundation.lazy.LazyItemScope
import androidx.compose.foundation.lazy.LazyListScope
import androidx.compose.foundation.lazy.LazyListState
import androidx.compose.foundation.lazy.itemsIndexed
import androidx.compose.material.icons.Icons
import androidx.compose.material.icons.rounded.DragHandle
import androidx.compose.material3.Icon
import androidx.compose.material3.MaterialTheme
import androidx.compose.material3.Text
import androidx.compose.runtime.Composable
import androidx.compose.runtime.Immutable
import androidx.compose.runtime.Stable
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
import androidx.compose.ui.text.style.TextOverflow
import androidx.compose.ui.unit.dp
import androidx.lifecycle.compose.collectAsStateWithLifecycle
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
import github.realtvop.aonsoku.ui.components.ListLoadingFooter
import github.realtvop.aonsoku.ui.components.ListMessage
import github.realtvop.aonsoku.ui.components.ReorderState
import github.realtvop.aonsoku.ui.components.moveActions
import github.realtvop.aonsoku.ui.components.rememberReorderState
import github.realtvop.aonsoku.ui.components.reorderHandle
import github.realtvop.aonsoku.ui.components.reorderItem
import github.realtvop.aonsoku.ui.components.songCoverArt
import kotlinx.coroutines.CoroutineScope
import kotlinx.coroutines.Job
import kotlinx.coroutines.launch

/** An editable playlist ([Playlist.isEditableBy]) with at least two songs. */
internal fun Playlist.canEditOrder(username: String?): Boolean =
    isEditableBy(username) && maxOf(songCount, entry?.size ?: 0) >= 2

/**
 * A song of the playlist being put in order. [key] is its place and id when
 * the playlist loaded, so it stays with the row while it moves and stays
 * unique when the playlist holds a song more than once.
 */
@Immutable
internal data class OrderRow(val key: String, val song: Song)

/**
 * The song order in a playlist's edit form: loads the playlist from the
 * server and keeps the order on screen while rows are dragged. The form
 * saves it; [scope] is the form's, so loading stops when the form closes.
 */
@Stable
internal class PlaylistOrderState(
    private val graph: AppGraph,
    private val playlistId: String,
    private val scope: CoroutineScope,
) {
    /** The songs as the server had them when they last loaded. */
    var songs by mutableStateOf<Loadable<List<Song>>>(Loadable.Loading)
        private set

    /** The order on screen. */
    var rows by mutableStateOf<List<OrderRow>>(emptyList())
        private set

    private var loadJob: Job? = null

    /** Loads the playlist from the server; its order replaces the one on screen. */
    fun load() {
        loadJob?.cancel()
        songs = Loadable.Loading
        loadJob = scope.launch {
            runSuspendCatching { graph.library.freshPlaylist(playlistId) }
                .onSuccess { loaded ->
                    val entries = loaded.entry.orEmpty()
                    rows = entries.mapIndexed { index, song ->
                        OrderRow("$ROW_KEY$index:${song.id}", song)
                    }
                    songs = Loadable.Ready(entries)
                }
                .onFailure { error ->
                    songs = Loadable.Failed(
                        offline = !graph.network.online || error is ApiException.NetworkUnreachable,
                    )
                }
        }
    }

    /** The song ids in the order on screen when it differs from the loaded one, otherwise null. */
    fun changedOrder(): List<String>? {
        val loaded = songs
        if (loaded !is Loadable.Ready) return null
        val songIds = rows.map { it.song.id }
        return songIds.takeIf { it != loaded.value.map { song -> song.id } }
    }

    /** Moves the row with key [from] to where the row with key [to] is. */
    fun moveKey(from: Any, to: Any) {
        moveAt(rows.indexOfFirst { it.key == from }, rows.indexOfFirst { it.key == to })
    }

    fun moveAt(from: Int, to: Int) {
        if (from !in rows.indices || to !in rows.indices || from == to) return
        rows = rows.toMutableList().apply { add(to, removeAt(from)) }
    }

    companion object {
        const val ROW_KEY = "order-row:"
    }
}

/** Drags the rows of [order] in [listState]'s column; nothing moves while [saving]. */
@Composable
internal fun rememberPlaylistReorderState(
    order: PlaylistOrderState,
    listState: LazyListState,
    saving: Boolean,
): ReorderState {
    val graph = LocalAppGraph.current
    val haptics = LocalHapticFeedback.current
    val settings by graph.settings.state.collectAsStateWithLifecycle()
    val hapticsEnabled by rememberUpdatedState(settings.hapticFeedback)
    return rememberReorderState(
        listState = listState,
        canMove = { from, to -> !saving && from.isOrderRow() && to.isOrderRow() },
        onMove = { from, to -> order.moveKey(from, to) },
        onDrop = {
            if (hapticsEnabled) haptics.performHapticFeedback(HapticFeedbackType.GestureEnd)
        },
        onLift = {
            if (hapticsEnabled) {
                haptics.performHapticFeedback(HapticFeedbackType.GestureThresholdActivate)
            }
        },
    )
}

private fun Any.isOrderRow(): Boolean =
    (this as? String)?.startsWith(PlaylistOrderState.ROW_KEY) == true

/**
 * The songs of [order] with their drag handles, once there are two or more to
 * put in order; while they load, a loading indicator, and an error if they
 * could not load.
 */
internal fun LazyListScope.playlistOrderRows(
    order: PlaylistOrderState,
    reorder: ReorderState,
    saving: Boolean,
    moveUpLabel: String,
    moveDownLabel: String,
) {
    when (val songs = order.songs) {
        Loadable.Loading -> item(key = "order-loading", contentType = "status") {
            ListLoadingFooter()
        }
        is Loadable.Failed -> item(key = "order-failed", contentType = "status") {
            ListMessage(t(if (songs.offline) "offline.disconnected" else "toast.server.error"))
        }
        is Loadable.Ready -> {
            val rows = order.rows
            if (rows.size < 2) return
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
                    moveUpLabel = moveUpLabel,
                    moveDownLabel = moveDownLabel,
                    onMoveUp = if (canMoveUp) ({ order.moveAt(index, index - 1) }) else null,
                    onMoveDown = if (canMoveDown) ({ order.moveAt(index, index + 1) }) else null,
                )
            }
        }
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
