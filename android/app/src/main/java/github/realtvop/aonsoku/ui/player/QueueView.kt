package github.realtvop.aonsoku.ui.player

import androidx.compose.animation.core.CubicBezierEasing
import androidx.compose.animation.core.animateDpAsState
import androidx.compose.animation.core.tween
import androidx.compose.foundation.combinedClickable
import androidx.compose.foundation.gestures.animateScrollBy
import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Box
import androidx.compose.foundation.layout.BoxWithConstraints
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.PaddingValues
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.Spacer
import androidx.compose.foundation.layout.fillMaxSize
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.height
import androidx.compose.foundation.layout.heightIn
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.layout.size
import androidx.compose.foundation.layout.width
import androidx.compose.foundation.lazy.LazyColumn
import androidx.compose.foundation.lazy.LazyItemScope
import androidx.compose.foundation.lazy.LazyListState
import androidx.compose.foundation.lazy.items
import androidx.compose.foundation.lazy.itemsIndexed
import androidx.compose.material.icons.Icons
import androidx.compose.material.icons.rounded.DragHandle
import androidx.compose.material.icons.rounded.Repeat
import androidx.compose.material.icons.rounded.RepeatOne
import androidx.compose.material.icons.rounded.Shuffle
import androidx.compose.material3.ButtonDefaults
import androidx.compose.material3.Icon
import androidx.compose.material3.MaterialTheme
import androidx.compose.material3.Text
import androidx.compose.material3.TextButton
import androidx.compose.runtime.Composable
import androidx.compose.runtime.LaunchedEffect
import androidx.compose.runtime.SideEffect
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.remember
import androidx.compose.runtime.rememberCoroutineScope
import androidx.compose.runtime.rememberUpdatedState
import androidx.compose.runtime.setValue
import androidx.compose.runtime.snapshotFlow
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.draw.clip
import androidx.compose.ui.draw.alpha
import androidx.compose.ui.draw.drawBehind
import androidx.compose.ui.draw.shadow
import androidx.compose.ui.graphics.vector.ImageVector
import androidx.compose.ui.hapticfeedback.HapticFeedbackType
import androidx.compose.ui.platform.LocalDensity
import androidx.compose.ui.platform.LocalHapticFeedback
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.ui.text.style.TextOverflow
import androidx.compose.ui.unit.Dp
import androidx.compose.ui.unit.dp
import androidx.compose.ui.unit.sp
import androidx.lifecycle.compose.collectAsStateWithLifecycle
import github.realtvop.aonsoku.LocalAppGraph
import github.realtvop.aonsoku.data.image.CoverArt
import github.realtvop.aonsoku.i18n.t
import github.realtvop.aonsoku.player.PlayerState
import github.realtvop.aonsoku.player.RepeatMode
import github.realtvop.aonsoku.plugins.audio.QueueSong
import github.realtvop.aonsoku.ui.components.CachedIndicator
import github.realtvop.aonsoku.plugins.data.CompanionPreviewIds
import github.realtvop.aonsoku.ui.companion.CompanionPreviewBadge
import github.realtvop.aonsoku.ui.components.CoverImage
import github.realtvop.aonsoku.ui.components.CoverKind
import github.realtvop.aonsoku.ui.components.ReorderState
import github.realtvop.aonsoku.ui.components.moveActions
import github.realtvop.aonsoku.ui.components.queueSongCoverArt
import github.realtvop.aonsoku.ui.components.rememberReorderState
import github.realtvop.aonsoku.ui.components.rememberSongAvailable
import github.realtvop.aonsoku.ui.components.reorderHandle
import github.realtvop.aonsoku.ui.components.reorderItem
import github.realtvop.aonsoku.ui.components.songCoverArt
import github.realtvop.aonsoku.ui.components.songRowAlpha
import github.realtvop.aonsoku.ui.overlays.LocalOverlays
import github.realtvop.aonsoku.ui.overlays.Overlay
import kotlinx.coroutines.currentCoroutineContext
import kotlinx.coroutines.delay
import kotlinx.coroutines.ensureActive
import kotlinx.coroutines.launch
import kotlin.coroutines.cancellation.CancellationException
import kotlin.math.abs

