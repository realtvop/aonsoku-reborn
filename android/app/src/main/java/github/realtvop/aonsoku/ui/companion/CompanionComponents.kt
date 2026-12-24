package github.realtvop.aonsoku.ui.companion

import android.net.Uri
import androidx.compose.foundation.background
import androidx.compose.foundation.border
import androidx.compose.foundation.combinedClickable
import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Box
import androidx.compose.foundation.layout.BoxWithConstraints
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.PaddingValues
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.Spacer
import androidx.compose.foundation.layout.defaultMinSize
import androidx.compose.foundation.layout.fillMaxSize
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.layout.size
import androidx.compose.foundation.layout.width
import androidx.compose.foundation.layout.widthIn
import androidx.compose.foundation.lazy.LazyListScope
import androidx.compose.foundation.lazy.LazyRow
import androidx.compose.foundation.lazy.itemsIndexed
import androidx.compose.foundation.shape.CircleShape
import androidx.compose.material.icons.Icons
import androidx.compose.material.icons.rounded.CheckCircle
import androidx.compose.material.icons.rounded.CloudOff
import androidx.compose.material.icons.rounded.ErrorOutline
import androidx.compose.material.icons.rounded.Explore
import androidx.compose.material.icons.rounded.MoreVert
import androidx.compose.material.icons.rounded.Pause
import androidx.compose.material.icons.rounded.PlayArrow
import androidx.compose.material.icons.rounded.WarningAmber
import androidx.compose.material3.Button
import androidx.compose.material3.FilledTonalIconButton
import androidx.compose.material3.HorizontalDivider
import androidx.compose.material3.Icon
import androidx.compose.material3.IconButton
import androidx.compose.material3.LoadingIndicator
import androidx.compose.material3.LocalContentColor
import androidx.compose.material3.MaterialTheme
import androidx.compose.material3.OutlinedButton
import androidx.compose.material3.Text
import androidx.compose.runtime.Composable
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.remember
import androidx.compose.runtime.setValue
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.draw.clip
import androidx.compose.ui.draw.shadow
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.hapticfeedback.HapticFeedbackType
import androidx.compose.ui.layout.ContentScale
import androidx.compose.ui.platform.LocalConfiguration
import androidx.compose.ui.platform.LocalHapticFeedback
import androidx.compose.ui.semantics.contentDescription
import androidx.compose.ui.semantics.semantics
import androidx.compose.ui.text.style.TextAlign
import androidx.compose.ui.text.style.TextOverflow
import androidx.compose.ui.unit.dp
import androidx.lifecycle.compose.collectAsStateWithLifecycle
import coil3.compose.AsyncImage
import github.realtvop.aonsoku.LocalAppGraph
import github.realtvop.aonsoku.data.companion.CompanionAddItem
import github.realtvop.aonsoku.data.companion.CompanionFailure
import github.realtvop.aonsoku.data.companion.CompanionLoad
import github.realtvop.aonsoku.data.companion.CompanionPageRef
import github.realtvop.aonsoku.data.companion.CompanionPreviewList
import github.realtvop.aonsoku.data.companion.CompanionState
import github.realtvop.aonsoku.data.companion.CompanionStatus
import github.realtvop.aonsoku.data.companion.coverArt
import github.realtvop.aonsoku.data.companion.wireName
import github.realtvop.aonsoku.data.image.CoverArt
import github.realtvop.aonsoku.data.model.Song
import github.realtvop.aonsoku.data.runSuspendCatching
import github.realtvop.aonsoku.i18n.LocalStrings
import github.realtvop.aonsoku.i18n.t
import github.realtvop.aonsoku.player.SongPlayback
import github.realtvop.aonsoku.plugins.data.CompanionPreviewIds
import github.realtvop.aonsoku.sdk.generated.CompanionDiscoveryResult
import github.realtvop.aonsoku.sdk.generated.CompanionItemType
import github.realtvop.aonsoku.sdk.generated.CompanionSection
import github.realtvop.aonsoku.sdk.generated.CompanionSectionLayout
import github.realtvop.aonsoku.sdk.generated.CompanionSectionMore
import github.realtvop.aonsoku.theme.StatusColors
import github.realtvop.aonsoku.ui.components.CoverImage
import github.realtvop.aonsoku.ui.components.CoverKind
import github.realtvop.aonsoku.ui.components.EmptyState
import github.realtvop.aonsoku.ui.components.MediaCard
import github.realtvop.aonsoku.ui.components.NowPlayingBars
import github.realtvop.aonsoku.ui.components.PageLoading
import github.realtvop.aonsoku.ui.components.PreviewCardWidth
import github.realtvop.aonsoku.ui.components.SectionHeader
import github.realtvop.aonsoku.ui.components.formatClock
import github.realtvop.aonsoku.ui.navigation.CompanionFeedRoute
import github.realtvop.aonsoku.ui.navigation.CompanionItemRoute
import github.realtvop.aonsoku.ui.navigation.LocalNavigator
import github.realtvop.aonsoku.ui.navigation.SettingsRoute
import github.realtvop.aonsoku.ui.overlays.LocalOverlays
import github.realtvop.aonsoku.ui.overlays.Overlay
import github.realtvop.aonsoku.ui.shell.LocalFloatingBarsPadding
import kotlinx.coroutines.CancellationException
import kotlinx.coroutines.currentCoroutineContext
import kotlinx.coroutines.ensureActive
import kotlinx.coroutines.flow.distinctUntilChanged
import kotlinx.coroutines.flow.map
import kotlinx.coroutines.launch
import kotlin.math.roundToInt

