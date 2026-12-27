package github.realtvop.aonsoku.ui.player

import androidx.compose.animation.AnimatedContent
import androidx.compose.animation.SizeTransform
import androidx.compose.animation.core.animateFloatAsState
import androidx.compose.animation.fadeIn
import androidx.compose.animation.fadeOut
import androidx.compose.animation.scaleIn
import androidx.compose.animation.scaleOut
import androidx.compose.animation.slideInVertically
import androidx.compose.animation.togetherWith
import androidx.compose.foundation.background
import androidx.compose.foundation.basicMarquee
import androidx.compose.foundation.layout.Box
import androidx.compose.foundation.layout.BoxWithConstraints
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.fillMaxSize
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.offset
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.layout.size
import androidx.compose.material.icons.Icons
import androidx.compose.material.icons.rounded.Favorite
import androidx.compose.material.icons.rounded.FavoriteBorder
import androidx.compose.material.icons.rounded.MoreVert
import androidx.compose.material.icons.rounded.Radio
import androidx.compose.material3.Icon
import androidx.compose.material3.IconButtonDefaults
import androidx.compose.material3.IconToggleButton
import androidx.compose.material3.MaterialTheme
import androidx.compose.material3.Text
import androidx.compose.runtime.Composable
import androidx.compose.runtime.getValue
import androidx.compose.runtime.remember
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.draw.clip
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.graphics.graphicsLayer
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.ui.unit.Dp
import androidx.compose.ui.unit.dp
import androidx.lifecycle.compose.collectAsStateWithLifecycle
import github.realtvop.aonsoku.LocalAppGraph
import github.realtvop.aonsoku.data.companion.CompanionAddItem
import github.realtvop.aonsoku.data.companion.isCompanionPreview
import github.realtvop.aonsoku.data.image.CoverArt
import github.realtvop.aonsoku.i18n.t
import github.realtvop.aonsoku.player.PlayerState
import github.realtvop.aonsoku.plugins.audio.QueueSong
import github.realtvop.aonsoku.theme.LikedColor
import github.realtvop.aonsoku.ui.companion.CompanionAddButton
import github.realtvop.aonsoku.ui.companion.CompanionPreviewBadge
import github.realtvop.aonsoku.ui.components.CoverImage
import github.realtvop.aonsoku.ui.components.CoverKind
import github.realtvop.aonsoku.ui.components.queueSongCoverArt
import github.realtvop.aonsoku.ui.overlays.LocalOverlays
import github.realtvop.aonsoku.ui.overlays.Overlay
import github.realtvop.aonsoku.ui.overlays.rememberStarred

internal val ArtworkMaxSize = 480.dp

/** The "now playing" tab: album name, artwork, and the song line above the controls. */
@Composable
fun PlayingView(state: PlayerState, modifier: Modifier = Modifier) {
    val song = state.current?.takeIf { !state.isRadio }
    Column(
        modifier = modifier
            .fillMaxSize()
            .padding(horizontal = PlayerInset)
            .trackSwipe(LocalTrackSwipe.current),
        horizontalAlignment = Alignment.CenterHorizontally,
    ) {
        AlbumName(song, modifier = Modifier.tabFade().padding(top = 4.dp, bottom = 12.dp))
        BoxWithConstraints(
            modifier = Modifier
                .weight(1f)
                .fillMaxWidth(),
            contentAlignment = Alignment.Center,
        ) {
            PlayerArtwork(
                song = song,
                paused = !state.isPlaying,
                modifier = Modifier.size(minOf(maxWidth, maxHeight, ArtworkMaxSize)),
            )
        }
        SongLine(
            state = state,
            song = song,
            modifier = Modifier.risesWithPlayer(1).tabSongLine().padding(top = 20.dp, bottom = 10.dp),
        )
    }
}

@Composable
internal fun AlbumName(song: QueueSong?, modifier: Modifier = Modifier) {
    Text(
        text = song?.album.orEmpty(),
        style = MaterialTheme.typography.bodyMedium,
        color = LocalPlayerPalette.current.muted,
        maxLines = 1,
        modifier = modifier.basicMarquee(),
    )
}

/** The current song's cover, and its ID when it is a Companion preview, whose cover carries a badge. */
private data class Artwork(val art: CoverArt, val previewId: String?)

/**
 * Square artwork that swaps with a short scale and fade and is smaller while
 * [paused]; a radio, without a [song], shows an icon instead.
 */
@Composable
internal fun PlayerArtwork(song: QueueSong?, paused: Boolean, modifier: Modifier = Modifier) {
    val artwork = song?.let { Artwork(queueSongCoverArt(it), it.id.takeIf { _ -> it.isCompanionPreview }) }
    val palette = LocalPlayerPalette.current
    val effects = MaterialTheme.motionScheme.defaultEffectsSpec<Float>()
    val shape = MaterialTheme.shapes.large
    val scale by animateFloatAsState(
        targetValue = if (paused) PAUSED_SCALE else 1f,
        animationSpec = MaterialTheme.motionScheme.defaultSpatialSpec(),
        label = "playerArtworkScale",
    )
    AnimatedContent(
        targetState = artwork,
        transitionSpec = {
            (fadeIn(effects) + scaleIn(effects, initialScale = 0.92f))
                .togetherWith(fadeOut(effects) + scaleOut(effects, targetScale = 1.05f))
                .using(SizeTransform(clip = false))
        },
        modifier = modifier
            .graphicsLayer {
                scaleX = scale
                scaleY = scale
            }
            .playerCoverSlot(shape)
            .tabArtwork(),
        label = "playerArtwork",
    ) { current ->
        if (current == null) {
            Box(
                modifier = Modifier
                    .fillMaxSize()
                    .clip(shape)
                    .background(palette.container),
                contentAlignment = Alignment.Center,
            ) {
                Icon(
                    Icons.Rounded.Radio,
                    contentDescription = null,
                    tint = palette.muted,
                    modifier = Modifier.fillMaxSize(0.36f),
                )
            }
        } else {
            Box(modifier = Modifier.fillMaxSize()) {
                CoverImage(
                    art = current.art,
                    modifier = Modifier.fillMaxSize().hiddenInFlight(),
                    kind = CoverKind.Song,
                    shape = shape,
                    placeholder = LocalPlayerMotion.current.coverOf(current.art),
                )
                current.previewId?.let { CompanionPreviewBadge(it, Modifier.matchParentSize()) }
            }
        }
    }
}

