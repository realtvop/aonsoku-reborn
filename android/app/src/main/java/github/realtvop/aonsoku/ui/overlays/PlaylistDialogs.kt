package github.realtvop.aonsoku.ui.overlays

import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.PaddingValues
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.Spacer
import androidx.compose.foundation.layout.fillMaxHeight
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.layout.width
import androidx.compose.foundation.lazy.LazyColumn
import androidx.compose.foundation.lazy.rememberLazyListState
import androidx.compose.foundation.rememberScrollState
import androidx.compose.foundation.text.KeyboardOptions
import androidx.compose.foundation.text.input.TextFieldLineLimits
import androidx.compose.foundation.text.input.TextFieldState
import androidx.compose.foundation.text.input.rememberTextFieldState
import androidx.compose.foundation.verticalScroll
import androidx.compose.material3.AlertDialog
import androidx.compose.material3.Button
import androidx.compose.material3.HorizontalDivider
import androidx.compose.material3.MaterialTheme
import androidx.compose.material3.OutlinedTextField
import androidx.compose.material3.SheetState
import androidx.compose.material3.Switch
import androidx.compose.material3.Text
import androidx.compose.material3.TextButton
import androidx.compose.runtime.Composable
import androidx.compose.runtime.LaunchedEffect
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.remember
import androidx.compose.runtime.rememberCoroutineScope
import androidx.compose.runtime.saveable.rememberSaveable
import androidx.compose.runtime.setValue
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.text.input.ImeAction
import androidx.compose.ui.text.input.KeyboardCapitalization
import androidx.compose.ui.text.style.TextAlign
import androidx.compose.ui.text.style.TextOverflow
import androidx.compose.ui.unit.dp
import github.realtvop.aonsoku.LocalAppGraph
import github.realtvop.aonsoku.actions.PlaylistSettings
import github.realtvop.aonsoku.i18n.plural
import github.realtvop.aonsoku.i18n.t
import github.realtvop.aonsoku.ui.components.AppBottomSheet
import github.realtvop.aonsoku.ui.components.rememberExpandedSheetState
import kotlinx.coroutines.launch

private const val MIN_PLAYLIST_NAME_LENGTH = 2

/**
 * Height of the edit form's sheet, as a share of the room it may take: the
 * top of the screen stays clear for the toasts that report a failed save.
 */
private const val EDIT_SHEET_HEIGHT = 0.85f

private const val FIELDS_KEY = "form-fields"

/**
 * Create or edit a playlist: name, comment, and public visibility. Editing a
 * playlist whose songs the user may put in order ([canEditOrder]) also shows
 * them, loaded fresh from the server, in a large sheet; one Save sends the
 * fields and then, when it changed, the order.
 */