/** The Discover tab's icon, also on the cover of a preview whose source has none. */
val CompanionIcon = Icons.Rounded.Explore

/** The settings page of the Companion Server (`SettingsRoute.page`). */
const val COMPANION_SETTINGS_PAGE = "companion"

fun CompanionPageRef.route(): CompanionItemRoute = CompanionItemRoute(provider, kind.wireName, externalId)

fun CompanionSectionMore.route(): CompanionFeedRoute = CompanionFeedRoute(provider, feed, cursor)

/** A result's identity; results can repeat across sections, so lazy keys add their index. */
val CompanionDiscoveryResult.rowId: String get() = "$provider:$externalId"

val CompanionSection.rowId: String get() = "$provider:${feed.orEmpty()}:$id"

val CompanionDiscoveryResult.coverKind: CoverKind
    get() = when (type) {
        CompanionItemType.Track -> CoverKind.Song
        CompanionItemType.Album -> CoverKind.Album
        CompanionItemType.Artist -> CoverKind.Artist
        CompanionItemType.Playlist -> CoverKind.Playlist
        CompanionItemType.Station -> CoverKind.Station
    }

/** "Artist · Album", or the result's link when it names neither. */
val CompanionDiscoveryResult.subtitle: String?
    get() = listOfNotNull(artist, album).filter { it.isNotBlank() }.joinToString(" · ").ifEmpty { sourceUrl }

/** An http(s) link to the result at its source, for its menu. */
internal val CompanionDiscoveryResult.sourceLink: Uri?
    get() = sourceUrl?.let(Uri::parse)?.takeIf { it.scheme == "http" || it.scheme == "https" }

/** The queue's name for a page's previews; Discover's own when the page has none. */
internal fun CompanionPreviewList.titled(fallback: String): CompanionPreviewList =
    if (title.isNullOrBlank()) copy(title = fallback) else this

/** Settled: loaded, or failed with no load under way. */
internal val CompanionLoad<*>.isSettled: Boolean get() = value != null || (failure != null && !isLoading)

/**
 * Runs a Companion call for a page: its result, or null when the answer was
 * dropped because the connection changed meanwhile. A cancelled caller stops
 * as usual.
 */
internal suspend fun <T> companionResult(block: suspend () -> T): Result<T>? = try {
    runSuspendCatching { block() }
} catch (dropped: CancellationException) {
    currentCoroutineContext().ensureActive()
    null
}