private const val PAUSED_SCALE = 0.8f

/** What names the song in the full-screen player. */
@Composable
internal fun songLabel(state: PlayerState): TrackLabel {
    val radio = state.isRadio
    return TrackLabel(
        title = state.radio?.name?.takeIf { radio } ?: state.current?.title.orEmpty(),
        subtitle = if (radio) t("radios.label") else state.current?.artist.orEmpty(),
    )
}

/**
 * Title and artist with the like and options buttons of the current song, in
 * smaller type when [compact]. A swipe slides the title and artist
 * ([LocalTrackSwipe]).
 */
@Composable
internal fun SongLine(
    state: PlayerState,
    song: QueueSong?,
    modifier: Modifier = Modifier,
    compact: Boolean = false,
) {
    val typography = MaterialTheme.typography
    val palette = LocalPlayerPalette.current
    val effects = MaterialTheme.motionScheme.defaultEffectsSpec<Float>()
    val swipe = checkNotNull(LocalTrackSwipe.current)

    Row(modifier = modifier.fillMaxWidth(), verticalAlignment = Alignment.CenterVertically) {
        TrackPager(swipe, songLabel(state), overflow = PlayerInset, modifier = Modifier.weight(1f)) { label ->
            AnimatedContent(
                targetState = label,
                transitionSpec = {
                    (fadeIn(effects) + slideInVertically(initialOffsetY = { it / 4 }))
                        .togetherWith(fadeOut(effects))
                },
                modifier = Modifier.fillMaxWidth(),
                label = "songLine",
            ) { current ->
                Column {
                    Text(
                        text = current.title,
                        style = if (compact) typography.titleLarge else typography.headlineSmall,
                        fontWeight = FontWeight.Bold,
                        maxLines = 1,
                        modifier = Modifier.basicMarquee(),
                    )
                    Text(
                        text = current.subtitle,
                        style = if (compact) typography.bodyMedium else typography.bodyLarge,
                        color = palette.muted,
                        maxLines = 1,
                        modifier = Modifier.basicMarquee(),
                    )
                }
            }
        }
        if (song != null) {
            // The last icon, not its button, ends where the bars below do.
            Row(modifier = Modifier.offset(x = 12.dp)) {
                LikeButton(state = state, song = song)
                SongOptionsButton(song = song)
            }
        }
    }
}

/**
 * Heart for the current song; filled red once it is liked. Only a song of the
 * library can be liked: a source's song has Add to Library here, and the
 * heart of the library's own copy once that has arrived.
 */
@Composable
fun LikeButton(
    state: PlayerState,
    song: QueueSong,
    modifier: Modifier = Modifier,
    iconSize: Dp = 26.dp,
) {
    val graph = LocalAppGraph.current
    val player = graph.player
    if (!song.isCompanionPreview) {
        HeartButton(song.title, song.artist, state.isCurrentStarred, player::toggleCurrentLike, modifier, iconSize)
        return
    }
    // Null for a file of a run or of the music folder.
    val item = remember(song) { CompanionAddItem.of(player.songFor(song)) } ?: return
    val library by graph.companionLibrary.state.collectAsStateWithLifecycle()
    val copy = library.librarySong(item)
    if (copy == null) {
        CompanionAddButton(item, modifier, iconSize, tint = LocalPlayerPalette.current.content)
    } else {
        val starred = rememberStarred(copy.id, copy.isStarred)
        HeartButton(song.title, song.artist, starred, { player.setSongStarred(copy, !starred) }, modifier, iconSize)
    }
}

@Composable
private fun HeartButton(
    title: String,
    artist: String,
    starred: Boolean,
    onToggle: () -> Unit,
    modifier: Modifier,
    iconSize: Dp,
) {
    val palette = LocalPlayerPalette.current
    IconToggleButton(
        checked = starred,
        onCheckedChange = { onToggle() },
        modifier = modifier,
        colors = IconButtonDefaults.iconToggleButtonColors(
            contentColor = palette.content,
            checkedContainerColor = Color.Transparent,
            checkedContentColor = LikedColor,
        ),
    ) {
        Icon(
            imageVector = if (starred) Icons.Rounded.Favorite else Icons.Rounded.FavoriteBorder,
            contentDescription = t(
                if (starred) "player.tooltips.dislike" else "player.tooltips.like",
                "song" to title,
                "artist" to artist,
            ),
            modifier = Modifier.size(iconSize),
        )
    }
}

/** Opens the options of the current song. */
@Composable
fun SongOptionsButton(song: QueueSong, modifier: Modifier = Modifier, iconSize: Dp = 24.dp) {
    val overlays = LocalOverlays.current
    PlayerIconButton(
        icon = Icons.Rounded.MoreVert,
        description = t("playlist.buttons.options", "name" to song.title),
        onClick = { overlays.show(Overlay.CurrentSongMenu) },
        modifier = modifier,
        iconSize = iconSize,
    )
}
