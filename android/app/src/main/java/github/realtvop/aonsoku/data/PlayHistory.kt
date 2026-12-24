package github.realtvop.aonsoku.data

import android.util.Log
import github.realtvop.aonsoku.data.model.Song
import github.realtvop.aonsoku.plugins.preferences.PreferencesService
import github.realtvop.aonsoku.sdk.generated.CoordinationClient
import github.realtvop.aonsoku.sdk.generated.CoordinationHistory
import github.realtvop.aonsoku.sdk.generated.CoordinationHistoryEntry
import github.realtvop.aonsoku.sdk.generated.CoordinationHistoryImport
import github.realtvop.aonsoku.sdk.generated.CoordinationHistorySong
import github.realtvop.aonsoku.sdk.generated.CoordinationReplaceHistorySongsPayload
import github.realtvop.aonsoku.sdk.generated.CoordinationSetHistoryLimitPayload
import github.realtvop.aonsoku.sdk.generated.CoreRpcClient
import github.realtvop.aonsoku.settings.SettingsRepository
import kotlinx.coroutines.CoroutineScope
import kotlinx.coroutines.Job
import kotlinx.coroutines.cancelAndJoin
import kotlinx.coroutines.flow.MutableStateFlow
import kotlinx.coroutines.flow.StateFlow
import kotlinx.coroutines.flow.asStateFlow
import kotlinx.coroutines.flow.distinctUntilChanged
import kotlinx.coroutines.flow.map
import kotlinx.coroutines.launch
import java.util.UUID

/**
 * The signed-in account's play history: songs played for at least ten
 * seconds. The core keeps the listens in the account's storage, erases them
 * with the account and syncs them over coordination when the server supports
 * it; this projects them for the app. What older versions kept in the
 * preferences joins the core's when the session starts.
 */
class PlayHistory(
    private val client: suspend () -> CoreRpcClient,
    private val preferences: PreferencesService,
    private val settings: SettingsRepository,
    private val scope: CoroutineScope,
) {
    private val _songs = MutableStateFlow<List<Song>>(emptyList())

    /** Newest first. */
    val songs: StateFlow<List<Song>> = _songs.asStateFlow()

    private var entries: List<PlayHistoryEntry> = emptyList()
        set(value) {
            field = value
            _songs.value = value.map { it.song }
        }

    /** Listens kept, on every device of the account. */
    private var limit = 0
    private var session: Job? = null

    /** The last edit sent to the core; each waits for the one before. */
    private var lastWrite: Job? = null
    private var pendingWrites = 0

    /**
     * What the core reported last. It shows once no edit is on its way, so
     * that an older state never takes back a newer edit.
     */
    private var received: CoordinationHistory? = null

    /** Follows the account's history; safe to call repeatedly. */
    fun start() {
        if (session?.isActive == true) return
        limit = settings.current.playHistoryMaxSize
        val imported = write(::importKept)
        session = scope.launch {
            launch {
                settings.state.map { it.playHistoryMaxSize }.distinctUntilChanged().collect(::keepAtMost)
            }
            imported.join()
            runSuspendCatching {
                client().coordination.watchHistory().collect {
                    received = it
                    showReceived()
                }
            }.onFailure { Log.w(TAG, "Could not watch the play history", it) }
        }
    }

    /** Stops following the account before its scope closes. */
    suspend fun stop() {
        session?.cancelAndJoin()
        session = null
        lastWrite?.join()
        received = null
        entries = emptyList()
    }

    /**
     * Drops what the preferences still hold, with the account's data. The
     * core erases its own; the account's other devices keep theirs.
     */
    suspend fun erase() = preferences.clearPlayHistory()

    /** Adds a listen of [song] that started at [startedAt] (ms). */
    fun record(song: Song, startedAt: Long) {
        val entry = PlayHistoryEntry(UUID.randomUUID().toString(), song, PlayHistoryEntry.encode(song))
        entries = (listOf(entry) + entries).take(limit)
        write { it.addHistory(CoordinationHistoryEntry(entry.eventId, startedAt, entry.json)) }
    }

    /** Puts the library's copies in the place of the previews of these IDs. */
    fun replace(copies: Map<String, Song>) {
        val replaced = entries.mapNotNull { entry ->
            copies[entry.song.id]?.let { PlayHistoryEntry(entry.eventId, it, PlayHistoryEntry.encode(it)) }
        }.associateBy { it.eventId }
        if (replaced.isEmpty()) return
        entries = entries.map { replaced[it.eventId] ?: it }
        write { core ->
            core.replaceHistorySongs(
                CoordinationReplaceHistorySongsPayload(
                    replaced.values.map { CoordinationHistorySong(it.eventId, it.json) },
                ),
            )
        }
    }

    /** Clears the history on every device of the account. */
    fun clear() {
        entries = emptyList()
        write { it.clearHistory() }
    }

    private fun keepAtMost(size: Int) {
        if (size == limit) return
        limit = size
        entries = entries.take(size)
        write { it.setHistoryLimit(CoordinationSetHistoryLimitPayload(size.toLong())) }
    }

    /** Hands the core what the preferences kept; its limit counts only for a new history. */
    private suspend fun importKept(core: CoordinationClient) {
        val kept = preferences.getPlayHistory(Int.MAX_VALUE)
        core.importHistory(
            CoordinationHistoryImport(kept.mapNotNull(PlayHistoryEntry::kept), limit.toLong()),
        )
        if (kept.isNotEmpty()) preferences.clearPlayHistory()
    }

    private fun showReceived() {
        val history = received ?: return
        if (pendingWrites > 0) return
        val known = entries.associateBy { it.eventId }
        entries = history.rpcEntries.mapNotNull { (eventId, _, json) ->
            known[eventId]?.takeIf { it.json == json } ?: PlayHistoryEntry.decode(eventId, json)
        }
        val size = history.limit.toInt()
        if (size == limit) return
        limit = size
        settings.update { it.copy(playHistoryMaxSize = size) }
    }

    /** Sends an edit that already shows; the core's state replaces it if it fails. */
    private fun write(edit: suspend (CoordinationClient) -> Unit): Job {
        val previous = lastWrite
        pendingWrites += 1
        return scope.launch {
            previous?.join()
            runSuspendCatching { edit(client().coordination) }
                .onFailure { Log.w(TAG, "Could not save the play history", it) }
            pendingWrites -= 1
            showReceived()
        }.also { lastWrite = it }
    }

    private companion object {
        const val TAG = "PlayHistory"
    }
}