/** Grid columns for a page as wide as the window, tiles as wide as on the library's grids. */
@Composable
internal fun rememberCompanionGridColumns(): Int {
    val width = LocalConfiguration.current.screenWidthDp.dp
    return ((width - GridEdge * 2 + TileSpacing) / (GridTileMinWidth + TileSpacing)).toInt().coerceAtLeast(2)
}

/** How the main player has [songId]. */
@Composable
fun rememberSongPlayback(songId: String): SongPlayback {
    val player = LocalAppGraph.current.player
    val flow = remember(player, songId) {
        player.state.map { it.playbackOf(songId) }.distinctUntilChanged()
    }
    val playback by flow.collectAsStateWithLifecycle(player.state.value.playbackOf(songId))
    return playback
}

/**
 * Plays a preview in the main player, its page's [list] as the queue from
 * it; on the song already current it pauses or resumes. It shows the main
 * player's state: Pause while the song plays, a spinner while it waits for
 * audio. [tonal] puts it on a filled circle, for a tile's cover.
 */
@Composable
fun CompanionPreviewButton(
    song: Song,
    list: CompanionPreviewList,
    modifier: Modifier = Modifier,
    tonal: Boolean = false,
) {
    val player = LocalAppGraph.current.player
    val playback = rememberSongPlayback(song.id)
    val label = t(if (playback.isActive) "player.tooltips.pause" else "player.tooltips.play")
    val onClick = { player.playCompanionPreviews(list, song.id) }
    val described = modifier.semantics { contentDescription = label }
    val content = @Composable {
        if (playback == SongPlayback.Buffering) {
            LoadingIndicator(modifier = Modifier.size(22.dp), color = LocalContentColor.current)
        } else {
            Icon(
                imageVector = if (playback.isActive) Icons.Rounded.Pause else Icons.Rounded.PlayArrow,
                contentDescription = null,
                modifier = Modifier.size(22.dp),
            )
        }
    }
    if (tonal) {
        FilledTonalIconButton(onClick = onClick, modifier = described.size(TileButtonSize), content = content)
    } else {
        IconButton(onClick = onClick, modifier = described, content = content)
    }
}

/**
 * Marks a Companion preview's cover in the player: the icon of the source
 * [songId] comes from in a circle at the bottom-right corner, a fifth of the
 * cover's width (between 14 and 36 dp), clear of its rounded corner. The
 * Discover icon stands in while it loads, and for a song without a source or
 * a source without an icon. Place it over the cover with the cover's size.
 */
@Composable
fun CompanionPreviewBadge(songId: String, modifier: Modifier = Modifier) =
    CompanionSourceBadge(remember(songId) { CompanionPreviewIds.provider(songId) }, modifier)

/** The same mark for anything of the source [provider], on its pages, tiles and rows. */
@Composable
fun CompanionSourceBadge(provider: String?, modifier: Modifier = Modifier) {
    val companion = LocalAppGraph.current.companion
    val capabilities by companion.capabilities.collectAsStateWithLifecycle()
    val label = if (provider == null) {
        t("companion.preview.label")
    } else {
        val name = capabilities?.providers?.firstOrNull { it.id == provider }?.rpcName ?: provider
        t("companion.preview.from", "name" to name)
    }
    var loaded by remember(provider) { mutableStateOf(false) }
    BoxWithConstraints(modifier = modifier, contentAlignment = Alignment.BottomEnd) {
        val side = minOf(maxWidth, maxHeight)
        val diameter = (side / 5).coerceIn(14.dp, 36.dp)
        val inset = (side * 0.04f).coerceIn(2.dp, 10.dp)
        Box(
            modifier = Modifier
                .padding(inset)
                .size(diameter)
                .shadow(diameter * 0.12f, CircleShape)
                .background(if (loaded) Color.White else MaterialTheme.colorScheme.primary, CircleShape)
                .semantics { contentDescription = label },
            contentAlignment = Alignment.Center,
        ) {
            if (!loaded) {
                Icon(
                    imageVector = CompanionIcon,
                    contentDescription = null,
                    tint = MaterialTheme.colorScheme.onPrimary,
                    modifier = Modifier.size(diameter * 0.6f),
                )
            }
            if (provider != null) {
                AsyncImage(
                    model = remember(provider) { CoverArt(CompanionPreviewIds.providerIconId(provider)) },
                    contentDescription = null,
                    contentScale = ContentScale.Crop,
                    modifier = Modifier
                        .fillMaxSize()
                        .clip(CircleShape)
                        .then(
                            if (loaded) Modifier.border(1.dp, Color.White.copy(alpha = 0.7f), CircleShape) else Modifier,
                        ),
                    onSuccess = { loaded = true },
                    onError = { loaded = false },
                )
            }
        }
    }
}

