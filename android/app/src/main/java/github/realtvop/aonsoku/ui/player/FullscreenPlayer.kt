package github.realtvop.aonsoku.ui.player

import android.content.Context
import android.content.res.Configuration
import androidx.activity.compose.PredictiveBackHandler
import androidx.compose.animation.AnimatedContent
import androidx.compose.animation.EnterTransition
import androidx.compose.animation.ExitTransition
import androidx.compose.animation.animateColorAsState
import androidx.compose.animation.core.SeekableTransitionState
import androidx.compose.animation.core.Transition
import androidx.compose.animation.core.animate
import androidx.compose.animation.core.animateDpAsState
import androidx.compose.animation.core.rememberTransition
import androidx.compose.animation.togetherWith
import androidx.compose.foundation.background
import androidx.compose.foundation.clickable
import androidx.compose.foundation.gestures.Orientation
import androidx.compose.foundation.gestures.draggable
import androidx.compose.foundation.gestures.rememberDraggableState
import androidx.compose.foundation.interaction.MutableInteractionSource
import androidx.compose.foundation.interaction.collectIsPressedAsState
import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Box
import androidx.compose.foundation.layout.BoxWithConstraints
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.Spacer
import androidx.compose.foundation.layout.WindowInsets
import androidx.compose.foundation.layout.WindowInsetsSides
import androidx.compose.foundation.layout.asPaddingValues
import androidx.compose.foundation.layout.calculateEndPadding
import androidx.compose.foundation.layout.calculateStartPadding
import androidx.compose.foundation.layout.fillMaxHeight
import androidx.compose.foundation.layout.fillMaxSize
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.height
import androidx.compose.foundation.layout.only
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.layout.safeDrawing
import androidx.compose.foundation.layout.safeDrawingPadding
import androidx.compose.foundation.layout.size
import androidx.compose.foundation.layout.width
import androidx.compose.foundation.layout.widthIn
import androidx.compose.foundation.layout.windowInsetsPadding
import androidx.compose.foundation.shape.CircleShape
import androidx.compose.foundation.shape.RoundedCornerShape
import androidx.compose.material.icons.Icons
import androidx.compose.material.icons.automirrored.rounded.QueueMusic
import androidx.compose.material.icons.rounded.Devices
import androidx.compose.material.icons.rounded.Lyrics
import androidx.compose.material3.Icon
import androidx.compose.material3.IconButton
import androidx.compose.material3.IconButtonDefaults
import androidx.compose.material3.LocalContentColor
import androidx.compose.material3.LocalMinimumInteractiveComponentSize
import androidx.compose.material3.MaterialTheme
import androidx.compose.material3.Surface
import androidx.compose.material3.Text
import androidx.compose.runtime.Composable
import androidx.compose.runtime.CompositionLocalProvider
import androidx.compose.runtime.DisposableEffect
import androidx.compose.runtime.LaunchedEffect
import androidx.compose.runtime.SideEffect
import androidx.compose.runtime.Stable
import androidx.compose.runtime.derivedStateOf
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.remember
import androidx.compose.runtime.rememberCoroutineScope
import androidx.compose.runtime.rememberUpdatedState
import androidx.compose.runtime.saveable.Saver
import androidx.compose.runtime.saveable.listSaver
import androidx.compose.runtime.saveable.rememberSaveable
import androidx.compose.runtime.setValue
import androidx.compose.runtime.snapshotFlow
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.draw.clip
import androidx.compose.ui.draw.drawBehind
import androidx.compose.ui.draw.drawWithContent
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.graphics.TransformOrigin
import androidx.compose.ui.graphics.graphicsLayer
import androidx.compose.ui.graphics.lerp
import androidx.compose.ui.graphics.vector.ImageVector
import androidx.compose.ui.input.nestedscroll.NestedScrollConnection
import androidx.compose.ui.input.nestedscroll.nestedScroll
import androidx.compose.ui.layout.layout
import androidx.compose.ui.layout.onGloballyPositioned
import androidx.compose.ui.platform.LocalConfiguration
import androidx.compose.ui.platform.LocalContext
import androidx.compose.ui.platform.LocalDensity
import androidx.compose.ui.platform.LocalLayoutDirection
import androidx.compose.ui.semantics.Role
import androidx.compose.ui.semantics.clearAndSetSemantics
import androidx.compose.ui.semantics.contentDescription
import androidx.compose.ui.semantics.selected
import androidx.compose.ui.semantics.semantics
import androidx.compose.ui.text.style.TextOverflow
import androidx.compose.ui.unit.Dp
import androidx.compose.ui.unit.dp
import github.realtvop.aonsoku.data.image.CoverArt
import github.realtvop.aonsoku.i18n.t
import github.realtvop.aonsoku.player.PlayerState
import github.realtvop.aonsoku.plugins.audio.QueueSong
import github.realtvop.aonsoku.theme.LocalSystemBarsOverride
import github.realtvop.aonsoku.ui.components.queueSongCoverArt
import github.realtvop.aonsoku.ui.navigation.BackGestureEasing
import github.realtvop.aonsoku.ui.navigation.CropShape
import github.realtvop.aonsoku.ui.overlays.LocalOverlays
import github.realtvop.aonsoku.ui.overlays.Overlay
import kotlinx.coroutines.CancellationException
import kotlinx.coroutines.flow.filterNotNull
import kotlinx.coroutines.launch

