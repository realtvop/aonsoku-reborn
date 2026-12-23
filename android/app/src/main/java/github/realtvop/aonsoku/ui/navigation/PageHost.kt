package github.realtvop.aonsoku.ui.navigation

import android.os.Build
import android.view.RoundedCorner
import androidx.activity.compose.PredictiveBackHandler
import androidx.compose.foundation.background
import androidx.compose.foundation.layout.Box
import androidx.compose.foundation.layout.fillMaxSize
import androidx.compose.material3.MaterialTheme
import androidx.compose.runtime.Composable
import androidx.compose.runtime.CompositionLocalProvider
import androidx.compose.runtime.DisposableEffect
import androidx.compose.runtime.LaunchedEffect
import androidx.compose.runtime.SideEffect
import androidx.compose.runtime.collectAsState
import androidx.compose.runtime.getValue
import androidx.compose.runtime.key
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.remember
import androidx.compose.runtime.saveable.SaveableStateHolder
import androidx.compose.runtime.saveable.rememberSaveableStateHolder
import androidx.compose.runtime.setValue
import androidx.compose.ui.Modifier
import androidx.compose.ui.draw.drawBehind
import androidx.compose.ui.draw.drawWithContent
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.graphics.graphicsLayer
import androidx.compose.ui.graphics.luminance
import androidx.compose.ui.input.pointer.PointerEventPass
import androidx.compose.ui.input.pointer.pointerInput
import androidx.compose.ui.layout.onGloballyPositioned
import androidx.compose.ui.layout.onSizeChanged
import androidx.compose.ui.platform.LocalDensity
import androidx.compose.ui.platform.LocalFocusManager
import androidx.compose.ui.platform.LocalView
import androidx.compose.ui.semantics.clearAndSetSemantics
import androidx.compose.ui.unit.dp
import androidx.compose.ui.unit.toSize
import androidx.lifecycle.compose.LocalLifecycleOwner
import androidx.lifecycle.viewmodel.compose.LocalViewModelStoreOwner
import androidx.navigation.NavBackStackEntry
import androidx.navigation.NavGraphBuilder
import androidx.navigation.compose.LocalOwnersProvider
import androidx.navigation.createGraph
import kotlinx.coroutines.CancellationException

/**
 * Shows the current page of [navigator] and moves between pages. Unlike a
 * `NavHost` it keeps the page below the current one composed, out of sight, so
 * that going back reveals a finished page from the first frame.
 */
@Composable
fun PageHost(
    navigator: AppNavigator,
    startDestination: Any,
    modifier: Modifier = Modifier,
    destinations: NavGraphBuilder.() -> Unit,
) {
    val controller = navigator.controller
    val stage = navigator.stage
    val lifecycleOwner = LocalLifecycleOwner.current
    val viewModelStoreOwner = checkNotNull(LocalViewModelStoreOwner.current)
    controller.setViewModelStore(viewModelStoreOwner.viewModelStore)
    controller.graph = remember(controller, startDestination) {
        controller.createGraph(startDestination = startDestination, builder = destinations)
    }
    DisposableEffect(controller, lifecycleOwner) {
        controller.setLifecycleOwner(lifecycleOwner)
        onDispose {}
    }
    DisposableEffect(stage) {
        onDispose {
            stage.stop()
            stage.pages.completeTransitions()
        }
    }

    val stack by stage.pages.backStack.collectAsState()
    val motion = stage.motion
    val shown = if (motion != null) listOf(motion.back, motion.front) else stack.takeLast(2)
    val current = if (motion?.closing == true) motion.back else shown.lastOrNull()

    StageMetricsEffect(stage)

    // Runs before the effects of a new page, which may ask for the focus.
    val focusManager = LocalFocusManager.current
    LaunchedEffect(current?.id) { focusManager.clearFocus() }

    LaunchedEffect(stack, motion) {
        if (motion == null) {
            // Closed pages have left the composition by now.
            stage.pages.completeTransitions()
        } else {
            // The back stack was changed past the navigator.
            val top = if (motion.closing) motion.back else motion.front
            if (stage.motion === motion && stage.pages.backStack.value.lastOrNull()?.id != top.id) {
                stage.stop()
            }
        }
    }

    PredictiveBackHandler(enabled = stack.size > 1) { events ->
        try {
            events.collect { stage.drag(it) }
            navigator.commitBack()
        } catch (cancelled: CancellationException) {
            stage.release()
            throw cancelled
        }
    }

    val stateHolder = rememberSaveableStateHolder()
    Box(
        modifier = modifier
            .onSizeChanged { stage.metrics = stage.metrics.copy(size = it.toSize()) }
            .onGloballyPositioned { stage.zooms.host = it },
    ) {
        shown.forEach { entry ->
            key(entry.id) {
                PageFrame(
                    stage = stage,
                    entry = entry,
                    stateHolder = stateHolder,
                    isTop = entry === shown.last(),
                    isCurrent = entry === current,
                )
            }
        }
    }
}