/** What tapping and holding a result do. */
private class ResultActions(val open: () -> Unit, val menu: (() -> Unit)?)

/**
 * A tap opens the result's page when its provider has one, otherwise plays
 * its preview; holding it opens its menu (artist page, link) when there is
 * something in it.
 */
@Composable
private fun rememberResultActions(
    result: CompanionDiscoveryResult,
    companion: CompanionState,
    previews: CompanionPreviewList,
): ResultActions {
    val navigator = LocalNavigator.current
    val overlays = LocalOverlays.current
    val graph = LocalAppGraph.current
    val notPlayable = t("companion.explore.notPlayable")
    val page = companion.pageOf(result)
    val library by graph.companionLibrary.state.collectAsStateWithLifecycle()
    val song = library.song(result)
    val hasMenu = companion.artistPageOf(result) != null || result.sourceLink != null ||
        song != null || CompanionAddItem.of(result) != null
    return ResultActions(
        open = {
            when {
                page != null -> navigator.open(page.route())
                song != null -> graph.player.playCompanionPreviews(previews, song.id)
                result.type == CompanionItemType.Track -> graph.toaster.info(notPlayable)
            }
        },
        menu = if (hasMenu) {
            { overlays.show(Overlay.CompanionResultMenu(result, listOfNotNull(song))) }
        } else {
            null
        },
    )
}

/** What plays for [result]: the library's copy or its preview; null when it cannot play. */
@Composable
private fun rememberResultSong(result: CompanionDiscoveryResult): Song? {
    val library by LocalAppGraph.current.companionLibrary.state.collectAsStateWithLifecycle()
    return library.song(result)
}

/**
 * A result as a row, laid out like `SongRow`: an optional chart position,
 * its art, title, then artist and album, provider, quality,
 * length and whether the library has it, and its menu. A tap opens its page
 * or plays its preview; the preview playing is marked as `SongRow` marks it.
 */
