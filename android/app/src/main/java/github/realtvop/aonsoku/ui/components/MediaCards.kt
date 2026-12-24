package github.realtvop.aonsoku.ui.components

import androidx.compose.foundation.combinedClickable
import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.PaddingValues
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.Spacer
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.height
import androidx.compose.foundation.layout.heightIn
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.layout.width
import androidx.compose.foundation.lazy.LazyRow
import androidx.compose.foundation.lazy.items
import androidx.compose.foundation.shape.CircleShape
import androidx.compose.material3.MaterialTheme
import androidx.compose.material3.Text
import androidx.compose.material3.TextButton
import androidx.compose.runtime.Composable
import androidx.compose.runtime.remember
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.draw.clip
import androidx.compose.ui.hapticfeedback.HapticFeedbackType
import androidx.compose.ui.platform.LocalHapticFeedback
import androidx.compose.ui.text.style.TextAlign
import androidx.compose.ui.text.style.TextOverflow
import androidx.compose.ui.unit.Dp
import androidx.compose.ui.unit.dp
import github.realtvop.aonsoku.data.image.CoverArt
import github.realtvop.aonsoku.data.model.Album
import github.realtvop.aonsoku.data.model.Artist
import github.realtvop.aonsoku.ui.navigation.AlbumRoute
import github.realtvop.aonsoku.ui.navigation.LocalNavigator
import github.realtvop.aonsoku.ui.navigation.rememberZoomSource
import github.realtvop.aonsoku.ui.navigation.zoomSource

/** Width of a card in a horizontally scrolling section. */
val PreviewCardWidth = 132.dp

/**
 * Square artwork with a title and a secondary line, as used in grids and rows.
 * With [opens], the album or playlist route that [onClick] opens, the page
 * zooms out of the artwork and back into it. [mark] follows the secondary line.
 */
@Composable
fun MediaCard(
    art: CoverArt,
    title: String,
    subtitle: String?,
    onClick: () -> Unit,
    modifier: Modifier = Modifier,
    kind: CoverKind = CoverKind.Album,
    centered: Boolean = false,
    onLongClick: (() -> Unit)? = null,
    opens: Any? = null,
    mark: (@Composable () -> Unit)? = null,
) {
    val haptics = LocalHapticFeedback.current
    val shape = if (kind == CoverKind.Artist) CircleShape else MaterialTheme.shapes.medium
    val zoom = rememberZoomSource(opens, art, kind, shape)
    val navigator = if (zoom != null) LocalNavigator.current else null
    Column(
        modifier = modifier
            .clip(MaterialTheme.shapes.medium)
            .combinedClickable(
                onClick = { navigator?.openFrom(zoom, onClick) ?: onClick() },
                onLongClick = onLongClick?.let { action ->
                    {
                        haptics.performHapticFeedback(HapticFeedbackType.LongPress)
                        action()
                    }
                },
            ),
        horizontalAlignment = if (centered) Alignment.CenterHorizontally else Alignment.Start,
    ) {
        SquareCover(
            art = art,
            modifier = Modifier.zoomSource(zoom),
            kind = kind,
            shape = shape,
            contentDescription = title,
            onCover = { zoom?.cover = it },
        )
        Spacer(Modifier.height(8.dp))
        Text(
            text = title,
            style = MaterialTheme.typography.labelLarge,
            maxLines = 1,
            overflow = TextOverflow.Ellipsis,
            textAlign = if (centered) TextAlign.Center else TextAlign.Start,
            modifier = Modifier.padding(horizontal = 2.dp),
        )
        if (!subtitle.isNullOrEmpty() || mark != null) {
            Row(
                modifier = Modifier.padding(horizontal = 2.dp),
                horizontalArrangement = Arrangement.spacedBy(4.dp),
                verticalAlignment = Alignment.CenterVertically,
            ) {
                if (!subtitle.isNullOrEmpty()) {
                    Text(
                        text = subtitle,
                        style = MaterialTheme.typography.bodySmall,
                        color = MaterialTheme.colorScheme.onSurfaceVariant,
                        maxLines = 1,
                        overflow = TextOverflow.Ellipsis,
                        textAlign = if (centered) TextAlign.Center else TextAlign.Start,
                        modifier = Modifier.weight(1f, fill = false),
                    )
                }
                mark?.invoke()
            }
        }
        Spacer(Modifier.height(4.dp))
    }
}

