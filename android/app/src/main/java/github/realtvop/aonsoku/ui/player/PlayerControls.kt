package github.realtvop.aonsoku.ui.player

import androidx.compose.animation.AnimatedContent
import androidx.compose.animation.animateColorAsState
import androidx.compose.animation.core.animateDpAsState
import androidx.compose.animation.core.animateFloatAsState
import androidx.compose.animation.fadeIn
import androidx.compose.animation.fadeOut
import androidx.compose.animation.scaleIn
import androidx.compose.animation.scaleOut
import androidx.compose.animation.togetherWith
import androidx.compose.foundation.BorderStroke
import androidx.compose.foundation.background
import androidx.compose.foundation.border
import androidx.compose.foundation.clickable
import androidx.compose.foundation.interaction.MutableInteractionSource
import androidx.compose.foundation.interaction.PressInteraction
import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Box
import androidx.compose.foundation.layout.BoxScope
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.RowScope
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.height
import androidx.compose.foundation.layout.heightIn
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.layout.size
import androidx.compose.foundation.selection.toggleable
import androidx.compose.foundation.shape.CircleShape
import androidx.compose.foundation.shape.RoundedCornerShape
import androidx.compose.material.icons.Icons
import androidx.compose.material.icons.automirrored.rounded.VolumeMute
import androidx.compose.material.icons.automirrored.rounded.VolumeOff
import androidx.compose.material.icons.automirrored.rounded.VolumeUp
import androidx.compose.material.icons.rounded.Pause
import androidx.compose.material.icons.rounded.PlayArrow
import androidx.compose.material.icons.rounded.Repeat
import androidx.compose.material.icons.rounded.RepeatOne
import androidx.compose.material.icons.rounded.Shuffle
import androidx.compose.material.icons.rounded.SkipNext
import androidx.compose.material.icons.rounded.SkipPrevious
import androidx.compose.material3.Icon
import androidx.compose.material3.IconButton
import androidx.compose.material3.IconButtonDefaults
import androidx.compose.material3.MaterialTheme
import androidx.compose.material3.Text
import androidx.compose.material3.ripple
import androidx.compose.runtime.Composable
import androidx.compose.runtime.DisposableEffect
import androidx.compose.runtime.LaunchedEffect
import androidx.compose.runtime.derivedStateOf
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableFloatStateOf
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.produceState
import androidx.compose.runtime.remember
import androidx.compose.runtime.setValue
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.draw.clip
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.graphics.TransformOrigin
import androidx.compose.ui.graphics.drawscope.scale
import androidx.compose.ui.graphics.graphicsLayer
import androidx.compose.ui.graphics.vector.ImageVector
import androidx.compose.ui.platform.LocalLayoutDirection
import androidx.compose.ui.semantics.Role
import androidx.compose.ui.semantics.contentDescription
import androidx.compose.ui.semantics.semantics
import androidx.compose.ui.text.TextStyle
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.ui.unit.Dp
import androidx.compose.ui.unit.LayoutDirection
import androidx.compose.ui.unit.dp
import androidx.lifecycle.compose.collectAsStateWithLifecycle
import github.realtvop.aonsoku.LocalAppGraph
import github.realtvop.aonsoku.data.companion.isCompanionPreview
import github.realtvop.aonsoku.data.model.Song
import github.realtvop.aonsoku.data.runSuspendCatching
import github.realtvop.aonsoku.i18n.t
import github.realtvop.aonsoku.player.PlayerState
import github.realtvop.aonsoku.player.RepeatMode
import github.realtvop.aonsoku.plugins.audio.QueueSong
import github.realtvop.aonsoku.ui.components.formatClock
import java.util.Locale
import kotlin.math.roundToInt
import kotlinx.coroutines.delay
import kotlinx.coroutines.flow.collectLatest

private const val DISABLED_ALPHA = 0.38f
private const val BUFFERING_DELAY_MS = 800L

/**
 * Whether this device has waited 800ms for audio while [isWaiting], as the
 * other players wait before they show it. It turns false with [isWaiting].
 */
@Composable
private fun rememberHasWaited(isWaiting: Boolean): Boolean {
    var hasWaited by remember { mutableStateOf(false) }
    LaunchedEffect(isWaiting) {
        hasWaited = false
        if (isWaiting) {
            delay(BUFFERING_DELAY_MS)
            hasWaited = true
        }
    }
    return hasWaited && isWaiting
}

