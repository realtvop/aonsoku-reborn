package github.realtvop.aonsoku.ui.companion

import androidx.compose.foundation.layout.Box
import androidx.compose.foundation.layout.size
import androidx.compose.material.icons.Icons
import androidx.compose.material.icons.rounded.AddCircleOutline
import androidx.compose.material.icons.rounded.CheckCircle
import androidx.compose.material.icons.rounded.Refresh
import androidx.compose.material.icons.rounded.Stop
import androidx.compose.material.icons.rounded.WarningAmber
import androidx.compose.material3.CircularProgressIndicator
import androidx.compose.material3.Icon
import androidx.compose.material3.IconButton
import androidx.compose.material3.MaterialTheme
import androidx.compose.runtime.Composable
import androidx.compose.runtime.getValue
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.graphics.vector.ImageVector
import androidx.compose.ui.semantics.contentDescription
import androidx.compose.ui.semantics.semantics
import androidx.compose.ui.unit.Dp
import androidx.compose.ui.unit.dp
import androidx.lifecycle.compose.collectAsStateWithLifecycle
import github.realtvop.aonsoku.LocalAppGraph
import github.realtvop.aonsoku.data.companion.CompanionAddItem
import github.realtvop.aonsoku.data.companion.CompanionAddState
import github.realtvop.aonsoku.data.companion.CompanionLibrary
import github.realtvop.aonsoku.i18n.t
import github.realtvop.aonsoku.theme.StatusColors
import github.realtvop.aonsoku.ui.components.ActionItem

/** What Add to Library does now: add, stop, try again, or tell what it waits for. */
private fun CompanionLibrary.act(item: CompanionAddItem) {
    when (state.value.addState(item)) {
        CompanionAddState.Add, CompanionAddState.Failed -> add(item)
        is CompanionAddState.Working -> stop(item)
        CompanionAddState.Attention -> explainAttention(item)
        CompanionAddState.Ready -> Unit
    }
}

private val CompanionAddState.icon: ImageVector
    get() = when (this) {
        CompanionAddState.Add -> Icons.Rounded.AddCircleOutline
        is CompanionAddState.Working -> Icons.Rounded.Stop
        CompanionAddState.Ready -> Icons.Rounded.CheckCircle
        CompanionAddState.Attention -> Icons.Rounded.WarningAmber
        CompanionAddState.Failed -> Icons.Rounded.Refresh
    }

private val CompanionAddState.labelKey: String
    get() = when (this) {
        CompanionAddState.Add -> "companion.add.add"
        is CompanionAddState.Working -> "companion.add.cancel"
        CompanionAddState.Ready -> "companion.discover.inLibrary"
        CompanionAddState.Attention -> "companion.add.attention"
        CompanionAddState.Failed -> "companion.add.retry"
    }

/**
 * Add to Library: a plus, the progress (a press stops it), then a check. The
 * plus is dimmed where the server cannot add; a press says why.
 */
@Composable
fun CompanionAddButton(
    item: CompanionAddItem,
    modifier: Modifier = Modifier,
    iconSize: Dp = 20.dp,
    tint: Color = MaterialTheme.colorScheme.onSurfaceVariant,
) {
    val library = LocalAppGraph.current.companionLibrary
    val state by library.state.collectAsStateWithLifecycle()
    val add = state.addState(item)
    val label = t(add.labelKey)
    IconButton(
        onClick = { library.act(item) },
        modifier = modifier.semantics { contentDescription = label },
        enabled = add != CompanionAddState.Ready,
    ) {
        if (add is CompanionAddState.Working) {
            val progress = add.progress
            Box(contentAlignment = Alignment.Center) {
                if (progress == null) {
                    CircularProgressIndicator(Modifier.size(iconSize), color = tint, strokeWidth = 2.dp)
                } else {
                    CircularProgressIndicator(
                        progress = { progress },
                        modifier = Modifier.size(iconSize),
                        color = tint,
                        strokeWidth = 2.dp,
                    )
                }
                Icon(add.icon, contentDescription = null, tint = tint, modifier = Modifier.size(iconSize * 0.5f))
            }
        } else {
            Icon(
                imageVector = add.icon,
                contentDescription = null,
                tint = when (add) {
                    CompanionAddState.Ready -> StatusColors.Done
                    CompanionAddState.Failed -> MaterialTheme.colorScheme.error
                    CompanionAddState.Add -> if (state.canAdd) tint else tint.copy(alpha = tint.alpha * 0.5f)
                    else -> tint
                },
                modifier = Modifier.size(iconSize),
            )
        }
    }
}

/** Add to Library in a menu, with what a press does as its label. */
@Composable
fun CompanionAddAction(item: CompanionAddItem) {
    val library = LocalAppGraph.current.companionLibrary
    val state by library.state.collectAsStateWithLifecycle()
    val add = state.addState(item)
    ActionItem(
        icon = add.icon,
        label = t(add.labelKey),
        enabled = add != CompanionAddState.Ready,
        onClick = { library.act(item) },
    )
}
