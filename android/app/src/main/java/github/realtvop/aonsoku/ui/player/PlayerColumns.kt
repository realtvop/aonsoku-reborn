package github.realtvop.aonsoku.ui.player

import android.content.res.Configuration
import androidx.compose.foundation.layout.Box
import androidx.compose.runtime.Composable
import androidx.compose.ui.Modifier
import androidx.compose.ui.graphics.TransformOrigin
import androidx.compose.ui.layout.Layout
import androidx.compose.ui.unit.Constraints
import androidx.compose.ui.unit.LayoutDirection
import androidx.compose.ui.unit.dp
import androidx.compose.ui.util.lerp
import kotlin.math.max
import kotlin.math.min
import kotlin.math.roundToInt

/** Landscape windows at least this wide, phones on their side among them, get two columns. */
private const val COLUMNS_MIN_WIDTH = 600

private val ColumnMaxWidth = 480.dp

/** Between a column and the middle of the window. */
private val ColumnGap = 12.dp

/** The small cover beside the song's name, as a share of its column at most. */
private const val SMALL_COVER_SHARE = 0.36f
private val SmallCoverGap = 16.dp
private val CoverMargin = 4.dp
private val AlbumGap = 12.dp
private val SongLineTop = 20.dp
private val SongLineBottom = 10.dp

/** The album's name is gone after this share of the way. */
private const val ALBUM_FADE = 0.35f

/** Whether the lyrics and the queue show beside the playback controls instead of above them. */
internal val Configuration.fitsPlayerColumns: Boolean
    get() = orientation == Configuration.ORIENTATION_LANDSCAPE && screenWidthDp >= COLUMNS_MIN_WIDTH

/**
 * The open player in two columns. As [split] goes from 0 to 1 the playback
 * makes way for the [panel] in the right half of the window.
 *
 * In a high window it is one column, like the playing view, that moves from the
 * middle to the left half. On a [short] screen, a phone on its side, that would
 * leave no room for the cover: it fills the left half instead, with
 * everything else on the right. For the panel the cover shrinks to the side of
 * the song's name and the controls move below them.
 *
 * The cover is always measured at its full size and drawn smaller, so that it
 * stays sharp and [PlayerMotion] finds it in one place.
 */
@Composable
internal fun PlayerColumns(
    split: () -> Float,
    short: Boolean,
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
        val inset = PlayerInset.roundToPx()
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
        val fromRight = layoutDirection == LayoutDirection.Rtl
        val coverOrigin = TransformOrigin(if (fromRight) 1f else 0f, 0f)

        if (short) {
            val side = min(height - 2 * CoverMargin.roundToPx(), place).coerceAtLeast(0)
            val small = min(room - 2 * CoverMargin.roundToPx(), (column * SMALL_COVER_SHARE).roundToInt())
                .coerceIn(0, side)
            val taken = small + SmallCoverGap.roundToPx()
            val song = songPart.measure(
                Constraints.fixedWidth(lerp(column, column - taken, away).coerceIn(0, column)),
            )
            val art = coverPart.measure(Constraints.fixed(side, side))
            val alone = width - aside - column
            // At the same height all the way, it only moves sideways.
            val songTop = ((room - song.height) / 2).coerceAtLeast(0)
            val nameTop = songTop - name.height
            layout(width, height) {
                beside.placeRelative(half, 0)
                art.placeRelativeWithLayer(
                    x = lerp(inset + (place - side) / 2, aside, away),
                    y = lerp((height - side) / 2, (room - small) / 2, away),
                ) {
                    val scale = if (side > 0) lerp(1f, small.toFloat() / side, away) else 1f
                    transformOrigin = coverOrigin
                    scaleX = scale
                    scaleY = scale
                }
                if (nameTop >= 0) {
                    name.placeRelativeWithLayer(alone, nameTop) {
                        alpha = (1f - away / ALBUM_FADE).coerceIn(0f, 1f)
                    }
                }
                song.placeRelative(lerp(alone, aside + taken, away), songTop)
                below.placeRelative(lerp(alone, aside, away), room)
            }
        } else {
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
}
