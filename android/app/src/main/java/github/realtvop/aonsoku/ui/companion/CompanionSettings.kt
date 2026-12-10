package github.realtvop.aonsoku.ui.companion

import androidx.compose.foundation.background
import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Box
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.Spacer
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.layout.size
import androidx.compose.foundation.layout.width
import androidx.compose.foundation.shape.CircleShape
import androidx.compose.material.icons.Icons
import androidx.compose.material.icons.rounded.ErrorOutline
import androidx.compose.material3.AlertDialog
import androidx.compose.material3.Button
import androidx.compose.material3.ButtonDefaults
import androidx.compose.material3.Icon
import androidx.compose.material3.LoadingIndicator
import androidx.compose.material3.LocalContentColor
import androidx.compose.material3.MaterialTheme
import androidx.compose.material3.OutlinedButton
import androidx.compose.material3.Text
import androidx.compose.material3.TextButton
import androidx.compose.runtime.Composable
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.remember
import androidx.compose.runtime.saveable.rememberSaveable
import androidx.compose.runtime.setValue
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.unit.dp
import androidx.lifecycle.compose.collectAsStateWithLifecycle
import github.realtvop.aonsoku.LocalAppGraph
import github.realtvop.aonsoku.data.companion.CompanionFailure
import github.realtvop.aonsoku.data.companion.CompanionState
import github.realtvop.aonsoku.data.companion.CompanionStatus
import github.realtvop.aonsoku.data.runSuspendCatching
import github.realtvop.aonsoku.i18n.LocalStrings
import github.realtvop.aonsoku.i18n.t
import github.realtvop.aonsoku.theme.StatusColors
import github.realtvop.aonsoku.ui.overlays.Overlay
import github.realtvop.aonsoku.ui.overlays.OverlayController
import github.realtvop.aonsoku.ui.overlays.LocalOverlays
import github.realtvop.aonsoku.ui.settings.FieldSetting
import github.realtvop.aonsoku.ui.settings.SettingRow
import github.realtvop.aonsoku.ui.settings.SettingsPage
import github.realtvop.aonsoku.ui.settings.settingsSection
import kotlinx.coroutines.launch

/**
 * The Companion Server of this device (`settings.options.companion`): its
 * address and token, then, once one is set up, its status with Test and
 * Disconnect. The connection belongs to the device, not to the account.
 */
@Composable
fun CompanionSettings() {
    val graph = LocalAppGraph.current
    val strings = LocalStrings.current
    val overlays = LocalOverlays.current
    val state by graph.companion.state.collectAsStateWithLifecycle()

    var url by rememberSaveable(state.address) { mutableStateOf(state.address.orEmpty()) }
    // The token stays out of saved instance state.
    var token by remember(state.address) { mutableStateOf("") }
    var connecting by remember { mutableStateOf(false) }
    var testing by remember { mutableStateOf(false) }

    fun connect() {
        val address = url.trim()
        if (address.isEmpty() || connecting) return
        connecting = true
        // Kept going if the page closes: the connection is the device's.
        graph.scope.launch {
            try {
                runSuspendCatching { graph.companion.connect(address, token) }
                    .onSuccess {
                        token = ""
                        graph.toaster.success(strings.t("companion.settings.saved"))
                    }
                    .onFailure { graph.toaster.error(CompanionFailure.from(it).message(strings)) }
            } finally {
                connecting = false
            }
        }
    }

    fun test() {
        testing = true
        graph.scope.launch {
            try {
                graph.companion.refresh()
            } finally {
                testing = false
            }
        }
    }

    SettingsPage(title = t("settings.options.companion")) {
        settingsSection(key = "connection") {
            item(key = "url") {
                FieldSetting(
                    title = t("companion.settings.url"),
                    value = url,
                    onValueChange = { url = it },
                    placeholder = "http://192.168.1.10:4545",
                    enabled = !connecting,
                )
            }
            item(key = "token") {
                FieldSetting(
                    title = t("companion.settings.token"),
                    value = token,
                    onValueChange = { token = it },
                    placeholder = if (state.hasToken) t("companion.admin.secretSet") else null,
                    enabled = !connecting,
                    secret = true,
                )
            }
        }
        item(key = "connect") {
            Box(
                modifier = Modifier
                    .fillMaxWidth()
                    .padding(horizontal = 16.dp)
                    .padding(bottom = 24.dp),
                contentAlignment = Alignment.CenterEnd,
            ) {
                Button(onClick = ::connect, enabled = !connecting && url.isNotBlank()) {
                    if (connecting) {
                        LoadingIndicator(modifier = Modifier.size(20.dp), color = LocalContentColor.current)
                        Spacer(Modifier.width(8.dp))
                    }
                    Text(t("companion.settings.save"))
                }
            }
        }
        if (state.isConfigured) {
            settingsSection(key = "status") {
                item(key = "status") {
                    SettingRow(
                        title = t("companion.settings.status"),
                        trailing = { StatusLabel(state) },
                    )
                }
                state.status.message(strings)?.let { message ->
                    item(key = "error") { ErrorLine(message) }
                }
            }
            item(key = "actions") {
                Row(
                    modifier = Modifier
                        .fillMaxWidth()
                        .padding(horizontal = 16.dp)
                        .padding(bottom = 24.dp),
                    horizontalArrangement = Arrangement.spacedBy(8.dp, Alignment.End),
                ) {
                    OutlinedButton(
                        onClick = ::test,
                        enabled = !testing && !connecting && state.status != CompanionStatus.Checking,
                    ) {
                        if (testing) {
                            LoadingIndicator(modifier = Modifier.size(20.dp), color = LocalContentColor.current)
                            Spacer(Modifier.width(8.dp))
                        }
                        Text(t("companion.settings.test"))
                    }
                    OutlinedButton(
                        onClick = { overlays.show(Overlay.CompanionDisconnect) },
                        enabled = !connecting,
                        colors = ButtonDefaults.outlinedButtonColors(contentColor = MaterialTheme.colorScheme.error),
                    ) {
                        Text(t("companion.settings.disconnect"))
                    }
                }
            }
        }
    }
}

