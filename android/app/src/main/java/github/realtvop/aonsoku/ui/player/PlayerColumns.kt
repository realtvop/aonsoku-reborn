package github.realtvop.aonsoku.ui.player

import android.content.res.Configuration
import androidx.compose.foundation.layout.Box
import androidx.compose.runtime.Composable
import androidx.compose.ui.Modifier
import androidx.compose.ui.layout.Layout
import androidx.compose.ui.unit.Constraints
import androidx.compose.ui.unit.Dp
import androidx.compose.ui.unit.dp
import androidx.compose.ui.util.lerp
import kotlin.math.max
import kotlin.math.min

/** Landscape windows at least this wide get two columns, phones on their side among them. */
private const val COLUMNS_MIN_WIDTH = 600

private val ColumnMaxWidth = 480.dp

/** Between a column and the middle of the window. */
private val ColumnGap = 12.dp

private val AlbumGap = 12.dp
private val SongLineTop = 20.dp
private val SongLineBottom = 10.dp

/**
 * Whether the player has two columns: the cover beside everything else on a
 * low screen, and the playback beside the lyrics or the queue on a high one.
 */
internal val Configuration.fitsPlayerColumns: Boolean
    get() = orientation == Configuration.ORIENTATION_LANDSCAPE && screenWidthDp >= COLUMNS_MIN_WIDTH

/**
 * The open player in two columns, in a window high enough for the playing view.
 * As [split] goes from 0 to 1 the playback moves from the middle to the left
 * half and makes way for the [panel] in the right one.
 */
@Composable
internal fun PlayerColumns(
    split: () -> Float,
    /** The least space before the playback. */
    start: Dp,
    modifier: Modifier = Modifier,
    album: @Composable () -> Unit,
    cover: @Composable () -> Unit,
    songLine: @Composable () -> Unit,
    controls: @Composable () -> Unit,
    panel: @Composable () -> Unit,
) {
    Layout(
        content = {
            Box { album() }
            Box(propagateMinConstraints = true) { cover() }
            Box(propagateMinConstraints = true) { songLine() }
            Box(propagateMinConstraints = true) { controls() }
            Box(propagateMinConstraints = true) { panel() }
        },
        modifier = modifier,
    ) { (albumPart, coverPart, songPart, controlsPart, panelPart), constraints ->
        val width = constraints.maxWidth
        val height = constraints.maxHeight
        val away = split()
        val half = width / 2
        val inset = start.roundToPx()
        val place = (half - inset - ColumnGap.roundToPx()).coerceAtLeast(0)
        val column = min(place, ColumnMaxWidth.roundToPx())
        // The playback column's left edge beside the panel.
        val aside = max(inset, (half - column) / 2)

        val below = controlsPart.measure(
            Constraints(minWidth = column, maxWidth = column, maxHeight = height),
        )
        val room = height - below.height
        val beside = panelPart.measure(Constraints.fixed(width - half, height))
        val name = albumPart.measure(Constraints(maxWidth = column))
        val song = songPart.measure(Constraints.fixedWidth(column))
        val songTop = room - SongLineBottom.roundToPx() - song.height
        val coverTop = name.height + AlbumGap.roundToPx()
        val free = songTop - SongLineTop.roundToPx() - coverTop
        val side = min(min(column, free), ArtworkMaxSize.roundToPx()).coerceAtLeast(0)
        val art = coverPart.measure(Constraints.fixed(side, side))
        layout(width, height) {
            val left = lerp((width - column) / 2, aside, away)
            beside.placeRelative(half, 0)
            name.placeRelative(left + (column - name.width) / 2, 0)
            art.placeRelative(left + (column - side) / 2, coverTop + (free - side) / 2)
            song.placeRelative(left, songTop)
            below.placeRelative(left, room)
        }
    }
}