/** What the full-screen player shows above its controls. */
enum class PlayerTab { Playing, Lyrics, Queue }

/** Whether the full-screen player is open, and on which tab. */
@Stable
class FullscreenPlayerState(
    isOpen: Boolean = false,
    tab: PlayerTab = PlayerTab.Playing,
    private val defaultTab: () -> PlayerTab = { PlayerTab.Playing },
) {
    var isOpen by mutableStateOf(isOpen)
        private set

    var tab by mutableStateOf(tab)
        private set

    fun open(tab: PlayerTab = defaultTab()) {
        this.tab = tab
        isOpen = true
    }

    /** Chooses the tab that opening will show, for a player that is pulled open. */
    fun prepare() {
        if (!isOpen) tab = defaultTab()
    }

    fun close() {
        isOpen = false
    }

    fun show(tab: PlayerTab) {
        this.tab = tab
    }

    /** Shows [target], or returns to the playing view when it is already shown. */
    fun toggle(target: PlayerTab) {
        tab = if (tab == target) PlayerTab.Playing else target
    }
}

private const val LANDSCAPE_TAB_KEY = "landscape_tab"

@Composable
fun rememberFullscreenPlayerState(): FullscreenPlayerState {
    val context = LocalContext.current
    val preferences = remember(context) {
        context.getSharedPreferences("fullscreen_player", Context.MODE_PRIVATE)
    }
    val defaultTab = {
        if (context.resources.configuration.orientation == Configuration.ORIENTATION_LANDSCAPE) {
            val saved = preferences.getString(LANDSCAPE_TAB_KEY, null)
            PlayerTab.entries.firstOrNull { it.name == saved } ?: PlayerTab.Playing
        } else {
            PlayerTab.Playing
        }
    }
    val saver: Saver<FullscreenPlayerState, Any> = listSaver(
        save = { listOf(it.isOpen) },
        restore = { saved ->
            FullscreenPlayerState(
                isOpen = saved[0] as Boolean,
                tab = defaultTab(),
                defaultTab = defaultTab,
            )
        },
    )
    val state = rememberSaveable(saver = saver) { FullscreenPlayerState(defaultTab = defaultTab) }
    val isLandscape = LocalConfiguration.current.orientation == Configuration.ORIENTATION_LANDSCAPE
    val tab = state.tab
    if (state.isOpen && isLandscape) {
        LaunchedEffect(tab) {
            preferences.edit().putString(LANDSCAPE_TAB_KEY, tab.name).apply()
        }
    }
    return state
}

private val ContentMaxWidth = 560.dp
private val HandleHeight = 48.dp
private val ShortHandleHeight = 28.dp
private val DeviceChipMaxWidth = 280.dp

private val CutoutGap = 8.dp

/** Beside the cover on a low screen. */
private val SideSongRowHeight = 56.dp
private val SideCoverInset = 24.dp
private val SideCoverBottom = 8.dp
private const val SIDE_COVER_SHARE = 0.42f

/** The song's name and the controls with the volume bar need this much. */
private val SideVolumeMinHeight = 220.dp

/** With this much the play button is as high as on an upright screen. */
private val SideTallMinHeight = 248.dp
private val SideTabsTop = 4.dp

/** Screens lower than this, phones on their side, have no room for all the controls. */
private const val SHORT_SCREEN = 480
private val NoArtwork = CoverArt(emptyList())

/** How much of the time from another tab to the playing view a back gesture alone goes through. */
private const val TAB_PREVIEW_REACH = 0.2f

/** A drag released faster than this closes the player from anywhere. */
private val CloseFlingSpeed = 600.dp

/**
 * The player over the whole shell: it grows out of the mini player and shrinks
 * back into it as [PlayerMotion] says, follows a downward drag, and closes on
 * back or once nothing is loaded. Its backdrop is the theme background tinted
 * with the artwork of the song.
 */