// Minimum heights of the rows. They add up to the space the queue takes below
// the current song, and what is missing to a full viewport is appended, so the
// current song can always be scrolled to the top with the history above it.
private val QueueRowHeight = 64.dp
private val SectionHeaderHeight = 36.dp
private val ModeButtonsHeight = 48.dp
private val SourceLabelHeight = 20.dp
private val EmptyMessageHeight = 52.dp
private val IndicatorHeight = 32.dp
private val QueueBottomPadding = 16.dp

/** Takes the place of the current song when that is shown beside the queue. */
private val RestingRowHeight = 8.dp
private val QueueFade = 20.dp

/** Rows are inset from the screen edge and their content from the row. */
private val RowInset = PlayerRowInset
private val RowContentInset = PlayerRowContentInset

/**
 * How far a scroll between History and the current song may settle from where
 * it started and still go back there; further, it carries on to the other place.
 */
private val QueueSnapDistance = 44.dp
private const val QUEUE_SNAP_MS = 380
private val QueueSnapEasing = CubicBezierEasing(0.42f, 0f, 0.58f, 1f)

/**
 * Where a queue that settled with the current song [position] pixels below the
 * top of a [viewport] moves to, having started at [rest], as on iOS: the
 * current song at the top (0) or just below the list ([viewport]), so it is
 * never left half visible. Older history and the upcoming songs scroll freely.
 */
internal fun queueSnapTarget(position: Float, rest: Float, viewport: Float, snap: Float): Float? {
    if (position <= 0f || position >= viewport) return null
    val target = when {
        rest >= viewport - 0.75f -> if (viewport - position <= snap) viewport else 0f
        rest <= 0.75f -> if (position <= snap) 0f else viewport
        else -> if (position <= viewport - position) 0f else viewport
    }
    return target.takeIf { abs(it - position) > 0.75f }
}

/** How long a dropped order is shown while the engine has not confirmed it. */
private const val DROP_CONFIRMATION_MS = 1_500L

private const val USER_SECTION = "user:"
private const val CONTEXT_SECTION = "context:"

/** A queue row: [index] is its position in the engine's list, [key] its identity while shown. */
private data class QueueEntry(val key: String, val song: QueueSong, val index: Int)

/** Keys stay unique when a song is queued more than once. */
private fun queueEntries(section: String, songs: List<QueueSong>, offset: Int): List<QueueEntry> {
    val seen = HashMap<String, Int>()
    return songs.mapIndexed { position, song ->
        val occurrence = (seen[song.id] ?: 0) + 1
        seen[song.id] = occurrence
        QueueEntry("$section${song.id}#$occurrence", song, offset + position)
    }
}

private fun sectionOf(key: Any): String? = when {
    key !is String -> null
    key.startsWith(USER_SECTION) -> USER_SECTION
    key.startsWith(CONTEXT_SECTION) -> CONTEXT_SECTION
    else -> null
}

/**
 * Where the song with [id] is now, looking from [start] and preferring the
 * position closest to [expected]. An options sheet outlives the row it was
 * opened from, and the queue moves on in the meantime.
 */
private fun List<QueueSong>.indexNear(expected: Int, id: String, start: Int): Int? =
    indices.filter { it >= start && this[it].id == id }.minByOrNull { abs(it - expected) }

private fun List<QueueEntry>.moved(from: Any, to: Any): List<QueueEntry> {
    val source = indexOfFirst { it.key == from }
    val target = indexOfFirst { it.key == to }
    if (source < 0 || target < 0) return this
    return toMutableList().apply { add(target, removeAt(source)) }
}

/**
 * The queue tab: play history (hidden above until scrolled to), the current
 * song, the manually queued songs, and what continues from the album or
 * playlist. Rows of the last two can be reordered. With [modeButtons] shuffle
 * and repeat are in the list, for when the controls are not below it.
 * [onRelease] gets the speed at which a player pulled down by the current song
 * is let go. [songRow] shows that song, [songRowHeight] high; it is null when the
 * song is beside the queue, which then rests just below its history.
 */
