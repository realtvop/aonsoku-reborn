package github.realtvop.aonsoku.ui.library

import androidx.compose.material3.Icon
import androidx.compose.material3.IconButton
import androidx.compose.material3.IconButtonDefaults
import androidx.compose.material3.MaterialTheme
import androidx.compose.runtime.Composable
import androidx.compose.ui.graphics.vector.ImageVector
import github.realtvop.aonsoku.i18n.t
import github.realtvop.aonsoku.ui.components.ChoiceItem

@Composable
internal fun LibraryFilterButton(
    icon: ImageVector,
    favoritesOnly: Boolean,
    onClick: () -> Unit,
) {
    val colors = if (favoritesOnly) {
        IconButtonDefaults.iconButtonColors(
            containerColor = MaterialTheme.colorScheme.primaryContainer,
            contentColor = MaterialTheme.colorScheme.onPrimaryContainer,
        )
    } else IconButtonDefaults.iconButtonColors()
    IconButton(onClick = onClick, colors = colors) {
        Icon(icon, contentDescription = t("album.list.filter.label"))
    }
}

@Composable
internal fun FavoritesFilterChoice(favoritesOnly: Boolean, onToggle: () -> Unit) {
    ChoiceItem(
        label = t("album.list.filter.favorites"),
        selected = favoritesOnly,
        onClick = onToggle,
    )
}