@Composable
fun FullscreenPlayer(
    playerState: PlayerState,
    sheet: FullscreenPlayerState,
    modifier: Modifier = Modifier,
) {
    val shown = sheet.isOpen && playerState.hasMedia
    LaunchedEffect(playerState.connected, playerState.hasMedia) {
        // Nothing is loaded: starting something later must not reopen the player.
        if (playerState.connected && !playerState.hasMedia) sheet.close()
    }

    // Kept for the way out, after the queue was cleared with the player open.
    var lastLoaded by remember { mutableStateOf(playerState) }
    SideEffect { if (playerState.hasMedia) lastLoaded = playerState }
    val state = if (playerState.hasMedia) playerState else lastLoaded

    // Worked out while the player is closed too, so that it opens in its colors.
    val song = state.current?.takeIf { !state.isRadio }
    val art = if (song != null) queueSongCoverArt(song) else NoArtwork
    val songColor = rememberArtworkColor(art)
    val backdropColor = rememberBackdropColor(songColor)

    val motion = LocalPlayerMotion.current
    PlayerCoverEffect(motion, art)
    LaunchedEffect(shown) {
        // A finger that let go has already sent it there, at its own speed.
        if (motion.isOpening != shown) motion.settle(shown, hasMiniPlayer = playerState.hasMedia)
    }
    val link = LocalPlayerSheetLink.current
    LaunchedEffect(motion, link) {
        // Not on the way: turning the screen would get in the way of the motion.
        snapshotFlow { if (motion.isDocked) false else true.takeIf { motion.closed == 0f } }
            .filterNotNull()
            .collect(link::setCoversPages)
    }
    DisposableEffect(link) { onDispose { link.setCoversPages(false) } }
    if (!shown && motion.isDocked) return

    val scope = rememberCoroutineScope()
    val backdrop = animateColorAsState(
        targetValue = backdropColor,
        animationSpec = MaterialTheme.motionScheme.slowEffectsSpec<Color>(),
        label = "playerBackdrop",
    )
    val palette = rememberPlayerPalette(backdropColor)
    val tab = if (state.isRadio) PlayerTab.Playing else sheet.tab
    val configuration = LocalConfiguration.current
    val columns = configuration.fitsPlayerColumns
    // In two columns the cover is in the same place on every tab.
    SideEffect { motion.tab = if (columns) PlayerTab.Playing else tab }
    val short = configuration.screenHeightDp < SHORT_SCREEN
    val footer = remember { PlayerFooterState() }
    SideEffect {
        footer.canHide = shown && tab == PlayerTab.Lyrics &&
            (configuration.orientation == Configuration.ORIENTATION_PORTRAIT || (columns && short))
    }
    LaunchedEffect(tab, shown) { footer.reset() }
    val lyrics = rememberPlayerLyrics(song)
    val swipe = rememberTrackSwipe(state, songLabel(state))
    val tabState = remember { SeekableTransitionState(tab) }
    LaunchedEffect(tab) { tabState.animateTo(tab) }
    val previewSettle = MaterialTheme.motionScheme.defaultEffectsSpec<Float>()
    val closeFlingSpeed = with(LocalDensity.current) { CloseFlingSpeed.toPx() }

    // Back returns to the playing view first, on whose way the gesture sets out. From
    // there the gesture pulls the player down before it closes. Where the lyrics and
    // the queue are beside the playback, it is there already, and they stay for the
    // next time.
    // Either settles again when the gesture is cancelled.
    PredictiveBackHandler(enabled = shown) { progress ->
        val closing = (columns && !short) || tab == PlayerTab.Playing
        footer.show()
        try {
            progress.collect { event ->
                if (closing) {
                    motion.followBack(BackGestureEasing.transform(event.progress))
                } else {
                    tabState.seekTo(event.progress * TAB_PREVIEW_REACH, PlayerTab.Playing)
                }
            }
            if (closing) sheet.close() else sheet.show(PlayerTab.Playing)
        } catch (cancelled: CancellationException) {
            scope.launch {
                if (closing) {
                    motion.settle(open = true)
                } else {
                    animate(tabState.fraction, 0f, animationSpec = previewSettle) { value, _ ->
                        launch { tabState.seekTo(value.coerceIn(0f, 1f)) }
                    }
                    tabState.snapTo(tab)
                }
            }
            throw cancelled
        }
    }

    // The status bar icons have to be readable on the backdrop, not on the theme.
    val bars = LocalSystemBarsOverride.current
    val coversBars by remember { derivedStateOf { motion.coversTop } }
    DisposableEffect(bars, coversBars, palette.isDark) {
        if (coversBars) bars.value = palette.isDark
        onDispose { bars.value = null }
    }

    val dragState = rememberDraggableState(motion::dragBy)
    val release by rememberUpdatedState { velocity: Float ->
        val close = motion.closesAt(velocity, closeFlingSpeed)
        motion.settle(open = !close, velocity)
        if (close) sheet.close() else if (!shown) sheet.open(tab)
    }
    val lyricsShown by rememberUpdatedState(tab == PlayerTab.Lyrics)
    val pullFromTop = remember(motion, footer) {
        PullFromTop(motion, footer, canPull = { lyricsShown }, onRelease = { release(it) })
    }
    val miniColor = MaterialTheme.colorScheme.surfaceContainerHigh

    Box(modifier = modifier.fillMaxSize()) {
        Box(
            modifier = Modifier
                .fillMaxSize()
                .drawBehind { drawRect(Color.Black, alpha = motion.scrim) },
        )
        // The size of the screen all the time; only what is visible of it changes.
        Box(
            modifier = Modifier
                .fillMaxSize()
                .graphicsLayer {
                    with(motion) { shape = CropShape(surface(), corner()) }
                    clip = true
                    shadowElevation = 8.dp.toPx()
                }
                .draggable(
                    state = dragState,
                    orientation = Orientation.Vertical,
                    onDragStopped = { velocity -> release(velocity) },
                )
                .drawWithContent {
                    drawRect(lerp(backdrop.value, miniColor, motion.miniTint))
                    drawContent()
                    with(motion) {
                        drawMiniContent()
                        drawCover()
                    }
                },
        ) {
            CompositionLocalProvider(
                LocalPlayerBackdrop provides backdrop,
                LocalPlayerPalette provides palette,
                LocalContentColor provides palette.content,
                LocalTrackSwipe provides swipe,
            ) {
                Box(modifier = Modifier.fillMaxSize().playerContent(motion)) {
                    val transition = rememberTransition(tabState, label = "playerTab")
                    if (columns && short) {
                        CoverBesidePlayer(
                            state = state,
                            sheet = sheet,
                            tab = tab,
                            transition = transition,
                            lyrics = lyrics,
                            footer = footer,
                            visible = shown,
                            pullFromTop = pullFromTop,
                            onRelease = { release(it) },
                        )
                    } else if (columns) {
                        ColumnsPlayer(
                            state = state,
                            sheet = sheet,
                            tab = tab,
                            transition = transition,
                            lyrics = lyrics,
                            footer = footer,
                            visible = shown,
                            pullFromTop = pullFromTop,
                            onRelease = { release(it) },
                        )
                    } else {
                        StackedPlayer(
                            state = state,
                            sheet = sheet,
                            tab = tab,
                            transition = transition,
                            lyrics = lyrics,
                            footer = footer,
                            short = short,
                            visible = shown,
                            pullFromTop = pullFromTop,
                            onRelease = { release(it) },
                            modifier = Modifier.align(Alignment.TopCenter),
                        )
                    }
                }
            }
            if (!shown) {
                // On its way down only the player as a whole can be tapped, which
                // brings it back; its controls are no longer to be seen.
                Box(
                    modifier = Modifier
                        .fillMaxSize()
                        .clearAndSetSemantics { }
                        .clickable(interactionSource = null, indication = null) { sheet.open(tab) },
                )
            }
        }
    }
}