@Composable
fun CompanionResultRow(
    result: CompanionDiscoveryResult,
    companion: CompanionState,
    previews: CompanionPreviewList,
    modifier: Modifier = Modifier,
    leading: String? = null,
    showsProvider: Boolean = true,
) {
    val actions = rememberResultActions(result, companion, previews)
    val haptics = LocalHapticFeedback.current
    val library by LocalAppGraph.current.companionLibrary.state.collectAsStateWithLifecycle()
    val song = library.song(result)
    val addItem = CompanionAddItem.of(result)
    val playback = if (song != null) rememberSongPlayback(song.id) else SongPlayback.Idle
    val isCurrent = playback != SongPlayback.Idle
    val subtitle = listOfNotNull(
        result.subtitle,
        companion.providerName(result.provider).takeIf { showsProvider },
        result.qualityHint?.takeIf { it.isNotBlank() },
        result.durationSec?.takeIf { it > 0 }?.let { formatClock(it.roundToInt()) },
    ).filter { it.isNotBlank() }.joinToString(" · ")
    Row(
        modifier = modifier
            .fillMaxWidth()
            .combinedClickable(
                onClick = actions.open,
                onLongClick = actions.menu?.let { menu ->
                    {
                        haptics.performHapticFeedback(HapticFeedbackType.LongPress)
                        menu()
                    }
                },
            )
            .defaultMinSize(minHeight = 60.dp)
            .padding(start = 16.dp, end = if (actions.menu != null) 4.dp else 16.dp),
        verticalAlignment = Alignment.CenterVertically,
    ) {
        if (leading != null) {
            Box(modifier = Modifier.widthIn(min = 28.dp), contentAlignment = Alignment.Center) {
                Text(
                    text = leading,
                    style = MaterialTheme.typography.labelLarge.copy(fontFeatureSettings = "tnum"),
                    color = MaterialTheme.colorScheme.onSurfaceVariant,
                    textAlign = TextAlign.Center,
                )
            }
            Spacer(Modifier.width(12.dp))
        }
        val shape = if (result.type == CompanionItemType.Artist) CircleShape else MaterialTheme.shapes.small
        Box(modifier = Modifier.size(48.dp)) {
            CoverImage(
                art = result.coverArt,
                modifier = Modifier.size(48.dp),
                kind = result.coverKind,
                shape = shape,
            )
            if (isCurrent) {
                Box(
                    modifier = Modifier
                        .size(48.dp)
                        .clip(shape)
                        .background(Color.Black.copy(alpha = 0.55f)),
                    contentAlignment = Alignment.Center,
                ) {
                    PlaybackMark(playback, color = Color.White, modifier = Modifier.size(18.dp))
                }
            }
            CompanionSourceBadge(result.provider, Modifier.matchParentSize())
        }
        Spacer(Modifier.width(12.dp))
        Column(modifier = Modifier.weight(1f).padding(vertical = 8.dp)) {
            Text(
                text = result.title,
                style = MaterialTheme.typography.bodyLarge,
                color = if (isCurrent) MaterialTheme.colorScheme.primary else MaterialTheme.colorScheme.onSurface,
                maxLines = 1,
                overflow = TextOverflow.Ellipsis,
            )
            if (subtitle.isNotEmpty() || result.inLibrary) {
                Row(verticalAlignment = Alignment.CenterVertically) {
                    if (subtitle.isNotEmpty()) {
                        Text(
                            text = subtitle,
                            style = MaterialTheme.typography.bodySmall,
                            color = MaterialTheme.colorScheme.onSurfaceVariant,
                            maxLines = 1,
                            overflow = TextOverflow.Ellipsis,
                            modifier = Modifier.weight(1f, fill = false),
                        )
                    }
                    if (result.inLibrary) {
                        Text(
                            text = if (subtitle.isNotEmpty()) {
                                " · ${t("companion.discover.inLibrary")}"
                            } else {
                                t("companion.discover.inLibrary")
                            },
                            style = MaterialTheme.typography.bodySmall,
                            color = StatusColors.Done,
                            maxLines = 1,
                        )
                    }
                }
            }
        }
        if (addItem != null) CompanionAddButton(addItem)
        actions.menu?.let { menu ->
            IconButton(onClick = menu) {
                Icon(
                    Icons.Rounded.MoreVert,
                    contentDescription = t("playlist.buttons.options", "name" to result.title),
                    tint = MaterialTheme.colorScheme.onSurfaceVariant,
                    modifier = Modifier.size(20.dp),
                )
            }
        }
    }
}

/** The current song's mark, as `SongRow` draws it: bars, or a spinner while it buffers. */
@Composable
private fun PlaybackMark(playback: SongPlayback, color: Color, modifier: Modifier = Modifier) {
    if (playback == SongPlayback.Buffering) {
        LoadingIndicator(modifier = modifier, color = color)
    } else {
        NowPlayingBars(animate = playback == SongPlayback.Playing, color = color, modifier = modifier)
    }
}

/**
 * A result as a tile in shelves and grids (artists round and centered): a
 * tap opens it or plays it, the button on its cover plays its preview.
 */