@Composable
fun QueueView(
    state: PlayerState,
    onShowPlaying: () -> Unit,
    onRelease: (Float) -> Unit,
    modeButtons: Boolean,
    modifier: Modifier = Modifier,
    songRowHeight: Dp = CurrentSongRowHeight,
    songRow: (@Composable (QueueSong) -> Unit)? = { CurrentSongRow(state, it, onShowPlaying) },
) {
    val graph = LocalAppGraph.current
    val player = graph.player
    val overlays = LocalOverlays.current
    val palette = LocalPlayerPalette.current
    val scope = rememberCoroutineScope()
    val haptics = LocalHapticFeedback.current
    val motion = LocalPlayerMotion.current
    val release by rememberUpdatedState(onRelease)
    val settings by graph.settings.state.collectAsStateWithLifecycle()
    val hapticsEnabled by rememberUpdatedState(settings.hapticFeedback)

    val current = state.current
    if (current == null) {
        Box(modifier = modifier.fillMaxSize(), contentAlignment = Alignment.Center) {
            Text(
                text = t("fullscreen.emptyQueue"),
                style = MaterialTheme.typography.bodyMedium,
                color = palette.muted,
            )
        }
        return
    }

    val storedHistory by graph.playHistory.songs.collectAsStateWithLifecycle()
    // Oldest first, so the song played last sits right above the current one.
    val history = remember(storedHistory, current.id) {
        val past = if (storedHistory.firstOrNull()?.id == current.id) {
            storedHistory.drop(1)
        } else {
            storedHistory
        }
        past.asReversed()
    }

    val userOffset = if (state.isInUserQueue) 1 else 0
    val contextOffset = state.contextIndex + 1
    val userEntries = remember(state.userQueue, state.isInUserQueue) {
        queueEntries(USER_SECTION, state.upcomingUserQueue, userOffset)
    }
    val contextEntries = remember(state.contextSongs, state.contextIndex) {
        queueEntries(CONTEXT_SECTION, state.upcomingContext, contextOffset)
    }
    // While a row is dragged, and until the engine reports the new order, the
    // list shows the order the drop produces.
    var userOrder by remember { mutableStateOf<List<QueueEntry>?>(null) }
    var contextOrder by remember { mutableStateOf<List<QueueEntry>?>(null) }
    LaunchedEffect(userEntries) { userOrder = null }
    LaunchedEffect(contextEntries) { contextOrder = null }
    val userShown = userOrder ?: userEntries
    val contextShown = contextOrder ?: contextEntries

    // Index of the current song: the leading space, the history and its
    // header come first.
    val currentIndex = if (history.isEmpty()) 0 else history.size + 2
    val latestCurrentIndex by rememberUpdatedState(currentIndex)
    // Not saved: the queue always opens at the current song.
    val listState = remember { LazyListState() }

    // A lazy list follows its first row by key, but only looks for that key
    // near the old position. A history that loads, or is cleared, moves the
    // rows further than that, so the position is carried over here.
    val anchor = remember { intArrayOf(currentIndex) }
    // How far the current song sat below the top where the list last rested.
    val rest = remember { floatArrayOf(0f) }
    SideEffect {
        val previous = anchor[0]
        if (previous == currentIndex) return@SideEffect
        anchor[0] = currentIndex
        val shift = currentIndex - previous
        if (abs(shift) <= 1) return@SideEffect
        val first = listState.firstVisibleItemIndex
        if (first >= previous) {
            listState.requestScrollToItem(first + shift, listState.firstVisibleItemScrollOffset)
        } else {
            listState.requestScrollToItem(currentIndex)
            rest[0] = 0f
        }
    }

    val reorder = rememberReorderState(
        listState = listState,
        // Songs of a controlled device's queue stay where they are, as on the web.
        canMove = { from, to ->
            !state.isRemote && sectionOf(from) != null && sectionOf(from) == sectionOf(to)
        },
        onMove = { from, to ->
            when (sectionOf(from)) {
                USER_SECTION -> userOrder = userShown.moved(from, to)
                CONTEXT_SECTION -> contextOrder = contextShown.moved(from, to)
            }
        },
        onDrop = { key ->
            if (hapticsEnabled) haptics.performHapticFeedback(HapticFeedbackType.GestureEnd)
            when (sectionOf(key)) {
                USER_SECTION -> {
                    val order = userOrder
                    val position = order?.indexOfFirst { it.key == key } ?: -1
                    val entry = order?.getOrNull(position)
                    if (entry == null || entry.index == userOffset + position) {
                        userOrder = null
                    } else {
                        player.reorderUserQueue(entry.index, userOffset + position)
                        scope.launch {
                            delay(DROP_CONFIRMATION_MS)
                            if (userOrder === order) userOrder = null
                        }
                    }
                }
                CONTEXT_SECTION -> {
                    val order = contextOrder
                    val position = order?.indexOfFirst { it.key == key } ?: -1
                    val entry = order?.getOrNull(position)
                    if (entry == null || entry.index == contextOffset + position) {
                        contextOrder = null
                    } else {
                        player.reorderContext(entry.index, contextOffset + position)
                        scope.launch {
                            delay(DROP_CONFIRMATION_MS)
                            if (contextOrder === order) contextOrder = null
                        }
                    }
                }
            }
        },
        onLift = {
            if (hapticsEnabled) {
                haptics.performHapticFeedback(HapticFeedbackType.GestureThresholdActivate)
            }
        },
    )

    // A scroll that settles between History and the current song goes back to
    // where it rested when it moved no more than 44dp, and otherwise on to the
    // other resting place, as on iOS and the web.
    val snapDistance = with(LocalDensity.current) { QueueSnapDistance.toPx() }
    LaunchedEffect(listState, snapDistance) {
        snapshotFlow { listState.isScrollInProgress }.collect { scrolling ->
            if (scrolling) return@collect
            val index = latestCurrentIndex
            val info = listState.layoutInfo
            val position = info.visibleItemsInfo.firstOrNull { it.index == index }?.offset?.toFloat()
                ?: if (listState.firstVisibleItemIndex < index) Float.POSITIVE_INFINITY else Float.NEGATIVE_INFINITY
            val viewport = info.viewportSize.height.toFloat()
            val target = if (reorder.draggingKey != null || viewport <= 0f) {
                null
            } else {
                queueSnapTarget(position, rest[0], viewport, snapDistance)
            }
            if (target == null) {
                rest[0] = position
                return@collect
            }
            rest[0] = target
            if (hapticsEnabled) haptics.performHapticFeedback(HapticFeedbackType.GestureEnd)
            try {
                listState.animateScrollBy(position - target, tween(QUEUE_SNAP_MS, easing = QueueSnapEasing))
            } catch (interrupted: CancellationException) {
                // A touch took over the scroll; only stop when this effect ended.
                currentCoroutineContext().ensureActive()
            }
        }
    }
    // Playing a row makes it the current song, which is shown at the top.
    val playAndShow: (() -> Unit) -> Unit = { play ->
        play()
        scope.launch { listState.animateScrollToItem(latestCurrentIndex) }
    }
    val showMenu: (Overlay) -> Unit = { overlay ->
        if (hapticsEnabled) haptics.performHapticFeedback(HapticFeedbackType.LongPress)
        overlays.show(overlay)
    }

    val showEmpty = userShown.isEmpty() && contextShown.isEmpty()
    val repeating = songRow != null && state.repeat != RepeatMode.Off
    val shuffling = songRow != null && state.shuffle
    val sourceName = state.sourceName?.takeIf { it.isNotBlank() }
    // The rows follow each other as the tab opens.
    val contextStep = if (userShown.isEmpty()) 1 else userShown.size + 2

    BoxWithConstraints(modifier = modifier.fillMaxSize()) {
        var below = (if (songRow != null) songRowHeight else RestingRowHeight) + QueueBottomPadding
        if (modeButtons) below += ModeButtonsHeight
        if (userShown.isNotEmpty()) below += SectionHeaderHeight + QueueRowHeight * userShown.size
        if (contextShown.isNotEmpty()) {
            below += SectionHeaderHeight + QueueRowHeight * contextShown.size
            if (sourceName != null) below += SourceLabelHeight
        }
        if (showEmpty) below += EmptyMessageHeight
        if (repeating) below += IndicatorHeight
        if (shuffling) below += IndicatorHeight
        val tail = (maxHeight - below).coerceAtLeast(0.dp)
        // Above a short history, enough space for the current song to rest
        // just below the list while History is shown.
        val lead = (maxHeight - SectionHeaderHeight - QueueRowHeight * history.size).coerceAtLeast(0.dp)

        LazyColumn(
            state = listState,
            modifier = Modifier.fillMaxSize().fadingEdges(QueueFade, top = false),
            contentPadding = PaddingValues(bottom = QueueBottomPadding),
        ) {
            if (history.isNotEmpty()) {
                item(key = "lead", contentType = "lead") { Spacer(Modifier.height(lead)) }
                item(key = "history-header", contentType = "header") {
                    QueueSectionHeader(
                        title = t("fullscreen.queueHistory"),
                        onClear = graph.playHistory::clear,
                    )
                }
                itemsIndexed(
                    items = history,
                    key = { index, song -> "history:$index:${song.id}" },
                    contentType = { _, _ -> "row" },
                ) { _, song ->
                    QueueRow(
                        title = song.title,
                        artist = song.artistLabel,
                        art = songCoverArt(song),
                        onClick = { playAndShow { player.playFromHistory(song) } },
                        onLongClick = { showMenu(Overlay.SongMenu(song)) },
                        songId = song.id,
                        modifier = Modifier.tabBody(),
                    )
                }
            }

            item(key = "current", contentType = "current") {
                if (songRow == null) {
                    Spacer(Modifier.height(RestingRowHeight))
                    return@item
                }
                Box(
                    // Resting at the top it takes the player down with it, as on iOS.
                    modifier = Modifier.pullsPlayer(
                        motion = motion,
                        canPull = {
                            listState.firstVisibleItemIndex == latestCurrentIndex &&
                                listState.firstVisibleItemScrollOffset == 0
                        },
                        onRelease = { release(it) },
                    ),
                ) { songRow(current) }
            }
            if (modeButtons) item(key = "modes", contentType = "modes") { QueueModeButtons(state) }

            if (userShown.isNotEmpty()) {
                item(key = "user-header", contentType = "header") {
                    QueueSectionHeader(
                        title = t("fullscreen.queue"),
                        onClear = player::clearUserQueue,
                        step = 1,
                    )
                }
                items(userShown, key = { it.key }, contentType = { "row" }) { entry ->
                    ReorderableQueueRow(
                        entry = entry,
                        step = 2 + entry.index - userOffset,
                        reorder = reorder,
                        movable = !state.isRemote,
                        onMoveUp = if (state.isRemote || entry.index <= userOffset) {
                            null
                        } else {
                            { player.reorderUserQueue(entry.index, entry.index - 1) }
                        },
                        onMoveDown = if (state.isRemote || entry.index >= userOffset + userEntries.lastIndex) {
                            null
                        } else {
                            { player.reorderUserQueue(entry.index, entry.index + 1) }
                        },
                        onClick = { playAndShow { player.playFromUserQueue(entry.index) } },
                        onLongClick = {
                            showMenu(
                                Overlay.SongMenu(
                                    song = player.songFor(entry.song),
                                    queueRemove = if (state.isRemote) null else ({
                                        val now = player.state.value
                                        now.userQueue
                                            .indexNear(
                                                expected = entry.index,
                                                id = entry.song.id,
                                                start = if (now.isInUserQueue) 1 else 0,
                                            )
                                            ?.let(player::removeFromUserQueue)
                                    }),
                                ),
                            )
                        },
                    )
                }
            }

            if (contextShown.isNotEmpty()) {
                item(key = "context-header", contentType = "context-header") {
                    Column(modifier = Modifier.tabBody(contextStep)) {
                        QueueSectionHeader(title = t("fullscreen.queueContinue"), step = null)
                        if (sourceName != null) {
                            Text(
                                text = t("fullscreen.queueFromSource", "source" to sourceName),
                                style = MaterialTheme.typography.labelMedium,
                                color = palette.faint,
                                maxLines = 1,
                                overflow = TextOverflow.Ellipsis,
                                modifier = Modifier
                                    .heightIn(min = SourceLabelHeight)
                                    .padding(horizontal = RowInset + RowContentInset),
                            )
                        }
                    }
                }
                items(contextShown, key = { it.key }, contentType = { "row" }) { entry ->
                    ReorderableQueueRow(
                        entry = entry,
                        step = contextStep + 1 + entry.index - contextOffset,
                        reorder = reorder,
                        movable = !state.isRemote,
                        onMoveUp = if (state.isRemote || entry.index <= contextOffset) {
                            null
                        } else {
                            { player.reorderContext(entry.index, entry.index - 1) }
                        },
                        onMoveDown = if (state.isRemote || entry.index >= contextOffset + contextEntries.lastIndex) {
                            null
                        } else {
                            { player.reorderContext(entry.index, entry.index + 1) }
                        },
                        onClick = { playAndShow { player.playFromContext(entry.index) } },
                        onLongClick = {
                            showMenu(
                                Overlay.SongMenu(
                                    song = player.songFor(entry.song),
                                    queueRemove = if (state.isRemote) null else ({
                                        val now = player.state.value
                                        now.contextSongs
                                            .indexNear(
                                                expected = entry.index,
                                                id = entry.song.id,
                                                start = now.contextIndex + 1,
                                            )
                                            ?.let(player::removeFromContext)
                                    }),
                                ),
                            )
                        },
                    )
                }
            }

            if (showEmpty) {
                item(key = "empty", contentType = "empty") {
                    Box(
                        modifier = Modifier
                            .tabBody(1)
                            .fillMaxWidth()
                            .heightIn(min = EmptyMessageHeight),
                        contentAlignment = Alignment.Center,
                    ) {
                        Text(
                            text = t("fullscreen.emptyQueue"),
                            style = MaterialTheme.typography.labelMedium,
                            color = palette.faint,
                        )
                    }
                }
            }
            if (repeating) {
                item(key = "repeating", contentType = "indicator") {
                    QueueIndicator(
                        icon = if (state.repeat == RepeatMode.One) {
                            Icons.Rounded.RepeatOne
                        } else {
                            Icons.Rounded.Repeat
                        },
                        label = t("fullscreen.queueRepeating"),
                    )
                }
            }
            if (shuffling) {
                item(key = "shuffling", contentType = "indicator") {
                    QueueIndicator(
                        icon = Icons.Rounded.Shuffle,
                        label = t("fullscreen.queueShuffling"),
                    )
                }
            }
            item(key = "tail", contentType = "tail") { Spacer(Modifier.height(tail)) }
        }
    }
}