/** The tabs of the player above one another's place, with the controls below them. */
@Composable
private fun StackedPlayer(
    state: PlayerState,
    sheet: FullscreenPlayerState,
    tab: PlayerTab,
    transition: Transition<PlayerTab>,
    lyrics: PlayerLyrics,
    footer: PlayerFooterState,
    short: Boolean,
    visible: Boolean,
    pullFromTop: NestedScrollConnection,
    onRelease: (Float) -> Unit,
    modifier: Modifier = Modifier,
) {
    val motion = LocalPlayerMotion.current
    val overlays = LocalOverlays.current
    val tabs = rememberPlayerTabMotion(transition, motion)
    Column(
        modifier = modifier
            .safeDrawingPadding()
            .widthIn(max = ContentMaxWidth)
            .fillMaxHeight(),
        horizontalAlignment = Alignment.CenterHorizontally,
    ) {
        PlayerHandle(onClose = sheet::close)
        state.remoteDevice?.let { name ->
            RemoteDeviceChip(
                name = name,
                onClick = { overlays.show(Overlay.Devices) },
                modifier = Modifier.padding(top = 4.dp),
            )
        }
        PlayerPages(
            state = footer,
            modifier = Modifier.weight(1f).fillMaxWidth(),
            body = {
                transition.AnimatedContent(
                    // The parts of the tabs move by themselves.
                    transitionSpec = {
                        EnterTransition.None togetherWith ExitTransition.KeepUntilTransitionsFinished
                    },
                    modifier = Modifier.nestedScroll(pullFromTop),
                ) { current ->
                    CompositionLocalProvider(
                        LocalPlayerCoverSlot provides motion.slot(current),
                        LocalPlayerTabPresence provides rememberTabPresence(current, tabs),
                    ) {
                        when (current) {
                            PlayerTab.Playing -> PlayingView(state)
                            PlayerTab.Lyrics -> LyricsView(
                                state = state,
                                lyrics = lyrics,
                                footer = footer,
                                onShowPlaying = { sheet.show(PlayerTab.Playing) },
                            )
                            PlayerTab.Queue -> QueueView(
                                state = state,
                                onShowPlaying = { sheet.show(PlayerTab.Playing) },
                                onRelease = onRelease,
                                modeButtons = short,
                            )
                        }
                    }
                }
            },
            footer = {
                PlaybackControls(
                    state = state,
                    short = short,
                    shown = !short || tab != PlayerTab.Queue,
                    visible = visible && !footer.isHidden,
                )
                PlayerTabs(
                    modifier = Modifier.risesWithPlayer(5),
                    tab = tab,
                    isRadio = state.isRadio,
                    controlling = state.isRemote,
                    onToggle = sheet::toggle,
                    onDevices = { overlays.show(Overlay.Devices) },
                )
            },
        )
    }
}