@Composable
fun CompanionTile(
    result: CompanionDiscoveryResult,
    companion: CompanionState,
    previews: CompanionPreviewList,
    modifier: Modifier = Modifier,
) {
    val actions = rememberResultActions(result, companion, previews)
    val song = rememberResultSong(result)
    val isArtist = result.type == CompanionItemType.Artist
    val subtitle = if (isArtist) {
        null
    } else {
        listOfNotNull(result.artist, result.releaseDate?.take(4))
            .filter { it.isNotBlank() }
            .joinToString(" · ")
    }
    BoxWithConstraints(modifier = modifier) {
        MediaCard(
            art = result.coverArt,
            title = result.title,
            subtitle = subtitle,
            onClick = actions.open,
            modifier = Modifier.fillMaxWidth(),
            kind = result.coverKind,
            centered = isArtist,
            onLongClick = actions.menu,
            mark = if (result.inLibrary && !isArtist) {
                {
                    Icon(
                        Icons.Rounded.CheckCircle,
                        contentDescription = t("companion.discover.inLibrary"),
                        tint = StatusColors.Done,
                        modifier = Modifier.size(14.dp),
                    )
                }
            } else {
                null
            },
        )
        // The cover is as wide as the tile.
        CompanionSourceBadge(result.provider, Modifier.size(maxWidth))
        if (song != null) {
            // Across from the source's icon.
            CompanionPreviewButton(
                song = song,
                list = previews,
                tonal = true,
                modifier = Modifier
                    .align(Alignment.TopStart)
                    .padding(start = TileButtonInset, top = (maxWidth - TileButtonSize - TileButtonInset).coerceAtLeast(0.dp)),
            )
        }
    }
}

/**
 * A section of Explore, See all or a provider page as items of a lazy list:
 * its title and See all, then a sideways shelf, a grid of tiles, or one row
 * per item (a chart numbered). [previews] is what its songs play as the
 * queue.
 */
fun LazyListScope.companionSection(
    section: CompanionSection,
    key: String,
    companion: CompanionState,
    previews: CompanionPreviewList,
    columns: Int,
    showsHeader: Boolean = true,
    showsMore: Boolean = true,
) {
    if (showsHeader) {
        item(key = "$key-header", contentType = "companion-header") {
            val navigator = LocalNavigator.current
            val more = section.more?.takeIf { showsMore }
            SectionHeader(
                title = section.title,
                subtitle = section.subtitle,
                moreLabel = more?.let { t("companion.explore.seeAll") },
                onMore = more?.let { { navigator.open(it.route()) } },
            )
        }
    }
    when (section.layout) {
        CompanionSectionLayout.Shelf -> item(key = "$key-shelf", contentType = "companion-shelf") {
            LazyRow(
                contentPadding = PaddingValues(horizontal = 20.dp),
                horizontalArrangement = Arrangement.spacedBy(12.dp),
            ) {
                itemsIndexed(section.items, key = { index, result -> "$index-${result.rowId}" }) { _, result ->
                    CompanionTile(
                        result = result,
                        companion = companion,
                        previews = previews,
                        modifier = Modifier.width(
                            if (result.type == CompanionItemType.Artist) ArtistTileWidth else PreviewCardWidth,
                        ),
                    )
                }
            }
        }
        CompanionSectionLayout.Grid -> itemsIndexed(
            items = section.items.chunked(columns),
            key = { index, _ -> "$key-row-$index" },
            contentType = { _, _ -> "companion-grid-row" },
        ) { _, row ->
            Row(
                modifier = Modifier
                    .fillMaxWidth()
                    .padding(horizontal = GridEdge)
                    .padding(bottom = TileSpacing),
                horizontalArrangement = Arrangement.spacedBy(TileSpacing),
            ) {
                row.forEach { result ->
                    CompanionTile(result, companion, previews, Modifier.weight(1f))
                }
                repeat(columns - row.size) { Spacer(Modifier.weight(1f)) }
            }
        }
        CompanionSectionLayout.List, CompanionSectionLayout.Chart -> itemsIndexed(
            items = section.items,
            key = { index, result -> "$key-$index-${result.rowId}" },
            contentType = { _, _ -> "companion-row" },
        ) { index, result ->
            CompanionResultRow(
                result = result,
                companion = companion,
                previews = previews,
                leading = "${index + 1}".takeIf { section.layout == CompanionSectionLayout.Chart },
                showsProvider = false,
            )
        }
    }
}