@Composable
private fun LazyItemScope.ReorderableQueueRow(
    entry: QueueEntry,
    /** Its place among the rows that follow each other as the tab opens. */
    step: Int,
    reorder: ReorderState,
    onClick: () -> Unit,
    onLongClick: () -> Unit,
    movable: Boolean = true,
    onMoveUp: (() -> Unit)? = null,
    onMoveDown: (() -> Unit)? = null,
) {
    QueueRow(
        title = entry.song.title,
        artist = entry.song.artist,
        art = queueSongCoverArt(entry.song),
        onClick = onClick,
        onLongClick = onLongClick,
        songId = entry.song.id,
        modifier = Modifier
            .tabBody(step)
            .reorderItem(this, reorder, entry.key)
            .moveActions(t("generic.moveUp"), t("generic.moveDown"), onMoveUp, onMoveDown),
        lifted = reorder.isLifted(entry.key),
        handle = if (!movable) null else ({
            Box(
                modifier = Modifier
                    .size(width = 48.dp, height = QueueRowHeight)
                    .reorderHandle(reorder, entry.key),
                contentAlignment = Alignment.Center,
            ) {
                Icon(
                    Icons.Rounded.DragHandle,
                    contentDescription = null,
                    tint = LocalPlayerPalette.current.content.copy(alpha = 0.35f),
                    modifier = Modifier.size(22.dp),
                )
            }
        }),
    )
}