/** Seek bar with the time played, the audio quality and the time left below it. */
@Composable
fun PlayerProgress(modifier: Modifier = Modifier) {
    val player = LocalAppGraph.current.player
    val palette = LocalPlayerPalette.current
    val progress by player.progress.collectAsStateWithLifecycle()
    val state by player.state.collectAsStateWithLifecycle()
    val slider = remember { PlayerSliderState() }
    var seeking by remember { mutableStateOf<Float?>(null) }
    // This device's song waits for audio it means to play.
    val waiting = rememberHasWaited(
        !state.isRemote && state.current != null && state.isPlaying && state.isLoading,
    )
    val duration = progress.duration.toFloat()
    val hasDuration = duration > 0f
    val played = seeking ?: if (hasDuration) (progress.position.toFloat() / duration).coerceIn(0f, 1f) else 0f
    val position = played * duration

    Column(modifier = modifier.fillMaxWidth()) {
        PlayerSlider(
            value = played,
            onValueChange = { seeking = it },
            onValueChangeFinished = {
                player.seek(it.toDouble() * player.progress.value.duration)
                seeking = null
            },
            label = t("player.tooltips.progress"),
            state = slider,
            secondaryValue = (progress.buffered.toFloat() / duration).takeIf { hasDuration },
            enabled = hasDuration,
            valueText = { formatClock((it * duration).toInt()) },
            waiting = waiting,
        )
        Box(modifier = Modifier.fillMaxWidth().heightIn(min = 20.dp)) {
            val scale by animateFloatAsState(
                targetValue = if (slider.isHeld) HELD_LABEL_SCALE else 1f,
                animationSpec = MaterialTheme.motionScheme.fastSpatialSpec(),
                label = "progressLabels",
            )
            val left = (duration.toInt() - position.toInt()).coerceAtLeast(0)
            ProgressLabel(formatClock(position.toInt()), Alignment.CenterStart) { scale }
            QualityBadge(state.current?.takeIf { !state.isRadio }, Modifier.align(Alignment.Center))
            ProgressLabel("-" + formatClock(left), Alignment.CenterEnd) { scale }
        }
    }
}

/** A time at one side of the seek bar, which grows away from that side while the bar is held. */
@Composable
private fun BoxScope.ProgressLabel(text: String, side: Alignment, scale: () -> Float) {
    val atStart = (side == Alignment.CenterStart) == (LocalLayoutDirection.current == LayoutDirection.Ltr)
    Text(
        text = text,
        style = MaterialTheme.typography.labelSmall.merge(TextStyle(fontFeatureSettings = "tnum")),
        color = LocalPlayerPalette.current.faint,
        modifier = Modifier
            .align(side)
            .graphicsLayer {
                transformOrigin = TransformOrigin(if (atStart) 0f else 1f, 0.5f)
                scaleX = scale()
                scaleY = scale()
            },
    )
}

/** Format and resolution of the song's file, such as "FLAC · 24-bit/96 kHz". */
@Composable
private fun QualityBadge(song: QueueSong?, modifier: Modifier = Modifier) {
    val graph = LocalAppGraph.current
    val palette = LocalPlayerPalette.current
    val quality by produceState<String?>(null, song?.id) {
        value = song?.let { audioQuality(graph.player.songFor(it)) }
        // A restored queue does not know the file; the library does.
        if (value == null && song != null && !song.isCompanionPreview) {
            value = runSuspendCatching { graph.library.knownSong(song.id) }.getOrNull()?.let(::audioQuality)
        }
    }
    val text = quality ?: return
    Text(
        text = text,
        style = MaterialTheme.typography.labelSmall,
        color = palette.muted,
        maxLines = 1,
        modifier = modifier
            .clip(MaterialTheme.shapes.extraSmall)
            .background(palette.content.copy(alpha = 0.12f))
            .padding(horizontal = 6.dp, vertical = 2.dp),
    )
}

private fun audioQuality(song: Song): String? {
    val depth = song.bitDepth ?: 0
    val rate = song.samplingRate ?: 0
    val bitRate = song.bitRate ?: 0
    return listOfNotNull(
        song.suffix?.takeIf { it.isNotEmpty() }?.uppercase(Locale.ROOT),
        when {
            depth > 0 && rate > 0 -> {
                val kilohertz = if (rate % 1000 == 0) "${rate / 1000}" else String.format(Locale.US, "%.1f", rate / 1000.0)
                "$depth-bit/$kilohertz kHz"
            }
            bitRate > 0 -> "$bitRate kbps"
            else -> null
        },
    ).takeIf { it.isNotEmpty() }?.joinToString(" · ")
}