/** The insets above and below; what is at the sides is left to [contentSides]. */
private val SafeHeight: WindowInsets
    @Composable get() = WindowInsets.safeDrawing.only(WindowInsetsSides.Vertical)

private class ContentSides(val start: Dp, val end: Dp)

/**
 * How far the cover, the texts and the buttons of two columns keep from the sides
 * of the window. A camera or a navigation bar there only moves what it would
 * cover: the columns are laid out over the whole window, not beside it.
 */
@Composable
private fun contentSides(): ContentSides {
    val direction = LocalLayoutDirection.current
    val safe = WindowInsets.safeDrawing.asPaddingValues()
    val start = safe.calculateStartPadding(direction)
    val end = safe.calculateEndPadding(direction)
    return ContentSides(
        start = if (start > 0.dp) start + CutoutGap else 0.dp,
        end = maxOf(PlayerInset, if (end > 0.dp) end + CutoutGap else 0.dp),
    )
}

/** The handle and, at the end of its row, the device the player controls. */
@Composable
private fun ColumnsHeader(state: PlayerState, onClose: () -> Unit, end: Dp, height: Dp = HandleHeight) {
    val overlays = LocalOverlays.current
    Box(modifier = Modifier.fillMaxWidth()) {
        PlayerHandle(onClose = onClose, height = height, modifier = Modifier.align(Alignment.Center))
        state.remoteDevice?.let { name ->
            // A low screen has no room to spare around it.
            CompositionLocalProvider(LocalMinimumInteractiveComponentSize provides Dp.Unspecified) {
                RemoteDeviceChip(
                    name = name,
                    onClick = { overlays.show(Overlay.Devices) },
                    modifier = Modifier
                        .align(Alignment.CenterEnd)
                        .padding(end = end)
                        .widthIn(max = DeviceChipMaxWidth),
                )
            }
        }
    }
}

/**
 * The player on a low screen, a phone on its side, as in Apple Music: the cover
 * stays on the left, as high as the screen allows, and the tabs change beside it.
 * The lyrics and the queue take the place of the controls, and the song's name
 * moves to the top of them.
 */