/**
 * Artwork, title, and artist of a queued song; tap plays it, long press opens
 * its options. A [lifted] row is opaque and raised above the rows it passes.
 */
@Composable
private fun QueueRow(
    title: String,
    artist: String,
    art: CoverArt,
    onClick: () -> Unit,
    onLongClick: () -> Unit,
    songId: String,
    modifier: Modifier = Modifier,
    lifted: Boolean = false,
    handle: (@Composable () -> Unit)? = null,
) {
    val palette = LocalPlayerPalette.current
    val backdrop = LocalPlayerBackdrop.current
    val elevation by animateDpAsState(if (lifted) 8.dp else 0.dp, label = "queueRowElevation")
    val player = LocalAppGraph.current.player
    val available = rememberSongAvailable(songId)
    Row(
        modifier = modifier
            .fillMaxWidth()
            .padding(horizontal = RowInset)
            .shadow(elevation, MaterialTheme.shapes.medium, clip = true)
            .drawBehind {
                if (lifted) {
                    drawRect(backdrop.value)
                    drawRect(palette.container)
                }
            }
            .combinedClickable(
                onClick = { if (!player.refuseUnavailable(songId)) onClick() },
                onLongClick = onLongClick,
            )
            .alpha(songRowAlpha(available))
            .heightIn(min = QueueRowHeight)
            .padding(
                start = RowContentInset,
                end = if (handle == null) RowContentInset else 0.dp,
            ),
        verticalAlignment = Alignment.CenterVertically,
    ) {
        Box(modifier = Modifier.size(40.dp)) {
            CoverImage(
                art = art,
                modifier = Modifier.fillMaxSize(),
                kind = CoverKind.Song,
                shape = MaterialTheme.shapes.extraSmall,
            )
            if (CompanionPreviewIds.isPreviewId(songId)) CompanionPreviewBadge(songId, Modifier.matchParentSize())
        }
        Spacer(Modifier.width(12.dp))
        Column(modifier = Modifier.weight(1f)) {
            Text(
                text = title,
                style = MaterialTheme.typography.bodyMedium,
                fontWeight = FontWeight.SemiBold,
                maxLines = 1,
                overflow = TextOverflow.Ellipsis,
            )
            if (artist.isNotEmpty()) {
                Text(
                    text = artist,
                    style = MaterialTheme.typography.bodySmall,
                    color = palette.muted,
                    maxLines = 1,
                    overflow = TextOverflow.Ellipsis,
                )
            }
        }
        CachedIndicator(
            songId = songId,
            modifier = Modifier.padding(start = 8.dp),
            tint = palette.muted,
        )
        handle?.invoke()
    }
}