/** Takes the seek bar's place for a radio stream, which has no position. */
@Composable
fun LiveProgress(modifier: Modifier = Modifier) {
    val palette = LocalPlayerPalette.current
    Column(modifier = modifier.fillMaxWidth(), horizontalAlignment = Alignment.CenterHorizontally) {
        Box(modifier = Modifier.fillMaxWidth().height(32.dp), contentAlignment = Alignment.Center) {
            Box(
                modifier = Modifier
                    .fillMaxWidth()
                    .height(7.dp)
                    .background(palette.sliderRange.copy(alpha = 0.28f), CircleShape),
            )
        }
        Row(
            modifier = Modifier.heightIn(min = 20.dp),
            horizontalArrangement = Arrangement.spacedBy(6.dp),
            verticalAlignment = Alignment.CenterVertically,
        ) {
            Box(modifier = Modifier.size(7.dp).background(LiveColor, CircleShape))
            Text(
                text = t("radios.label").uppercase(),
                style = MaterialTheme.typography.labelSmall,
                fontWeight = FontWeight.SemiBold,
                color = palette.muted,
            )
        }
    }
}

private val LiveColor = Color(0xFFFF453A)
private const val HELD_LABEL_SCALE = 1.1f

/**
 * Previous, play/pause, and next between shuffle and repeat, as one group:
 * the pressed button widens at the expense of its neighbors and gets squarer.
 * The less a button matters the lower it is, less so on a [short] screen.
 * Play/pause is round while paused; shuffle and repeat are filled and squarer
 * while on.
 */
@Composable
fun TransportControls(state: PlayerState, modifier: Modifier = Modifier, short: Boolean = false) {
    val player = LocalAppGraph.current.player
    val palette = LocalPlayerPalette.current
    val playHeight = if (short) 48.dp else 72.dp
    val skipHeight = if (short) 40.dp else 56.dp
    Row(
        modifier = modifier.fillMaxWidth(),
        horizontalArrangement = Arrangement.spacedBy(6.dp),
        verticalAlignment = Alignment.CenterVertically,
    ) {
        ModeButton(
            icon = Icons.Rounded.Shuffle,
            description = t(shuffleActionKey(state.shuffle)),
            on = state.shuffle,
            enabled = !state.isPlayingOneSong && state.hasNext,
            onClick = player::toggleShuffle,
        )
        TransportButton(
            icon = Icons.Rounded.SkipPrevious,
            description = t("player.tooltips.previous"),
            onClick = player::previous,
            enabled = state.current != null && !state.isRadio,
            share = 1f,
            height = skipHeight,
            corner = skipHeight / 2,
            container = palette.container,
            content = palette.content,
        )
        // While a song waits for audio, Pause stays: the seek bar shows the
        // wait, as on the other players.
        TransportButton(
            icon = if (state.isPlaying) Icons.Rounded.Pause else Icons.Rounded.PlayArrow,
            description = t(if (state.isPlaying) "player.tooltips.pause" else "player.tooltips.play"),
            onClick = player::togglePlayPause,
            enabled = state.hasMedia,
            share = 1.5f,
            height = playHeight,
            corner = if (state.isPlaying) playHeight / 3 else playHeight / 2,
            container = palette.playContainer,
            content = palette.playContent,
            iconSize = 40.dp,
        )
        TransportButton(
            icon = Icons.Rounded.SkipNext,
            description = t("player.tooltips.next"),
            onClick = player::next,
            enabled = state.hasNext,
            share = 1f,
            height = skipHeight,
            corner = skipHeight / 2,
            container = palette.container,
            content = palette.content,
        )
        ModeButton(
            icon = if (state.repeat == RepeatMode.One) Icons.Rounded.RepeatOne else Icons.Rounded.Repeat,
            description = t(repeatActionKey(state.repeat)),
            on = state.repeat != RepeatMode.Off,
            enabled = !state.isRadio,
            onClick = player::cycleRepeat,
        )
    }
}

/** Shuffle or repeat at an end of the group. */
@Composable
private fun RowScope.ModeButton(
    icon: ImageVector,
    description: String,
    on: Boolean,
    enabled: Boolean,
    onClick: () -> Unit,
) {
    val palette = LocalPlayerPalette.current
    val effects = MaterialTheme.motionScheme.defaultEffectsSpec<Color>()
    val container by animateColorAsState(
        targetValue = if (on) palette.container else palette.container.copy(alpha = 0f),
        animationSpec = effects,
        label = "modeContainer",
    )
    val content by animateColorAsState(
        targetValue = if (on) palette.active else palette.muted,
        animationSpec = effects,
        label = "modeContent",
    )
    TransportButton(
        icon = icon,
        description = description,
        onClick = onClick,
        enabled = enabled,
        share = 0.7f,
        height = ModeHeight,
        corner = if (on) ModeHeight * 0.3f else ModeHeight / 2,
        container = container,
        content = content,
        iconSize = 24.dp,
        checked = on,
    )
}