@Composable
private fun CoverBesidePlayer(
    state: PlayerState,
    sheet: FullscreenPlayerState,
    tab: PlayerTab,
    transition: Transition<PlayerTab>,
    lyrics: PlayerLyrics,
    footer: PlayerFooterState,
    visible: Boolean,
    pullFromTop: NestedScrollConnection,
    onRelease: (Float) -> Unit,
    modifier: Modifier = Modifier,
) {
    val motion = LocalPlayerMotion.current
    val overlays = LocalOverlays.current
    // The cover is the same on every tab, so there is none to fly between them.
    val tabs = rememberPlayerTabMotion(transition, motion = null)
    val song = state.current?.takeIf { !state.isRadio }
    val songRow: @Composable (QueueSong) -> Unit = { current ->
        MovingSongLine(
            modifier = Modifier
                .padding(horizontal = PlayerInset)
                .trackSwipe(LocalTrackSwipe.current)
                .clickable(interactionSource = null, indication = null) { sheet.show(PlayerTab.Playing) },
        ) {
            SongLine(state, current, Modifier.height(SideSongRowHeight), compact = true)
        }
    }
    val sides = contentSides()
    Column(modifier = modifier.fillMaxSize().windowInsetsPadding(SafeHeight)) {
        ColumnsHeader(state = state, onClose = sheet::close, end = sides.end, height = ShortHandleHeight)
        BoxWithConstraints(modifier = Modifier.weight(1f).fillMaxWidth()) {
            val side = minOf(maxHeight - SideCoverBottom, maxWidth * SIDE_COVER_SHARE).coerceAtLeast(0.dp)
            val coverStart = maxOf(SideCoverInset, sides.start)
            // What is beside the cover has the usual inset itself.
            val more = sides.end - PlayerInset
            val sideWidth = maxWidth - coverStart - side - more
            Row(modifier = Modifier.fillMaxSize()) {
                CompositionLocalProvider(LocalPlayerCoverSlot provides motion.slot(PlayerTab.Playing)) {
                    PlayerArtwork(
                        song = song,
                        paused = !state.isPlaying,
                        modifier = Modifier
                            .align(Alignment.CenterVertically)
                            .padding(start = coverStart, bottom = SideCoverBottom)
                            .size(side)
                            .trackSwipe(LocalTrackSwipe.current),
                    )
                }
                PlayerPages(
                    state = footer,
                    modifier = Modifier.weight(1f).fillMaxHeight().padding(end = more),
                    body = {
                        transition.AnimatedContent(
                            // The parts of the tabs move by themselves.
                            transitionSpec = {
                                EnterTransition.None togetherWith ExitTransition.KeepUntilTransitionsFinished
                            },
                            modifier = Modifier.nestedScroll(pullFromTop),
                        ) { current ->
                            CompositionLocalProvider(
                                LocalPlayerTabPresence provides rememberTabPresence(current, tabs),
                            ) {
                                when (current) {
                                    PlayerTab.Playing -> SideControls(state = state, song = song, visible = visible)
                                    PlayerTab.Lyrics -> LyricsView(
                                        state = state,
                                        lyrics = lyrics,
                                        footer = footer,
                                        onShowPlaying = { sheet.show(PlayerTab.Playing) },
                                        width = sideWidth,
                                        songRow = songRow,
                                    )
                                    PlayerTab.Queue -> QueueView(
                                        state = state,
                                        onShowPlaying = { sheet.show(PlayerTab.Playing) },
                                        onRelease = onRelease,
                                        modeButtons = true,
                                        songRowHeight = SideSongRowHeight,
                                        songRow = songRow,
                                    )
                                }
                            }
                        }
                    },
                    footer = {
                        PlayerTabs(
                            modifier = Modifier.risesWithPlayer(5),
                            tab = tab,
                            isRadio = state.isRadio,
                            controlling = state.isRemote,
                            onToggle = sheet::toggle,
                            onDevices = { overlays.show(Overlay.Devices) },
                            top = SideTabsTop,
                        )
                    },
                )
            }
        }
    }
}

/**
 * The song's name and the controls, spread over the height beside the cover, with
 * the volume right above the buttons for the tabs.
 */
@Composable
private fun SideControls(state: PlayerState, song: QueueSong?, visible: Boolean) {
    BoxWithConstraints(modifier = Modifier.fillMaxSize()) {
        val volume = maxHeight >= SideVolumeMinHeight
        val playHeight = if (maxHeight >= SideTallMinHeight) 72.dp else 64.dp
        Column(modifier = Modifier.fillMaxSize().padding(horizontal = PlayerInset)) {
            Spacer(Modifier.weight(1f))
            MovingSongLine(modifier = Modifier.trackSwipe(LocalTrackSwipe.current)) {
                SongLine(
                    state = state,
                    song = song,
                    modifier = Modifier.risesWithPlayer(1).height(SideSongRowHeight),
                    compact = true,
                )
            }
            Spacer(Modifier.weight(1f))
            val progress = Modifier.tabFade().risesWithPlayer(2)
            if (state.isRadio) LiveProgress(progress) else PlayerProgress(progress)
            Spacer(Modifier.weight(1f))
            TransportControls(
                state = state,
                modifier = Modifier.tabFade().risesWithPlayer(3),
                playHeight = playHeight,
            )
            Spacer(Modifier.weight(1f))
            if (volume) VolumeBar(modifier = Modifier.tabFade().risesWithPlayer(4), visible = visible)
        }
    }
}

/**
 * The playback on the left and the lyrics or the queue on the right, or the
 * playback alone. The song and its cover stay the same all the time, so the
 * cover has only the playing view's place for [PlayerMotion].
 */