/** Shuffle and repeat as labeled buttons that say what a tap does. */
@Composable
private fun QueueModeButtons(state: PlayerState) {
    val player = LocalAppGraph.current.player
    Row(
        modifier = Modifier
            .tabBody()
            .fillMaxWidth()
            .heightIn(min = ModeButtonsHeight),
        horizontalArrangement = Arrangement.spacedBy(8.dp, Alignment.CenterHorizontally),
        verticalAlignment = Alignment.CenterVertically,
    ) {
        PlayerPill(
            icon = Icons.Rounded.Shuffle,
            label = t(shuffleActionKey(state.shuffle)),
            active = state.shuffle,
            enabled = !state.isPlayingOneSong && state.hasNext,
            onClick = player::toggleShuffle,
        )
        PlayerPill(
            icon = if (state.repeat == RepeatMode.One) {
                Icons.Rounded.RepeatOne
            } else {
                Icons.Rounded.Repeat
            },
            label = t(repeatActionKey(state.repeat)),
            active = state.repeat != RepeatMode.Off,
            onClick = player::cycleRepeat,
        )
    }
}

@Composable
private fun QueueSectionHeader(
    title: String,
    onClear: (() -> Unit)? = null,
    /** As a row's; null inside something that moves already. */
    step: Int? = 0,
) {
    val palette = LocalPlayerPalette.current
    Row(
        modifier = (if (step != null) Modifier.tabBody(step) else Modifier)
            .fillMaxWidth()
            .heightIn(min = SectionHeaderHeight)
            .padding(start = RowInset + RowContentInset, end = RowInset),
        verticalAlignment = Alignment.CenterVertically,
    ) {
        Text(
            text = title.uppercase(),
            style = MaterialTheme.typography.labelMedium,
            fontWeight = FontWeight.SemiBold,
            letterSpacing = 0.8.sp,
            color = palette.muted,
            maxLines = 1,
            overflow = TextOverflow.Ellipsis,
            modifier = Modifier.weight(1f),
        )
        if (onClear != null) {
            TextButton(
                onClick = onClear,
                modifier = Modifier.height(SectionHeaderHeight),
                colors = ButtonDefaults.textButtonColors(contentColor = palette.faint),
                contentPadding = PaddingValues(horizontal = RowContentInset),
            ) {
                Text(text = t("generic.clear"), style = MaterialTheme.typography.labelMedium)
            }
        }
    }
}

/** Note below the queue saying that it repeats or is shuffled. */
@Composable
private fun QueueIndicator(icon: ImageVector, label: String) {
    val tint = LocalPlayerPalette.current.content.copy(alpha = 0.3f)
    Row(
        modifier = Modifier
            .tabBody()
            .fillMaxWidth()
            .heightIn(min = IndicatorHeight),
        horizontalArrangement = Arrangement.spacedBy(8.dp, Alignment.CenterHorizontally),
        verticalAlignment = Alignment.CenterVertically,
    ) {
        Icon(icon, contentDescription = null, tint = tint, modifier = Modifier.size(14.dp))
        Text(
            text = label.uppercase(),
            style = MaterialTheme.typography.labelSmall,
            fontWeight = FontWeight.Medium,
            letterSpacing = 1.6.sp,
            color = tint,
        )
    }
}
