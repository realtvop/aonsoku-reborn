package github.realtvop.aonsoku.ui.components

import androidx.compose.foundation.Image
import androidx.compose.foundation.background
import androidx.compose.foundation.layout.Box
import androidx.compose.foundation.layout.aspectRatio
import androidx.compose.foundation.layout.fillMaxSize
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.material.icons.Icons
import androidx.compose.material.icons.automirrored.rounded.QueueMusic
import androidx.compose.material.icons.rounded.Album
import androidx.compose.material.icons.rounded.Favorite
import androidx.compose.material.icons.rounded.MusicNote
import androidx.compose.material.icons.rounded.Person
import androidx.compose.material.icons.rounded.Radio
import androidx.compose.material3.Icon
import androidx.compose.material3.MaterialTheme
import androidx.compose.runtime.Composable
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.remember
import androidx.compose.runtime.setValue
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.draw.clip
import androidx.compose.ui.graphics.Brush
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.graphics.Shape
import androidx.compose.ui.graphics.painter.Painter
import androidx.compose.ui.graphics.vector.ImageVector
import androidx.compose.ui.layout.ContentScale
import androidx.compose.ui.platform.LocalContext
import androidx.lifecycle.compose.collectAsStateWithLifecycle
import coil3.compose.AsyncImage
import coil3.request.ImageRequest
import coil3.request.crossfade
import coil3.toBitmap
import github.realtvop.aonsoku.LocalAppGraph
import github.realtvop.aonsoku.data.image.CoverArt
import github.realtvop.aonsoku.data.model.Song
import github.realtvop.aonsoku.plugins.audio.QueueSong
import github.realtvop.aonsoku.plugins.data.CompanionPreviewIds
import github.realtvop.aonsoku.plugins.data.FAVORITES_PLAYLIST_ID
import github.realtvop.aonsoku.settings.usesAlbumCover
import kotlinx.coroutines.flow.combine
import kotlinx.coroutines.flow.distinctUntilChanged

internal val FavoritePlaylistHeaderColor = Color(0xFF843549)

private val FavoritePlaylistGradient = Brush.linearGradient(
    listOf(Color(0xFFED4770), Color(0xFFBD244D)),
)

enum class CoverKind(val placeholder: ImageVector) {
    Album(Icons.Rounded.Album),
    Song(Icons.Rounded.MusicNote),
    Artist(Icons.Rounded.Person),
    Playlist(Icons.AutoMirrored.Rounded.QueueMusic),

    /** A Companion station. */
    Station(Icons.Rounded.Radio),
}

/**
 * Cover ids for a song: its own cover and the album cover as fallback, or the
 * other way round while the song uses its album's cover. Follows changes of
 * the setting and of the account's track-cover albums.
 */
@Composable
fun songCoverArt(song: Song): CoverArt {
    val graph = LocalAppGraph.current
    val albumId = song.albumId
    val useAlbumCover by remember(graph, albumId) {
        combine(graph.settings.state, graph.trackCovers.albumIds) { settings, trackCoverAlbumIds ->
            settings.usesAlbumCover(albumId, trackCoverAlbumIds)
        }.distinctUntilChanged()
    }.collectAsStateWithLifecycle(
        graph.settings.current.usesAlbumCover(albumId, graph.trackCovers.albumIds.value),
    )
    return remember(song.id, song.coverArt, song.albumId, useAlbumCover) {
        songCoverArt(song.coverArt, song.albumId, useAlbumCover)
    }
}

fun songCoverArt(coverArt: String?, albumId: String?, useAlbumCover: Boolean): CoverArt {
    // A Companion preview's album ID leads to a page and is no cover.
    val albumCover = albumId?.takeUnless(CompanionPreviewIds::isPreviewId)
    val ordered = if (useAlbumCover) listOf(albumCover, coverArt) else listOf(coverArt, albumCover)
    return CoverArt(ordered.filterNotNull().filter { it.isNotEmpty() }.distinct())
}

/** Cover of a queue entry, whose cover id already follows the album-cover setting. */
@Composable
fun queueSongCoverArt(song: QueueSong): CoverArt =
    remember(song.id, song.coverArtId, song.albumId) {
        songCoverArt(song.coverArtId, song.albumId, useAlbumCover = false)
    }

/**
 * Artwork from the native image cache with a themed placeholder. Pass
 * [onBitmap] to receive the decoded bitmap, for example to derive an accent
 * color. It may be a hardware bitmap, so read it off the main thread.
 */
@Composable
fun CoverImage(
    art: CoverArt,
    modifier: Modifier = Modifier,
    kind: CoverKind = CoverKind.Album,
    shape: Shape = MaterialTheme.shapes.small,
    contentDescription: String? = null,
    onBitmap: ((android.graphics.Bitmap) -> Unit)? = null,
    /** The same artwork, loaded elsewhere, to show until this one has loaded. */
    placeholder: Painter? = null,
    onCover: ((Painter) -> Unit)? = null,
) {
    if (kind == CoverKind.Playlist && art.ids.firstOrNull() == FAVORITES_PLAYLIST_ID) {
        Box(
            modifier = modifier.clip(shape).background(FavoritePlaylistGradient),
            contentAlignment = Alignment.Center,
        ) {
            Icon(
                imageVector = Icons.Rounded.Favorite,
                contentDescription = contentDescription,
                tint = Color.White,
                modifier = Modifier.fillMaxSize(0.44f),
            )
        }
        return
    }
    var loaded by remember(art) { mutableStateOf(false) }
    Box(
        modifier = modifier
            .clip(shape)
            .background(MaterialTheme.colorScheme.surfaceContainerHighest),
        contentAlignment = Alignment.Center,
    ) {
        if (placeholder != null) {
            Image(
                painter = placeholder,
                contentDescription = null,
                contentScale = ContentScale.Crop,
                modifier = Modifier.fillMaxSize(),
            )
        } else if (!loaded) {
            Icon(
                imageVector = kind.placeholder,
                contentDescription = null,
                tint = MaterialTheme.colorScheme.onSurfaceVariant.copy(alpha = 0.5f),
                modifier = Modifier.fillMaxSize(0.42f),
            )
        }
        if (!art.isEmpty) {
            val context = LocalContext.current
            val request = remember(art, placeholder != null) {
                ImageRequest.Builder(context)
                    .data(art)
                    .apply { if (placeholder != null) crossfade(false) }
                    .build()
            }
            AsyncImage(
                model = request,
                contentDescription = contentDescription,
                contentScale = ContentScale.Crop,
                modifier = Modifier.fillMaxSize(),
                onSuccess = { state ->
                    loaded = true
                    onCover?.invoke(state.painter)
                    if (onBitmap != null) {
                        runCatching { state.result.image.toBitmap() }.getOrNull()?.let(onBitmap)
                    }
                },
                onError = { loaded = false },
            )
        }
    }
}

/** Square cover that fills the available width. */
@Composable
fun SquareCover(
    art: CoverArt,
    modifier: Modifier = Modifier,
    kind: CoverKind = CoverKind.Album,
    shape: Shape = MaterialTheme.shapes.medium,
    contentDescription: String? = null,
    onCover: ((Painter) -> Unit)? = null,
) {
    CoverImage(
        art = art,
        modifier = modifier.fillMaxWidth().aspectRatio(1f),
        kind = kind,
        shape = shape,
        contentDescription = contentDescription,
        onCover = onCover,
    )
}