@Composable
private fun ColumnsPlayer(
    state: PlayerState,
    sheet: FullscreenPlayerState,
    tab: PlayerTab,
    transition: Transition<PlayerTab>,
    lyrics: PlayerLyrics,
    footer: PlayerFooterState,
    visible: Boolean,
    pullFromTop: NestedScrollConnection,
    onRelease: (Float) -> Unit,
    modifier: Modifier = Modifier,
) {
    val motion = LocalPlayerMotion.current
    val overlays = LocalOverlays.current
    val tabs = rememberPlayerTabMotion(transition, motion = null)
    val song = state.current?.takeIf { !state.isRadio }
    val panelWidth = (LocalConfiguration.current.screenWidthDp / 2).dp
    val sides = contentSides()
    Column(modifier = modifier.fillMaxSize().windowInsetsPadding(SafeHeight)) {
        ColumnsHeader(state = state, onClose = sheet::close, end = sides.end)
        PlayerColumns(
            split = { tabs.away },
            start = maxOf(PlayerInset, sides.start),
            modifier = Modifier.weight(1f).fillMaxWidth(),
            album = { AlbumName(song) },
            cover = {
                CompositionLocalProvider(LocalPlayerCoverSlot provides motion.slot(PlayerTab.Playing)) {
                    PlayerArtwork(
                        song = song,
                        paused = !state.isPlaying,
                        modifier = Modifier.trackSwipe(LocalTrackSwipe.current),
                    )
                }
            },
            songLine = {
                SongLine(
                    state = state,
                    song = song,
                    modifier = Modifier.risesWithPlayer(1).trackSwipe(LocalTrackSwipe.current),
                )
            },
            controls = {
                Column {
                    PlaybackControls(state = state, short = false, shown = true, visible = visible)
                    PlayerTabs(
                        modifier = Modifier.risesWithPlayer(5),
                        tab = tab,
                        isRadio = state.isRadio,
                        controlling = state.isRemote,
                        onToggle = sheet::toggle,
                        onDevices = { overlays.show(Overlay.Devices) },
                    )
                }
            },
            panel = {
                transition.AnimatedContent(
                    // The parts of the panel move by themselves.
                    transitionSpec = {
                        EnterTransition.None togetherWith ExitTransition.KeepUntilTransitionsFinished
                    },
                    modifier = Modifier.padding(end = sides.end - PlayerInset).nestedScroll(pullFromTop),
                ) { current ->
                    CompositionLocalProvider(
                        LocalPlayerTabPresence provides rememberTabPresence(current, tabs),
                    ) {
                        when (current) {
                            PlayerTab.Playing -> Box(modifier = Modifier.fillMaxSize())
                            PlayerTab.Lyrics -> LyricsView(
                                state = state,
                                lyrics = lyrics,
                                footer = footer,
                                onShowPlaying = { sheet.show(PlayerTab.Playing) },
                                width = panelWidth,
                                songRow = null,
                            )
                            PlayerTab.Queue -> QueueView(
                                state = state,
                                onShowPlaying = { sheet.show(PlayerTab.Playing) },
                                onRelease = onRelease,
                                modeButtons = false,
                                songRow = null,
                            )
                        }
                    }
                }
            },
        )
    }
}

/** Puts the open player's content on the moving surface. */
private fun Modifier.playerContent(motion: PlayerMotion): Modifier =
    graphicsLayer {
        with(motion) {
            val surface = surface()
            val offset = contentOffset(surface)
            val scale = contentScale(surface)
            transformOrigin = TransformOrigin(0f, 0f)
            scaleX = scale
            scaleY = scale
            translationX = offset.x
            translationY = offset.y
            alpha = contentAlpha
        }
    }.onGloballyPositioned { motion.content = it }

/**
 * The handle at the top, which closes the player when it is tapped anywhere
 * along its row. Dragging it moves the player like dragging anything else does.
 */
@Composable
private fun PlayerHandle(onClose: () -> Unit, modifier: Modifier = Modifier, height: Dp = HandleHeight) {
    val palette = LocalPlayerPalette.current
    val interaction = remember { MutableInteractionSource() }
    val pressed by interaction.collectIsPressedAsState()
    val width by animateDpAsState(
        targetValue = if (pressed) 52.dp else 36.dp,
        animationSpec = MaterialTheme.motionScheme.fastSpatialSpec(),
        label = "playerHandleWidth",
    )
    val color by animateColorAsState(
        targetValue = palette.content.copy(alpha = if (pressed) 0.8f else 0.4f),
        animationSpec = MaterialTheme.motionScheme.fastEffectsSpec(),
        label = "playerHandleColor",
    )
    val description = t("fullscreen.close")
    Box(
        modifier = modifier
            .fillMaxWidth()
            .height(height)
            .clickable(
                interactionSource = interaction,
                indication = null,
                role = Role.Button,
                onClick = onClose,
            )
            .semantics { contentDescription = description },
        contentAlignment = Alignment.Center,
    ) {
        Box(
            modifier = Modifier
                .size(width = width, height = 4.dp)
                .clip(CircleShape)
                .background(color),
        )
    }
}

/**
 * Lyrics and queue at the ends of the controls, the selected one returning to
 * the playing view, and the devices between them. A radio stream has neither
 * lyrics nor a queue.
 */