@Composable
private fun PageFrame(
    stage: PageStage,
    entry: NavBackStackEntry,
    stateHolder: SaveableStateHolder,
    isTop: Boolean,
    isCurrent: Boolean,
) {
    val id = entry.id
    val zoom = stage.zooms[id]
    Box(
        modifier = Modifier
            .fillMaxSize()
            .then(if (isCurrent) Modifier else Modifier.clearAndSetSemantics { })
            .drawBehind {
                val scrim = stage.motion?.takeIf { it.front.id == id }?.scrim ?: 0f
                if (scrim > 0f) drawRect(Color.Black, alpha = scrim.coerceAtMost(1f))
            }
            .graphicsLayer {
                val motion = stage.motion
                when {
                    motion?.front?.id == id -> with(motion) { placeFront() }
                    motion?.back?.id == id -> with(motion) { placeBack() }
                    // Covered, but ready to be drawn again.
                    !isTop -> alpha = 0f
                }
            }
            .background(MaterialTheme.colorScheme.background)
            .drawWithContent {
                drawContent()
                stage.motion?.takeIf { it.front.id == id }?.run { drawOverFront() }
            }
            // Touches never reach the page below, nor one that is closing.
            .pointerInput(isCurrent) {
                if (isCurrent) return@pointerInput
                awaitPointerEventScope {
                    while (true) {
                        awaitPointerEvent(PointerEventPass.Initial).changes.forEach { it.consume() }
                    }
                }
            },
    ) {
        Box(
            modifier = Modifier
                .fillMaxSize()
                .graphicsLayer {
                    alpha = stage.motion?.takeIf { it.front.id == id }?.contentAlpha() ?: 1f
                }
                .onGloballyPositioned { zoom?.page = it },
        ) {
            CompositionLocalProvider(LocalPageId provides id, LocalPageZoom provides zoom) {
                entry.LocalOwnersProvider(stateHolder) {
                    (entry.destination as PageNavigator.Destination).content(entry)
                }
            }
        }
    }
}

@Composable
private fun StageMetricsEffect(stage: PageStage) {
    val density = LocalDensity.current
    val dark = MaterialTheme.colorScheme.background.luminance() < 0.5f
    val view = LocalView.current
    var corner by remember { mutableStateOf(0) }
    LaunchedEffect(view, density) {
        if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.S) {
            corner = view.rootWindowInsets
                ?.getRoundedCorner(RoundedCorner.POSITION_TOP_LEFT)?.radius ?: 0
        }
    }
    SideEffect {
        with(density) {
            stage.metrics = StageMetrics(
                size = stage.metrics.size,
                screenCorner = corner.toFloat(),
                enteringOffset = EnteringOffset.toPx(),
                margin = ScreenMargin.toPx(),
                liftedCorner = LiftedCornerRadius.toPx(),
                scrim = if (dark) SCRIM_DARK else SCRIM_LIGHT,
            )
        }
    }
}

// Android's own values for the back animation between activities.
private val EnteringOffset = 96.dp
private val ScreenMargin = 8.dp
private const val SCRIM_DARK = 0.8f
private const val SCRIM_LIGHT = 0.2f

/** Corners of a page lifted by the zoom, on a display without rounded ones. */
private val LiftedCornerRadius = 28.dp