@Composable
fun PlaylistFormDialog(overlay: Overlay.PlaylistForm, controller: OverlayController) {
    val graph = LocalAppGraph.current
    val editing = overlay.playlist
    val nameField = rememberTextFieldState(editing?.name.orEmpty())
    val commentField = rememberTextFieldState(editing?.comment.orEmpty())
    val name = nameField.text.toString()
    val comment = commentField.text.toString()
    // New playlists are public by default, as in the web form.
    var isPublic by rememberSaveable { mutableStateOf(editing?.isPublic ?: true) }
    var submitted by rememberSaveable { mutableStateOf(false) }
    var saving by remember { mutableStateOf(false) }
    // The fields this form has saved, so a retry after a failed order does not send them again.
    var savedSettings by remember { mutableStateOf<PlaylistSettings?>(null) }
    val nameValid = name.trim().length >= MIN_PLAYLIST_NAME_LENGTH
    val scope = rememberCoroutineScope()
    val order = remember(editing) {
        editing?.takeIf { it.canEditOrder(graph.session.credentials?.username) }
            ?.let { PlaylistOrderState(graph, it.id, scope) }
    }
    LaunchedEffect(order) { order?.load() }
    val sheetState = if (order != null) rememberExpandedSheetState() else null

    fun dismissForm() {
        // The form may have been closed, and another overlay opened, while it saved.
        if (controller.current == overlay) controller.dismiss()
    }

    fun close() {
        val sheet = sheetState
        if (sheet == null) {
            dismissForm()
        } else {
            scope.launch { sheet.hide() }.invokeOnCompletion { dismissForm() }
        }
    }

    fun submit() {
        submitted = true
        if (!nameValid || saving) return
        saving = true
        // A failed request reports through a toast; the form stays open for another attempt.
        val failed = { saving = false }
        if (editing == null) {
            graph.actions.createPlaylist(
                name = name.trim(),
                comment = comment.trim(),
                isPublic = isPublic,
                onDone = controller::dismiss,
                onFailed = failed,
            )
            return
        }
        val settings = PlaylistSettings(
            name = name.trim(),
            comment = comment.trim(),
            isPublic = isPublic,
        )
        graph.actions.editPlaylist(
            id = editing.id,
            fields = settings.takeIf { it != savedSettings },
            songIds = order?.changedOrder(),
            onFieldsSaved = { savedSettings = settings },
            onDone = ::close,
            onChanged = {
                saving = false
                order?.load()
            },
            onFailed = failed,
        )
    }

    val fields: @Composable (Modifier) -> Unit = { modifier ->
        PlaylistFormFields(
            nameField = nameField,
            commentField = commentField,
            isPublic = isPublic,
            onPublicChange = { isPublic = it },
            nameError = submitted && !nameValid,
            modifier = modifier,
        )
    }

    if (order != null && sheetState != null) {
        PlaylistEditSheet(
            sheetState = sheetState,
            order = order,
            saving = saving,
            onDismiss = controller::dismiss,
            onCancel = ::close,
            onSave = ::submit,
            fields = fields,
        )
    } else {
        AlertDialog(
            onDismissRequest = controller::dismiss,
            title = {
                Text(t(if (editing == null) "playlist.form.create.title" else "playlist.form.edit.title"))
            },
            text = { fields(Modifier.verticalScroll(rememberScrollState())) },
            confirmButton = {
                Button(onClick = ::submit, enabled = !saving) {
                    Text(
                        t(
                            if (editing == null) {
                                "playlist.form.create.button"
                            } else {
                                "playlist.form.edit.button"
                            },
                        ),
                    )
                }
            },
            dismissButton = {
                TextButton(onClick = controller::dismiss) { Text(t("generic.cancel")) }
            },
        )
    }
}

/** Name, comment, and public visibility of a playlist. */
@Composable
private fun PlaylistFormFields(
    nameField: TextFieldState,
    commentField: TextFieldState,
    isPublic: Boolean,
    onPublicChange: (Boolean) -> Unit,
    nameError: Boolean,
    modifier: Modifier = Modifier,
) {
    Column(
        modifier = modifier,
        verticalArrangement = Arrangement.spacedBy(12.dp),
    ) {
        OutlinedTextField(
            state = nameField,
            modifier = Modifier.fillMaxWidth(),
            label = { Text(t("playlist.form.labels.name")) },
            lineLimits = TextFieldLineLimits.SingleLine,
            isError = nameError,
            supportingText = if (nameError) {
                { Text(t("playlist.form.validations.nameLength")) }
            } else {
                null
            },
            keyboardOptions = KeyboardOptions(
                capitalization = KeyboardCapitalization.Sentences,
                imeAction = ImeAction.Next,
            ),
        )
        OutlinedTextField(
            state = commentField,
            modifier = Modifier.fillMaxWidth(),
            label = { Text(t("playlist.form.labels.comment")) },
            supportingText = { Text(t("playlist.form.labels.commentDescription")) },
            lineLimits = TextFieldLineLimits.MultiLine(minHeightInLines = 2, maxHeightInLines = 4),
            keyboardOptions = KeyboardOptions(
                capitalization = KeyboardCapitalization.Sentences,
            ),
        )
        Row(verticalAlignment = Alignment.CenterVertically) {
            Column(modifier = Modifier.weight(1f)) {
                Text(
                    text = t("playlist.form.labels.isPublic"),
                    style = MaterialTheme.typography.bodyLarge,
                    color = MaterialTheme.colorScheme.onSurface,
                )
                Text(
                    text = t("playlist.form.labels.isPublicDescription"),
                    style = MaterialTheme.typography.bodySmall,
                )
            }
            Spacer(Modifier.width(12.dp))
            Switch(checked = isPublic, onCheckedChange = onPublicChange)
        }
    }
}

/**
 * The edit form of a playlist with songs to put in order: the fields above
 * the songs, in one column whose rows are dragged by their handles.
 */