@Composable
private fun PlayerTabs(
    tab: PlayerTab,
    isRadio: Boolean,
    controlling: Boolean,
    onToggle: (PlayerTab) -> Unit,
    onDevices: () -> Unit,
    modifier: Modifier = Modifier,
    top: Dp = 12.dp,
) {
    Row(
        // The outer icons, not their buttons, line up with the bars above.
        modifier = modifier
            .padding(top = top, bottom = 8.dp)
            .layout { measurable, constraints ->
                val outside = ((SelectedTabWidth - TabIconSize) / 2).roundToPx()
                val row = measurable.measure(constraints.copy(
                    minWidth = constraints.maxWidth + 2 * outside,
                    maxWidth = constraints.maxWidth + 2 * outside,
                ))
                layout(constraints.maxWidth, row.height) { row.place(-outside, 0) }
            },
        horizontalArrangement = Arrangement.SpaceBetween,
        verticalAlignment = Alignment.CenterVertically,
    ) {
        PlayerTabButton(
            icon = Icons.Rounded.Lyrics,
            label = t("fullscreen.lyrics"),
            selected = tab == PlayerTab.Lyrics,
            enabled = !isRadio,
            onClick = { onToggle(PlayerTab.Lyrics) },
        )
        // Lit while another device is controlled, like the web's device button.
        PlayerTabButton(
            icon = Icons.Rounded.Devices,
            label = t("settings.crossDevice.title"),
            selected = controlling,
            onClick = onDevices,
        )
        PlayerTabButton(
            icon = Icons.AutoMirrored.Rounded.QueueMusic,
            label = t("fullscreen.queue"),
            selected = tab == PlayerTab.Queue,
            enabled = !isRadio,
            onClick = { onToggle(PlayerTab.Queue) },
        )
    }
}

/** Says which device the player shows and controls; opens the devices. */
@Composable
private fun RemoteDeviceChip(name: String, onClick: () -> Unit, modifier: Modifier = Modifier) {
    val palette = LocalPlayerPalette.current
    Surface(
        onClick = onClick,
        shape = CircleShape,
        color = palette.container,
        contentColor = palette.content,
        modifier = modifier,
    ) {
        Row(
            modifier = Modifier.padding(horizontal = 14.dp, vertical = 6.dp),
            verticalAlignment = Alignment.CenterVertically,
        ) {
            Icon(Icons.Rounded.Devices, contentDescription = null, modifier = Modifier.size(16.dp))
            Spacer(Modifier.width(8.dp))
            Text(
                text = t("settings.crossDevice.playback.controllingDevice", "name" to name),
                style = MaterialTheme.typography.labelLarge,
                maxLines = 1,
                overflow = TextOverflow.Ellipsis,
            )
        }
    }
}

@Composable
private fun PlayerTabButton(
    icon: ImageVector,
    label: String,
    selected: Boolean,
    onClick: () -> Unit,
    enabled: Boolean = true,
) {
    val palette = LocalPlayerPalette.current
    val interaction = remember { MutableInteractionSource() }
    val pressed by interaction.collectIsPressedAsState()
    val spatial = MaterialTheme.motionScheme.fastSpatialSpec<Dp>()
    // The selected button is wider and less round, and gives way under the finger.
    val width by animateDpAsState(
        targetValue = if (selected) SelectedTabWidth else TabButtonSize,
        animationSpec = spatial,
        label = "playerTabWidth",
    )
    val corner by animateDpAsState(
        targetValue = when {
            pressed -> PressedTabCorner
            selected -> SelectedTabCorner
            else -> TabButtonSize / 2
        },
        animationSpec = spatial,
        label = "playerTabCorner",
    )
    val container by animateColorAsState(
        targetValue = if (selected) palette.container else palette.container.copy(alpha = 0f),
        animationSpec = MaterialTheme.motionScheme.defaultEffectsSpec(),
        label = "playerTabContainer",
    )
    // Always as wide as the selected button, so that the icons keep their places.
    Box(modifier = Modifier.width(SelectedTabWidth), contentAlignment = Alignment.Center) {
        IconButton(
            onClick = onClick,
            modifier = Modifier
                .width(width)
                .semantics { this.selected = selected },
            enabled = enabled,
            colors = IconButtonDefaults.iconButtonColors(
                containerColor = container,
                contentColor = if (selected) palette.content else palette.muted,
                disabledContentColor = palette.content.copy(alpha = 0.3f),
            ),
            interactionSource = interaction,
            shape = RoundedCornerShape(corner.coerceAtLeast(0.dp)),
        ) {
            Icon(icon, contentDescription = label, modifier = Modifier.size(TabIconSize))
        }
    }
}

private val TabButtonSize = 40.dp
private val TabIconSize = 24.dp
private val SelectedTabWidth = 56.dp
private val SelectedTabCorner = 14.dp
private val PressedTabCorner = 8.dp