/**
 * One button of the group, which has [share] of its width at rest. [checked]
 * makes it one that is on or off.
 */
@Composable
private fun RowScope.TransportButton(
    icon: ImageVector,
    description: String,
    onClick: () -> Unit,
    enabled: Boolean,
    share: Float,
    height: Dp,
    corner: Dp,
    container: Color,
    content: Color,
    iconSize: Dp = 34.dp,
    checked: Boolean? = null,
) {
    val interaction = remember { MutableInteractionSource() }
    val pressed = rememberHeldPress(interaction)
    val effects = MaterialTheme.motionScheme.fastEffectsSpec<Float>()
    val width by animateFloatAsState(
        targetValue = if (pressed) share + PRESSED_SHARE else share,
        animationSpec = MaterialTheme.motionScheme.fastSpatialSpec(),
        label = "transportWidth",
    )
    val radius by animateDpAsState(
        targetValue = if (pressed) height * PRESSED_CORNER else corner,
        animationSpec = MaterialTheme.motionScheme.fastSpatialSpec(),
        label = "transportCorner",
    )
    val alpha by animateFloatAsState(
        targetValue = if (enabled) 1f else DISABLED_ALPHA,
        animationSpec = effects,
        label = "transportAlpha",
    )
    Box(
        modifier = Modifier
            .weight(width)
            .height(height)
            .graphicsLayer {
                this.alpha = alpha
                shape = RoundedCornerShape(radius.coerceAtLeast(0.dp))
                clip = true
            }
            .background(container)
            .then(
                if (checked == null) {
                    Modifier.clickable(interaction, ripple(color = content), enabled, role = Role.Button, onClick = onClick)
                } else {
                    Modifier.toggleable(checked, interaction, ripple(color = content), enabled) { onClick() }
                },
            )
            .semantics { contentDescription = description },
        contentAlignment = Alignment.Center,
    ) {
        AnimatedContent(
            targetState = icon,
            transitionSpec = {
                (fadeIn(effects) + scaleIn(effects, initialScale = 0.8f)) togetherWith
                    (fadeOut(effects) + scaleOut(effects, targetScale = 0.8f))
            },
            label = "transportIcon",
        ) { current ->
            Icon(current, contentDescription = null, tint = content, modifier = Modifier.size(iconSize))
        }
    }
}

private const val PRESSED_SHARE = 0.3f

/** Of a pressed button, as a share of its height. */
private const val PRESSED_CORNER = 0.22f

private val ModeHeight = 40.dp

/** Whether it is pressed, for at least as long as it takes to see it after a quick tap. */
@Composable
private fun rememberHeldPress(interaction: MutableInteractionSource): Boolean {
    var pressed by remember { mutableStateOf(false) }
    LaunchedEffect(interaction) {
        interaction.interactions.collectLatest {
            when (it) {
                is PressInteraction.Press -> pressed = true
                is PressInteraction.Release, is PressInteraction.Cancel -> {
                    delay(PRESS_LINGER_MS)
                    pressed = false
                }
            }
        }
    }
    return pressed
}

private const val PRESS_LINGER_MS = 100L

/** What tapping the shuffle control does next. */
fun shuffleActionKey(shuffle: Boolean): String =
    if (shuffle) "player.tooltips.shuffle.disable" else "player.tooltips.shuffle.enable"

/** What tapping the repeat control does next: off → all → one → off. */
fun repeatActionKey(repeat: RepeatMode): String = when (repeat) {
    RepeatMode.Off -> "player.tooltips.repeat.enable"
    RepeatMode.All -> "player.tooltips.repeat.enableOne"
    RepeatMode.One -> "player.tooltips.repeat.disable"
}

/** Icon button drawn in the player palette. */
@Composable
fun PlayerIconButton(
    icon: ImageVector,
    description: String,
    onClick: () -> Unit,
    modifier: Modifier = Modifier,
    enabled: Boolean = true,
    iconSize: Dp = 24.dp,
    tint: Color? = null,
) {
    val palette = LocalPlayerPalette.current
    IconButton(
        onClick = onClick,
        modifier = modifier,
        enabled = enabled,
        colors = IconButtonDefaults.iconButtonColors(
            contentColor = tint ?: palette.content,
            disabledContentColor = palette.content.copy(alpha = DISABLED_ALPHA),
        ),
    ) {
        Icon(icon, contentDescription = description, modifier = Modifier.size(iconSize))
    }
}