@Composable
private fun PlaylistEditSheet(
    sheetState: SheetState,
    order: PlaylistOrderState,
    saving: Boolean,
    onDismiss: () -> Unit,
    onCancel: () -> Unit,
    onSave: () -> Unit,
    fields: @Composable (Modifier) -> Unit,
) {
    val listState = rememberLazyListState()
    val reorder = rememberPlaylistReorderState(order, listState, saving)
    val moveUp = t("generic.moveUp")
    val moveDown = t("generic.moveDown")

    AppBottomSheet(onDismissRequest = onDismiss, sheetState = sheetState) {
        Column(
            modifier = Modifier
                .fillMaxWidth()
                .fillMaxHeight(EDIT_SHEET_HEIGHT),
        ) {
            PlaylistEditBar(saving = saving, onCancel = onCancel, onSave = onSave)
            // The bar sits above the list, so a row dragged to the list's top edge scrolls it.
            LazyColumn(
                state = listState,
                modifier = Modifier
                    .fillMaxWidth()
                    .weight(1f),
                contentPadding = PaddingValues(bottom = 16.dp),
            ) {
                item(key = FIELDS_KEY, contentType = FIELDS_KEY) {
                    Column {
                        fields(Modifier.padding(horizontal = 16.dp, vertical = 8.dp))
                        HorizontalDivider(
                            modifier = Modifier.padding(top = 8.dp, bottom = 4.dp),
                            color = MaterialTheme.colorScheme.outlineVariant,
                        )
                    }
                }
                playlistOrderRows(
                    order = order,
                    reorder = reorder,
                    saving = saving,
                    moveUpLabel = moveUp,
                    moveDownLabel = moveDown,
                )
            }
        }
    }
}

/** Cancel, the form's title, and Save. */
@Composable
private fun PlaylistEditBar(saving: Boolean, onCancel: () -> Unit, onSave: () -> Unit) {
    Row(
        modifier = Modifier
            .fillMaxWidth()
            .padding(start = 4.dp, end = 16.dp, bottom = 8.dp),
        verticalAlignment = Alignment.CenterVertically,
    ) {
        TextButton(onClick = onCancel) { Text(t("generic.cancel")) }
        Text(
            text = t("playlist.form.edit.title"),
            modifier = Modifier
                .weight(1f)
                .padding(horizontal = 4.dp),
            style = MaterialTheme.typography.titleMedium,
            textAlign = TextAlign.Center,
            maxLines = 1,
            overflow = TextOverflow.Ellipsis,
        )
        Button(onClick = onSave, enabled = !saving) { Text(t("playlist.form.edit.button")) }
    }
}

@Composable
fun DeletePlaylistDialog(overlay: Overlay.DeletePlaylist, controller: OverlayController) {
    val graph = LocalAppGraph.current
    ConfirmDialog(
        title = t("playlist.form.delete.title"),
        description = t("playlist.form.delete.description"),
        onDismiss = controller::dismiss,
        onConfirm = {
            controller.dismiss()
            graph.actions.deletePlaylist(overlay.playlist.id) { overlay.onDeleted?.invoke() }
        },
    )
}

@Composable
fun RemoveFromPlaylistDialog(overlay: Overlay.RemoveFromPlaylist, controller: OverlayController) {
    val graph = LocalAppGraph.current
    ConfirmDialog(
        title = plural("playlist.form.removeSong.title", overlay.entries.size),
        description = t("playlist.form.removeSong.description"),
        onDismiss = controller::dismiss,
        onConfirm = {
            controller.dismiss()
            graph.actions.removeFromPlaylist(overlay.playlistId, overlay.entries)
        },
    )
}

/** Destructive confirmation; the buttons say "Cancel" and "Continue" unless told otherwise. */
@Composable
fun ConfirmDialog(
    title: String,
    description: String,
    onDismiss: () -> Unit,
    onConfirm: () -> Unit,
    confirmLabel: String = t("logout.dialog.confirm"),
    cancelLabel: String = t("logout.dialog.cancel"),
) {
    AlertDialog(
        onDismissRequest = onDismiss,
        title = { Text(title) },
        text = { Text(description) },
        confirmButton = {
            Button(onClick = onConfirm) { Text(confirmLabel) }
        },
        dismissButton = {
            TextButton(onClick = onDismiss) { Text(cancelLabel) }
        },
    )
}
