package github.realtvop.aonsoku.ui.player

import androidx.compose.foundation.clickable
import androidx.compose.foundation.gestures.Orientation
import androidx.compose.foundation.gestures.draggable
import androidx.compose.foundation.gestures.rememberDraggableState
import androidx.compose.foundation.layout.Box
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.Spacer
import androidx.compose.foundation.layout.fillMaxSize
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.height
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.layout.size
import androidx.compose.foundation.layout.width
import androidx.compose.material.icons.Icons
import androidx.compose.material.icons.rounded.Devices
import androidx.compose.material.icons.rounded.Pause
import androidx.compose.material.icons.rounded.PlayArrow
import androidx.compose.material.icons.rounded.Radio
import androidx.compose.material.icons.rounded.SkipNext
import androidx.compose.material3.Icon
import androidx.compose.material3.IconButton
import androidx.compose.material3.LinearProgressIndicator
import androidx.compose.material3.LocalContentColor
import androidx.compose.material3.MaterialTheme
import androidx.compose.material3.Surface
import androidx.compose.material3.Text
import androidx.compose.runtime.Composable
import androidx.compose.runtime.CompositionLocalProvider
import androidx.compose.runtime.DisposableEffect
import androidx.compose.runtime.LaunchedEffect
import androidx.compose.runtime.SideEffect
import androidx.compose.runtime.getValue
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.draw.drawWithContent
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.graphics.graphicsLayer
import androidx.compose.ui.graphics.layer.drawLayer
import androidx.compose.ui.graphics.rememberGraphicsLayer
import androidx.compose.ui.layout.onGloballyPositioned
import androidx.compose.ui.platform.LocalDensity
import androidx.compose.ui.semantics.clearAndSetSemantics
import androidx.compose.ui.text.style.TextOverflow
import androidx.compose.ui.unit.dp
import androidx.compose.ui.unit.lerp
import androidx.compose.ui.util.lerp
import androidx.lifecycle.compose.collectAsStateWithLifecycle
import github.realtvop.aonsoku.LocalAppGraph
import github.realtvop.aonsoku.i18n.t
import github.realtvop.aonsoku.player.PlayerController
import github.realtvop.aonsoku.player.PlayerState
import github.realtvop.aonsoku.ui.companion.CompanionPreviewBadge
import github.realtvop.aonsoku.ui.components.CoverImage
import github.realtvop.aonsoku.ui.components.CoverKind
import github.realtvop.aonsoku.ui.components.queueSongCoverArt
import github.realtvop.aonsoku.ui.shell.collapseWidth
import github.realtvop.aonsoku.ui.shell.floatingBarSurface

/**
 * Floating compact player: artwork, title and artist, play/pause and next.
 * Tapping it opens the full-screen player. It fills the space it is given.
 *
 * As [collapse] goes to 1 it becomes a pill without the next button, which
 * shares a row with the navigation.
 *
 * Pulled up, it opens under the finger. While [PlayerMotion] moves it, it only
 * keeps its place and hands over its content.
 */