@Composable
fun AlbumCard(
    album: Album,
    onClick: () -> Unit,
    modifier: Modifier = Modifier,
    onLongClick: (() -> Unit)? = null,
) {
    MediaCard(
        art = CoverArt(album.coverArt ?: album.id),
        title = album.name,
        subtitle = album.artistLabel,
        onClick = onClick,
        modifier = modifier,
        onLongClick = onLongClick,
        opens = AlbumRoute(album.id),
    )
}

/**
 * Title row of a home/detail section with an optional secondary line and
 * "see more" action.
 */
@Composable
fun SectionHeader(
    title: String,
    modifier: Modifier = Modifier,
    subtitle: String? = null,
    moreLabel: String? = null,
    onMore: (() -> Unit)? = null,
) {
    Row(
        modifier = modifier
            .fillMaxWidth()
            .padding(start = 20.dp, end = 8.dp, top = 20.dp, bottom = 4.dp)
            .heightIn(min = 48.dp),
        verticalAlignment = Alignment.CenterVertically,
    ) {
        Column(modifier = Modifier.weight(1f)) {
            Text(
                text = title,
                style = MaterialTheme.typography.titleLarge,
                maxLines = 1,
                overflow = TextOverflow.Ellipsis,
            )
            if (!subtitle.isNullOrEmpty()) {
                Text(
                    text = subtitle,
                    style = MaterialTheme.typography.bodySmall,
                    color = MaterialTheme.colorScheme.onSurfaceVariant,
                    maxLines = 1,
                    overflow = TextOverflow.Ellipsis,
                )
            }
        }
        if (moreLabel != null && onMore != null) {
            TextButton(onClick = onMore) {
                Text(
                    text = moreLabel,
                    style = MaterialTheme.typography.labelLarge,
                    color = MaterialTheme.colorScheme.onSurfaceVariant,
                )
            }
        }
    }
}

/** Horizontally scrolling album section ("preview list" of the web app). */
@Composable
fun AlbumRowSection(
    title: String,
    albums: List<Album>,
    onAlbum: (Album) -> Unit,
    modifier: Modifier = Modifier,
    onAlbumMenu: ((Album) -> Unit)? = null,
    moreLabel: String? = null,
    onMore: (() -> Unit)? = null,
    cardWidth: Dp = PreviewCardWidth,
) {
    // Lazy keys must be unique, whatever the server returned.
    val unique = remember(albums) { albums.distinctBy { it.id } }
    Column(modifier = modifier.fillMaxWidth()) {
        SectionHeader(title = title, moreLabel = moreLabel, onMore = onMore)
        LazyRow(
            contentPadding = PaddingValues(horizontal = 20.dp),
            horizontalArrangement = Arrangement.spacedBy(12.dp),
        ) {
            items(unique, key = { it.id }) { album ->
                AlbumCard(
                    album = album,
                    onClick = { onAlbum(album) },
                    modifier = Modifier.width(cardWidth),
                    onLongClick = onAlbumMenu?.let { menu -> { menu(album) } },
                )
            }
        }
    }
}

/** Horizontally scrolling artist section with round artwork. */
@Composable
fun ArtistRowSection(
    title: String,
    artists: List<Artist>,
    onArtist: (Artist) -> Unit,
    modifier: Modifier = Modifier,
) {
    val unique = remember(artists) { artists.distinctBy { it.id } }
    Column(modifier = modifier.fillMaxWidth()) {
        SectionHeader(title = title)
        LazyRow(
            contentPadding = PaddingValues(horizontal = 20.dp),
            horizontalArrangement = Arrangement.spacedBy(12.dp),
        ) {
            items(unique, key = { it.id }) { artist ->
                MediaCard(
                    art = CoverArt(artist.coverArt ?: artist.id),
                    title = artist.name,
                    subtitle = null,
                    onClick = { onArtist(artist) },
                    modifier = Modifier.width(112.dp),
                    kind = CoverKind.Artist,
                    centered = true,
                )
            }
        }
    }
}