/** Connected with the server's version, being checked, or not connected, after a colored dot. */
@Composable
private fun StatusLabel(state: CompanionState) {
    val (color, text) = when (state.status) {
        CompanionStatus.Connected -> StatusColors.Done to t(
            "companion.settings.connected",
            "version" to state.capabilities?.serverVersion.orEmpty(),
        )
        CompanionStatus.Checking -> StatusColors.Caution to t("companion.settings.checking")
        else -> StatusColors.Offline to t("companion.settings.failed")
    }
    Row(verticalAlignment = Alignment.CenterVertically) {
        Box(
            modifier = Modifier
                .size(8.dp)
                .background(color, CircleShape),
        )
        Spacer(Modifier.width(8.dp))
        Text(
            text = text,
            style = MaterialTheme.typography.bodyMedium,
            color = MaterialTheme.colorScheme.onSurfaceVariant,
            maxLines = 1,
        )
    }
}

@Composable
private fun ErrorLine(message: String) {
    Row(modifier = Modifier.padding(16.dp), verticalAlignment = Alignment.Top) {
        Icon(
            Icons.Rounded.ErrorOutline,
            contentDescription = null,
            tint = MaterialTheme.colorScheme.error,
            modifier = Modifier.size(20.dp),
        )
        Spacer(Modifier.width(12.dp))
        Text(
            text = message,
            style = MaterialTheme.typography.bodySmall,
            color = MaterialTheme.colorScheme.error,
        )
    }
}

/** Asks before this device forgets its Companion Server ([Overlay.CompanionDisconnect]). */
@Composable
fun CompanionDisconnectDialog(controller: OverlayController) {
    val graph = LocalAppGraph.current
    val strings = LocalStrings.current
    val address by graph.companion.address.collectAsStateWithLifecycle()
    AlertDialog(
        onDismissRequest = controller::dismiss,
        title = { Text(t("companion.settings.disconnect")) },
        text = address?.let { { Text(it) } },
        confirmButton = {
            Button(
                onClick = {
                    controller.dismiss()
                    graph.scope.launch {
                        // A station cannot go on without its server.
                        graph.companionStation.stop()
                        runSuspendCatching { graph.companion.disconnect() }
                            .onFailure { graph.toaster.error(CompanionFailure.from(it).message(strings)) }
                    }
                },
                colors = ButtonDefaults.buttonColors(
                    containerColor = MaterialTheme.colorScheme.error,
                    contentColor = MaterialTheme.colorScheme.onError,
                ),
            ) {
                Text(t("companion.settings.disconnect"))
            }
        },
        dismissButton = {
            TextButton(onClick = controller::dismiss) { Text(t("generic.cancel")) }
        },
    )
}