/** The provider whose sections follow on Discover's landing: its icon and name over a line. */
@Composable
internal fun CompanionProviderHeading(provider: String, name: String) {
    Column(modifier = Modifier.fillMaxWidth().padding(horizontal = 20.dp).padding(top = 20.dp)) {
        Row(
            modifier = Modifier.padding(bottom = 8.dp),
            horizontalArrangement = Arrangement.spacedBy(8.dp),
            verticalAlignment = Alignment.CenterVertically,
        ) {
            AsyncImage(
                model = remember(provider) { CoverArt(CompanionPreviewIds.providerIconId(provider)) },
                contentDescription = null,
                contentScale = ContentScale.Crop,
                modifier = Modifier.size(20.dp).clip(CircleShape),
            )
            Text(
                text = name,
                style = MaterialTheme.typography.titleSmall,
                color = MaterialTheme.colorScheme.onSurfaceVariant,
                maxLines = 1,
                overflow = TextOverflow.Ellipsis,
            )
        }
        HorizontalDivider()
    }
}

/** A provider's stations as rows of tiles; a tile plays its station. */
internal fun LazyListScope.companionStations(
    stations: List<CompanionDiscoveryResult>,
    key: String,
    columns: Int,
) {
    itemsIndexed(
        items = stations.chunked(columns),
        key = { index, _ -> "$key-stations-$index" },
        contentType = { _, _ -> "companion-stations-row" },
    ) { index, row ->
        val graph = LocalAppGraph.current
        val station by graph.companionStation.state.collectAsStateWithLifecycle()
        val isPlaying by remember(graph) {
            graph.player.state.map { it.isPlaying }.distinctUntilChanged()
        }.collectAsStateWithLifecycle(false)
        Row(
            modifier = Modifier
                .fillMaxWidth()
                .padding(horizontal = GridEdge)
                .padding(top = if (index == 0) TileSpacing else 0.dp, bottom = TileSpacing),
            horizontalArrangement = Arrangement.spacedBy(TileSpacing),
        ) {
            row.forEach { result ->
                val playing = station.isPlaying(result)
                StationTile(
                    station = result,
                    starting = station.isStarting(result),
                    playing = playing,
                    animate = playing && isPlaying,
                    onClick = {
                        // The station playing pauses and resumes; another one starts.
                        if (playing) graph.player.togglePlayPause() else graph.companionStation.start(result)
                    },
                    modifier = Modifier.weight(1f),
                )
            }
            repeat(columns - row.size) { Spacer(Modifier.weight(1f)) }
        }
    }
}

@Composable
private fun StationTile(
    station: CompanionDiscoveryResult,
    starting: Boolean,
    playing: Boolean,
    animate: Boolean,
    onClick: () -> Unit,
    modifier: Modifier = Modifier,
) {
    BoxWithConstraints(modifier = modifier) {
        MediaCard(
            art = station.coverArt,
            title = station.title,
            subtitle = null,
            onClick = onClick,
            modifier = Modifier.fillMaxWidth(),
            kind = CoverKind.Station,
        )
        Box(
            modifier = Modifier
                .align(Alignment.TopEnd)
                .padding(end = TileButtonInset, top = (maxWidth - TileButtonSize - TileButtonInset).coerceAtLeast(0.dp))
                .size(TileButtonSize)
                .background(MaterialTheme.colorScheme.secondaryContainer, CircleShape),
            contentAlignment = Alignment.Center,
        ) {
            val tint = MaterialTheme.colorScheme.onSecondaryContainer
            when {
                starting -> LoadingIndicator(modifier = Modifier.size(22.dp), color = tint)
                playing -> NowPlayingBars(animate = animate, color = tint, modifier = Modifier.size(16.dp))
                else -> Icon(Icons.Rounded.PlayArrow, contentDescription = null, tint = tint, modifier = Modifier.size(22.dp))
            }
        }
    }
}