/**
 * A small labeled button in the player palette: outlined, or filled while
 * what it stands for is [active].
 */
@Composable
fun PlayerPill(
    icon: ImageVector,
    label: String,
    active: Boolean,
    onClick: () -> Unit,
    enabled: Boolean = true,
) {
    val palette = LocalPlayerPalette.current
    val content = when {
        !enabled -> palette.content.copy(alpha = 0.3f)
        active -> palette.content
        else -> palette.content.copy(alpha = 0.6f)
    }
    Row(
        modifier = Modifier
            .height(32.dp)
            .clip(CircleShape)
            .then(
                if (active) {
                    Modifier.background(palette.container)
                } else {
                    Modifier.border(BorderStroke(1.dp, palette.outline), CircleShape)
                },
            )
            .clickable(enabled = enabled, role = Role.Button, onClick = onClick)
            .padding(horizontal = 12.dp),
        horizontalArrangement = Arrangement.spacedBy(6.dp),
        verticalAlignment = Alignment.CenterVertically,
    ) {
        Icon(icon, contentDescription = null, tint = content, modifier = Modifier.size(14.dp))
        Text(
            text = label,
            style = MaterialTheme.typography.labelMedium,
            color = content,
            maxLines = 1,
        )
    }
}

/**
 * The volume between a quiet and a loud speaker, which give way when the bar
 * is pushed past its ends. The quiet one mutes. [visible] is false while the
 * bar is off the screen though it still exists.
 */
@Composable
fun VolumeBar(modifier: Modifier = Modifier, visible: Boolean = true) {
    val player = LocalAppGraph.current.player
    val volume by player.volume.collectAsStateWithLifecycle()
    // The volume keys change what the bar shows only for this device.
    val remote by player.remote.collectAsStateWithLifecycle()
    val local by remember { derivedStateOf { remote == null } }
    val link = LocalPlayerSheetLink.current
    val shown = local && visible
    DisposableEffect(link, shown) {
        if (shown) link.volumeBarShown()
        onDispose { if (shown) link.volumeBarHidden() }
    }
    var beforeMute by remember { mutableFloatStateOf(0.5f) }
    val level = volume.toFloat().coerceIn(0f, 1f)
    val muted = level <= 0f
    val slider = remember { PlayerSliderState() }
    val direction = if (LocalLayoutDirection.current == LayoutDirection.Rtl) -1f else 1f

    Row(
        modifier = modifier.fillMaxWidth(),
        horizontalArrangement = Arrangement.spacedBy(12.dp),
        verticalAlignment = Alignment.CenterVertically,
    ) {
        VolumeIcon(
            icon = if (muted) Icons.AutoMirrored.Rounded.VolumeOff else Icons.AutoMirrored.Rounded.VolumeMute,
            modifier = Modifier
                .graphicsLayer { translationX = slider.startOffset * direction }
                .clickable(
                    interactionSource = null,
                    indication = ripple(bounded = false, radius = 20.dp),
                    onClickLabel = t(
                        if (muted) "player.tooltips.volume.unmute" else "player.tooltips.volume.mute",
                    ),
                    role = Role.Button,
                ) {
                    if (muted) {
                        player.setVolume(beforeMute.toDouble())
                    } else {
                        beforeMute = level
                        player.setVolume(0.0)
                    }
                },
        )
        PlayerSlider(
            value = level,
            onValueChange = { player.setVolume(it.toDouble()) },
            onValueChangeFinished = { player.setVolume(it.toDouble()) },
            label = t("player.tooltips.volume.label"),
            modifier = Modifier.weight(1f),
            state = slider,
            valueText = { "${(it * 100).roundToInt()}%" },
            elastic = true,
        )
        VolumeIcon(
            icon = Icons.AutoMirrored.Rounded.VolumeUp,
            modifier = Modifier.graphicsLayer { translationX = slider.endOffset * direction },
        )
    }
}

@Composable
private fun VolumeIcon(icon: ImageVector, modifier: Modifier = Modifier) {
    Box(modifier = modifier.size(width = 20.dp, height = 32.dp), contentAlignment = Alignment.Center) {
        Icon(icon, contentDescription = null, tint = LocalPlayerPalette.current.muted, modifier = Modifier.size(20.dp))
    }
}
