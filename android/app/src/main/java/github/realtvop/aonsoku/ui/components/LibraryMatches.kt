package github.realtvop.aonsoku.ui.components

import androidx.compose.runtime.Composable
import androidx.compose.runtime.State
import androidx.compose.runtime.produceState
import github.realtvop.aonsoku.LocalAppGraph
import github.realtvop.aonsoku.data.LibraryRepository
import github.realtvop.aonsoku.data.runSuspendCatching

/**
 * The ids the library finds for [query], also by pinyin or romaji, for a page
 * that filters by name what it already shows.
 */
@Composable
fun rememberLibraryMatches(
    query: String,
    find: suspend LibraryRepository.(String) -> Set<String>,
): State<Set<String>> {
    val library = LocalAppGraph.current.library
    val text = query.trim()
    return produceState(emptySet(), library, text) {
        value = if (text.isEmpty()) {
            emptySet()
        } else {
            runSuspendCatching { library.find(text) }.getOrDefault(emptySet())
        }
    }
}