/** A provider that did not answer a search or Explore, as one muted line. */
@Composable
fun CompanionProviderError(text: String, modifier: Modifier = Modifier) {
    Row(
        modifier = modifier
            .fillMaxWidth()
            .padding(horizontal = 20.dp, vertical = 4.dp),
        verticalAlignment = Alignment.CenterVertically,
    ) {
        Icon(
            Icons.Rounded.WarningAmber,
            contentDescription = null,
            tint = MaterialTheme.colorScheme.onSurfaceVariant,
            modifier = Modifier.size(16.dp),
        )
        Spacer(Modifier.width(8.dp))
        Text(
            text = text,
            style = MaterialTheme.typography.bodySmall,
            color = MaterialTheme.colorScheme.onSurfaceVariant,
        )
    }
}

/** Why a Companion call failed, with a retry. */
@Composable
fun CompanionErrorState(failure: CompanionFailure, onRetry: () -> Unit, modifier: Modifier = Modifier) {
    val strings = LocalStrings.current
    EmptyState(
        title = failure.message(strings),
        icon = if (failure.isUnreachable) Icons.Rounded.CloudOff else Icons.Rounded.ErrorOutline,
        modifier = modifier,
        action = {
            OutlinedButton(onClick = onRetry) { Text(t("companion.runs.retry")) }
        },
    )
}

/**
 * Discover while the server is not set up, being checked, or cannot be
 * used: the way to its settings, a spinner, or why with a retry.
 */
@Composable
fun CompanionUnavailable(state: CompanionState, modifier: Modifier = Modifier) {
    val graph = LocalAppGraph.current
    val navigator = LocalNavigator.current
    val strings = LocalStrings.current
    var retrying by remember { mutableStateOf(false) }
    val openSettings = @Composable {
        Button(onClick = { navigator.open(SettingsRoute(COMPANION_SETTINGS_PAGE)) }) {
            Text(t("companion.notConfigured.action"))
        }
    }
    val status = state.status
    Box(
        modifier = modifier
            .fillMaxSize()
            .padding(bottom = LocalFloatingBarsPadding.current),
        contentAlignment = Alignment.Center,
    ) {
        when {
            !state.isConfigured -> EmptyState(
                title = t("companion.notConfigured.title"),
                icon = CompanionIcon,
                action = openSettings,
            )
            status == CompanionStatus.Checking -> PageLoading()
            status == CompanionStatus.Connected -> EmptyState(
                title = t("companion.moduleDisabled"),
                icon = Icons.Rounded.ErrorOutline,
            )
            else -> EmptyState(
                title = status.message(strings) ?: t("companion.settings.failed"),
                icon = if (status == CompanionStatus.Unreachable) Icons.Rounded.CloudOff else Icons.Rounded.ErrorOutline,
                action = {
                    Row(horizontalArrangement = Arrangement.spacedBy(8.dp)) {
                        OutlinedButton(
                            onClick = {
                                retrying = true
                                // On the app's scope: this view goes once the server answers.
                                graph.scope.launch {
                                    try {
                                        graph.companion.refresh()
                                    } finally {
                                        retrying = false
                                    }
                                }
                            },
                            enabled = !retrying,
                        ) {
                            Text(t("companion.runs.retry"))
                        }
                        openSettings()
                    }
                },
            )
        }
    }
}

private val GridEdge = 16.dp
private val TileSpacing = 14.dp
private val GridTileMinWidth = 148.dp
private val ArtistTileWidth = 112.dp
private val TileButtonSize = 36.dp
private val TileButtonInset = 8.dp
