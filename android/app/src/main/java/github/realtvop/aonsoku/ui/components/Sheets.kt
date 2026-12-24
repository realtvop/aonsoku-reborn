package github.realtvop.aonsoku.ui.components

import androidx.activity.compose.PredictiveBackHandler
import androidx.compose.animation.core.Animatable
import androidx.compose.foundation.layout.ColumnScope
import androidx.compose.material3.MaterialTheme
import androidx.compose.material3.ModalBottomSheet
import androidx.compose.material3.ModalBottomSheetProperties
import androidx.compose.material3.SheetState
import androidx.compose.material3.SheetValue
import androidx.compose.material3.rememberBottomSheetState
import androidx.compose.runtime.Composable
import androidx.compose.runtime.remember
import androidx.compose.runtime.rememberCoroutineScope
import androidx.compose.ui.Modifier
import androidx.compose.ui.graphics.graphicsLayer
import androidx.compose.ui.unit.dp
import github.realtvop.aonsoku.ui.navigation.BackGestureEasing
import kotlinx.coroutines.CancellationException
import kotlinx.coroutines.launch

/** State for a modal sheet that opens fully expanded (no half-height stop). */
@Composable
fun rememberExpandedSheetState(): SheetState = rememberBottomSheetState(
    initialValue = SheetValue.Hidden,
    enabledValues = setOf(SheetValue.Hidden, SheetValue.Expanded),
)

/**
 * The modal bottom sheet of the app. A back gesture pulls it down, the way it
 * leaves, where Material's own sheet shrinks like a page.
 */
@Composable
fun AppBottomSheet(
    onDismissRequest: () -> Unit,
    sheetState: SheetState,
    content: @Composable ColumnScope.() -> Unit,
) {
    val scope = rememberCoroutineScope()
    val back = remember { Animatable(0f) }
    val settle = MaterialTheme.motionScheme.defaultEffectsSpec<Float>()
    ModalBottomSheet(
        onDismissRequest = onDismissRequest,
        modifier = Modifier.graphicsLayer {
            translationY = back.value * minOf(size.height * BACK_PULL, BackPullMax.toPx())
        },
        sheetState = sheetState,
        properties = ModalBottomSheetProperties(shouldDismissOnBackPress = false),
    ) {
        // Inside the sheet, whose window gets the gesture.
        PredictiveBackHandler { progress ->
            try {
                progress.collect { back.snapTo(BackGestureEasing.transform(it.progress.coerceIn(0f, 1f))) }
            } catch (cancelled: CancellationException) {
                scope.launch { back.animateTo(0f, settle) }
                throw cancelled
            }
            if (sheetState.currentValue == SheetValue.Expanded && sheetState.hasPartiallyExpandedState) {
                scope.launch { back.animateTo(0f, settle) }
                scope.launch { sheetState.partialExpand() }
            } else {
                // It goes on down from where the gesture left it.
                scope.launch { sheetState.hide() }.invokeOnCompletion {
                    if (!sheetState.isVisible) onDismissRequest()
                }
            }
        }
        content()
    }
}

/** How far a back gesture pulls a sheet down, as a share of its height, and at most. */
private const val BACK_PULL = 0.35f
private val BackPullMax = 200.dp
