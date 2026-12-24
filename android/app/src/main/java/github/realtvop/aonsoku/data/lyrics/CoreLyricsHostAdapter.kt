package github.realtvop.aonsoku.data.lyrics

import github.realtvop.aonsoku.data.api.SubsonicJson
import github.realtvop.aonsoku.plugins.data.LibraryService
import github.realtvop.aonsoku.sdk.generated.HostLyricsClearSongDataPayload
import github.realtvop.aonsoku.sdk.generated.HostLyricsGetCachedTextPayload
import github.realtvop.aonsoku.sdk.generated.HostLyricsGetCachedTextSuccess
import github.realtvop.aonsoku.sdk.generated.HostLyricsGetChoicePayload
import github.realtvop.aonsoku.sdk.generated.HostLyricsGetChoiceSuccess
import github.realtvop.aonsoku.sdk.generated.HostLyricsGetStructuredPayload
import github.realtvop.aonsoku.sdk.generated.HostLyricsGetStructuredSuccessItem
import github.realtvop.aonsoku.sdk.generated.HostLyricsGetStructuredSuccessItemLineItem
import github.realtvop.aonsoku.sdk.generated.HostLyricsSaveCachedTextPayload
import github.realtvop.aonsoku.sdk.generated.HostLyricsSaveChoiceError
import github.realtvop.aonsoku.sdk.generated.HostLyricsSaveChoiceErrorException
import github.realtvop.aonsoku.sdk.generated.HostLyricsSaveChoicePayload
import github.realtvop.aonsoku.sdk.generated.HostLyricsSaveStructuredPayload
import github.realtvop.aonsoku.sdk.generated.HostLyricsService
import github.realtvop.aonsoku.settings.SelectedCustomLyrics
import github.realtvop.aonsoku.settings.SettingsRepository
import kotlinx.coroutines.CancellationException
import kotlinx.coroutines.sync.Mutex
import kotlinx.coroutines.sync.withLock
import kotlin.math.roundToLong

/** Retains Android's Room lyrics rows, choice preferences, and on-disk lyrics bodies. */
class CoreLyricsHostAdapter(
    private val library: LibraryService,
    private val store: LyricsStore,
    private val settings: SettingsRepository,
    private val owner: () -> Long?,
) : HostLyricsService {
    private val storage = Mutex()

    private suspend fun <T> withOwner(operation: suspend () -> T): T {
        val revision = checkNotNull(owner()) { "No admitted lyrics account" }
        return storage.withLock {
            check(owner() == revision) { "Lyrics account changed" }
            operation()
        }
    }

    internal suspend fun drain() = storage.withLock {}

    override suspend fun getStructured(payload: HostLyricsGetStructuredPayload): List<HostLyricsGetStructuredSuccessItem> = withOwner {
        library.getLyrics(payload.songId)?.let { row ->
            SubsonicJson.decodeList<StructuredLyrics>(row.content).map { track ->
                HostLyricsGetStructuredSuccessItem(track.lang, track.line.map { line ->
                    val start = line.start?.let { start ->
                        if (track.offset == 0L) start.coerceIn(-MAX_MILLISECONDS, MAX_MILLISECONDS)
                        else (start.toDouble() + track.offset).coerceIn(0.0, MAX_MILLISECONDS.toDouble()).toLong()
                    }
                    HostLyricsGetStructuredSuccessItemLineItem(start, line.value)
                }, track.synced)
            }
        }.orEmpty()
    }

    override suspend fun saveStructured(payload: HostLyricsSaveStructuredPayload) = withOwner {
        val content = SubsonicJson.encodeList(payload.tracks)
        library.storeLyrics(payload.songId, content, payload.tracks.firstOrNull()?.synced == true)
    }

    override suspend fun getCachedText(payload: HostLyricsGetCachedTextPayload): HostLyricsGetCachedTextSuccess? = withOwner {
        store.cachedText(payload.songKey, payload.cacheKey)?.let { HostLyricsGetCachedTextSuccess(it.romaji, it.title, it.value) }
    }

    override suspend fun saveCachedText(payload: HostLyricsSaveCachedTextPayload) = withOwner {
        store.saveCachedText(payload.songKey, payload.cacheKey, LyricsText(payload.text.value, payload.text.romaji, payload.text.title))
    }

    override suspend fun clearSongData(payload: HostLyricsClearSongDataPayload) = withOwner {
        library.deleteLyrics(payload.songId)
        store.clearCachedText(payload.songKey)
    }

    override suspend fun getChoice(payload: HostLyricsGetChoicePayload): HostLyricsGetChoiceSuccess? = withOwner {
        val selected = settings.current.lyrics.selected[payload.songKey] ?: return@withOwner null
        val key = selected.key.takeIf { it.isNotEmpty() }
        val body = key?.let { store.choice(payload.songKey) }
        HostLyricsGetChoiceSuccess(
            body?.let { HostLyricsGetCachedTextSuccess(it.romaji, selected.title, it.value) },
            key, selected.disabled, (selected.offset * 1_000).roundToLong(), 0,
        )
    }

    override suspend fun saveChoice(payload: HostLyricsSaveChoicePayload) = withOwner {
        try {
            val before = settings.current.lyrics.selected
            val next = LinkedHashMap(before)
            val previous = next.remove(payload.songKey)
            val choice = payload.choice
            if (choice != null) {
                val body = choice.customBody
                if (body != null) store.saveChoice(payload.songKey, body.value, body.romaji)
                else if (choice.customKey == null || choice.customKey != previous?.key) {
                    store.deleteChoices(listOf(payload.songKey))
                }
                val metadata = previous?.takeIf { it.key == choice.customKey } ?: SelectedCustomLyrics()
                next[payload.songKey] = metadata.copy(
                    key = choice.customKey.orEmpty(),
                    disabled = choice.disabled,
                    offset = choice.offsetMs / 1_000.0,
                    hasRomaji = !body?.romaji.isNullOrBlank(),
                )
            }
            val limit = payload.maxChoices.coerceIn(0, LyricsRepository.MAX_CHOICES.toLong()).toInt()
            val kept = next.entries.toList().takeLast(limit).associate { it.key to it.value }
            store.deleteChoices(before.keys - kept.keys)
            settings.update { it.copy(lyrics = it.lyrics.copy(selected = kept)) }
        } catch (cancelled: CancellationException) {
            throw cancelled
        } catch (_: Exception) {
            throw HostLyricsSaveChoiceErrorException(HostLyricsSaveChoiceError.LyricsError("Could not save lyrics choice"))
        }
    }

    internal suspend fun clearCache() = withOwner { store.clearCache() }

    internal suspend fun legacyCachedText(song: LyricsSong, variant: String) = withOwner { store.cached(song, variant) }

    internal suspend fun clearAccount() = storage.withLock {
        library.clearLyrics()
        store.clearAccount()
        settings.update { it.copy(lyrics = it.lyrics.copy(selected = emptyMap())) }
    }

    private companion object {
        const val MAX_MILLISECONDS = 9_007_199_254_740_991L
    }
}