@Composable
fun MiniPlayer(
    state: PlayerState,
    onExpand: () -> Unit,
    /** Before the finger pulls the full-screen player out. */
    onPull: () -> Unit,
    modifier: Modifier = Modifier,
    collapsed: Boolean = false,
    collapse: () -> Float = { 0f },
) {
    val player = LocalAppGraph.current.player
    val motion = LocalPlayerMotion.current
    val content = rememberGraphicsLayer()
    DisposableEffect(motion, content) {
        motion.miniContent = content
        onDispose { if (motion.miniContent === content) motion.miniContent = null }
    }
    SideEffect { motion.miniCorner = { lerp(ExpandedCorner, CollapsedCorner, collapse()).toPx() } }
    val pull = rememberDraggableState(motion::dragBy)
    val density = LocalDensity.current
    CompositionLocalProvider(LocalContentColor provides MaterialTheme.colorScheme.onSurface) {
        Box(
            modifier = modifier
                .fillMaxSize()
                .onGloballyPositioned { motion.miniPlayer = it }
                .floatingBarSurface(
                    color = MaterialTheme.colorScheme.surfaceContainerHigh,
                    visible = { !motion.hidesMiniPlayer },
                ) {
                    lerp(ExpandedCorner, CollapsedCorner, collapse())
                }
                .draggable(
                    state = pull,
                    orientation = Orientation.Vertical,
                    onDragStarted = { onPull() },
                    onDragStopped = { velocity ->
                        val opens = with(density) {
                            motion.opensAt(velocity, PullFlingSpeed.toPx(), PullDistance.toPx())
                        }
                        motion.settle(opens, velocity)
                        if (opens) onExpand()
                    },
                )
                .clickable(onClick = onExpand)
                .drawWithContent {
                    content.alpha = 1f
                    content.record { this@drawWithContent.drawContent() }
                    if (!motion.hidesMiniPlayer) drawLayer(content)
                },
        ) {
            Row(
                modifier = Modifier
                    .fillMaxSize()
                    .padding(start = 10.dp, end = 4.dp),
                verticalAlignment = Alignment.CenterVertically,
            ) {
                Box(
                    modifier = Modifier.graphicsLayer {
                        val scale = lerp(1f, COLLAPSED_ARTWORK_SCALE, collapse())
                        scaleX = scale
                        scaleY = scale
                    },
                ) {
                    MiniArtwork(state)
                }
                Spacer(Modifier.width(12.dp))
                Column(modifier = Modifier.weight(1f)) {
                    Text(
                        text = state.radio?.name ?: state.current?.title.orEmpty(),
                        style = MaterialTheme.typography.labelLarge,
                        maxLines = 1,
                        overflow = TextOverflow.Ellipsis,
                    )
                    val remote = state.remoteDevice
                    if (remote != null) {
                        // Where the song plays, in place of its artist.
                        Row(verticalAlignment = Alignment.CenterVertically) {
                            Icon(
                                Icons.Rounded.Devices,
                                contentDescription = null,
                                tint = MaterialTheme.colorScheme.primary,
                                modifier = Modifier.size(14.dp),
                            )
                            Spacer(Modifier.width(4.dp))
                            Text(
                                text = t("settings.crossDevice.playback.controllingDevice", "name" to remote),
                                style = MaterialTheme.typography.bodySmall,
                                color = MaterialTheme.colorScheme.primary,
                                maxLines = 1,
                                overflow = TextOverflow.Ellipsis,
                            )
                        }
                    } else {
                        Text(
                            text = if (state.isRadio) {
                                t("radios.label")
                            } else {
                                state.current?.artist.orEmpty()
                            },
                            style = MaterialTheme.typography.bodySmall,
                            color = MaterialTheme.colorScheme.onSurfaceVariant,
                            maxLines = 1,
                            overflow = TextOverflow.Ellipsis,
                        )
                    }
                }
                // Pause stays while the song waits for audio, with no sign
                // of the wait here: only the full player's seek bar shows it.
                IconButton(onClick = player::togglePlayPause) {
                    when {
                        state.isPlaying -> Icon(
                            Icons.Rounded.Pause,
                            contentDescription = t("player.tooltips.pause"),
                            modifier = Modifier.size(28.dp),
                        )
                        else -> Icon(
                            Icons.Rounded.PlayArrow,
                            contentDescription = t("player.tooltips.play"),
                            modifier = Modifier.size(28.dp),
                        )
                    }
                }
                IconButton(
                    onClick = player::next,
                    modifier = Modifier
                        .collapseWidth(collapse)
                        .then(if (collapsed) Modifier.clearAndSetSemantics { } else Modifier),
                    enabled = state.hasNext && !collapsed,
                ) {
                    Icon(
                        Icons.Rounded.SkipNext,
                        contentDescription = t("player.tooltips.next"),
                        modifier = Modifier.size(26.dp),
                    )
                }
            }
            if (!state.isRadio) {
                MiniProgress(player, modifier = Modifier.align(Alignment.BottomCenter))
            }
        }
    }
}

/** Let go past this distance, or faster than the fling speed, the player opens. */
private val PullDistance = 56.dp
private val PullFlingSpeed = 400.dp

private val ExpandedCorner = 24.dp
private val CollapsedCorner = 28.dp

/** From 44 to 40 dp, which leaves the same space around it in the lower pill. */
private const val COLLAPSED_ARTWORK_SCALE = 40f / 44f

@Composable
private fun MiniArtwork(state: PlayerState) {
    val song = state.current
    val motion = LocalPlayerMotion.current
    val art = if (state.isRadio || song == null) null else queueSongCoverArt(song)
    // Not the cover of the song before, should this one have none.
    LaunchedEffect(motion, art) { motion.miniCover = null }
    if (art == null) {
        Surface(
            modifier = Modifier.size(44.dp),
            shape = MaterialTheme.shapes.small,
            color = MaterialTheme.colorScheme.surfaceContainerHighest,
        ) {
            Box(contentAlignment = Alignment.Center) {
                Icon(
                    Icons.Rounded.Radio,
                    contentDescription = null,
                    tint = MaterialTheme.colorScheme.onSurfaceVariant,
                )
            }
        }
        return
    }
    val shape = MaterialTheme.shapes.small
    Box(
        modifier = Modifier
            .size(44.dp)
            .onGloballyPositioned {
                motion.miniCoverShape = shape
                motion.miniCoverSlot = it
            },
    ) {
        CoverImage(
            art = art,
            modifier = Modifier.fillMaxSize().hiddenInFlight(),
            kind = CoverKind.Song,
            shape = shape,
            onCover = { motion.miniCover = it },
        )
        if (song != null && state.isCompanionPreview) CompanionPreviewBadge(song.id, Modifier.matchParentSize())
    }
}

@Composable
private fun MiniProgress(player: PlayerController, modifier: Modifier = Modifier) {
    val progress by player.progress.collectAsStateWithLifecycle()
    val fraction = if (progress.duration > 0) {
        (progress.position / progress.duration).toFloat().coerceIn(0f, 1f)
    } else {
        0f
    }
    LinearProgressIndicator(
        progress = { fraction },
        modifier = modifier
            .fillMaxWidth()
            .padding(horizontal = 24.dp)
            .height(2.dp),
        trackColor = Color.Transparent,
        gapSize = 0.dp,
        drawStopIndicator = {},
    )
}
