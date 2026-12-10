package github.realtvop.aonsoku.data.companion

import android.os.SystemClock
import github.realtvop.aonsoku.data.model.Song
import github.realtvop.aonsoku.i18n.Translations
import github.realtvop.aonsoku.player.PlayerController
import github.realtvop.aonsoku.sdk.generated.CompanionDiscoveryResult
import github.realtvop.aonsoku.sdk.generated.CompanionStationFeedback
import github.realtvop.aonsoku.sdk.generated.CompanionStationNextPayload
import github.realtvop.aonsoku.sdk.generated.CompanionStationRef
import github.realtvop.aonsoku.sdk.generated.CompanionStationSignal
import github.realtvop.aonsoku.ui.components.Toaster
import kotlinx.coroutines.CancellationException
import kotlinx.coroutines.CoroutineScope
import kotlinx.coroutines.Job
import kotlinx.coroutines.flow.MutableStateFlow
import kotlinx.coroutines.flow.StateFlow
import kotlinx.coroutines.flow.asStateFlow
import kotlinx.coroutines.flow.distinctUntilChanged
import kotlinx.coroutines.flow.map
import kotlinx.coroutines.flow.update
import kotlinx.coroutines.launch

/** The station playing on this device, and the one being started. */
data class CompanionStationState(
    /** The station playing; null when none. */
    val station: CompanionStationRef? = null,
    /** Its name, which is also the queue's source name. */
    val name: String? = null,
    /** A station whose first tracks are being fetched. */
    val starting: CompanionStationRef? = null,
) {
    fun isPlaying(result: CompanionDiscoveryResult): Boolean = station?.matches(result) == true

    fun isStarting(result: CompanionDiscoveryResult): Boolean = starting?.matches(result) == true

    private fun CompanionStationRef.matches(result: CompanionDiscoveryResult) =
        provider == result.provider && externalId == result.externalId
}

/**
 * A Companion station playing on this device, as on the web
 * (`src/companion/station-playback.ts`) and iOS (`CompanionStationStore`).
 * Its tracks are previews in the playing list; when three or fewer of them
 * are left after the current song, the next ones are fetched with what was
 * played and skipped since the last call, and appended. Playing anything
 * else ends it; two empty refills in a row stop the refills. It lives in
 * memory only, and an account change stops it.
 */
class CompanionStationPlayer(
    private val companion: CompanionRepository,
    private val player: PlayerController,
    private val toaster: Toaster,
    private val strings: () -> Translations,
    private val scope: CoroutineScope,
) {
    private val _state = MutableStateFlow(CompanionStationState())
    val state: StateFlow<CompanionStationState> = _state.asStateFlow()

    private class Active(val ref: CompanionStationRef, val name: String, var sessionId: String?) {
        /** The station's songs by song ID. */
        val tracks = HashMap<String, CompanionStationRef>()

        /** A station song has been current: the station really started. */
        var started = false
        var fetching = false
        var exhausted = 0
        val history = ArrayList<CompanionStationRef>()
        val feedback = ArrayList<CompanionStationFeedback>()
    }

    /** What the station follows of the local queue. */
    private data class Outlook(
        val connected: Boolean,
        val isRadio: Boolean,
        val currentId: String?,
        val currentDuration: Double,
        val upcomingIds: List<String>,
    )

    /** The song that was current, since when (elapsed realtime) and its length in seconds. */
    private data class Previous(val id: String?, val since: Long, val duration: Double)

    private var active: Active? = null
    private var generation = 0
    private var previous = Previous(null, 0, 0.0)
    private var startJob: Job? = null
    private var startToken = 0

    init {
        scope.launch {
            player.local
                .map { state ->
                    Outlook(
                        connected = state.connected,
                        isRadio = state.isRadio,
                        currentId = state.current?.id,
                        currentDuration = state.current?.duration ?: 0.0,
                        upcomingIds = if (state.isInUserQueue) {
                            emptyList()
                        } else {
                            state.contextSongs.drop(state.contextIndex + 1).map { it.id }
                        },
                    )
                }
                .distinctUntilChanged()
                .collect(::queueChanged)
        }
    }

    /**
     * Fetches [station]'s first tracks and plays them as a new queue, through
     * the usual replacement confirmation. Failures are shown as toasts.
     */
    fun start(station: CompanionDiscoveryResult) {
        val ref = CompanionStationRef(externalId = station.externalId, provider = station.provider)
        val name = station.title
        startJob?.cancel()
        val token = ++startToken
        _state.update { it.copy(starting = ref) }
        startJob = scope.launch {
            try {
                val next = companion.stationNext(payload(ref))
                val starting = Active(ref, name, next.sessionId)
                val songs = songs(next.tracks, starting)
                if (songs.isEmpty()) {
                    toaster.error(strings().t("companion.explore.stationEmpty"))
                    return@launch
                }
                generation++
                active = starting
                _state.update { it.copy(station = ref, name = name) }
                player.playCompanionPreviews(songs, 0, name)
            } catch (cancelled: CancellationException) {
                throw cancelled
            } catch (error: Exception) {
                val message = CompanionFailure.from(error).message(strings())
                toaster.error(strings().t("companion.explore.stationFailed", "message" to message))
            } finally {
                if (startToken == token) _state.update { it.copy(starting = null) }
            }
        }
    }

    /** Ends the station (the queue stays) and any start under way. */
    fun stop() {
        startJob?.cancel()
        startJob = null
        startToken++
        end()
        _state.update { it.copy(starting = null) }
    }

    /** The station is over; a start under way goes on. */
    private fun end() {
        generation++
        active = null
        _state.update { it.copy(station = null, name = null) }
    }

    private fun payload(
        ref: CompanionStationRef,
        sessionId: String? = null,
        history: List<CompanionStationRef> = emptyList(),
        feedback: List<CompanionStationFeedback> = emptyList(),
    ) = CompanionStationNextPayload(
        feedback = feedback,
        history = history,
        limit = PAGE,
        sessionId = sessionId,
        station = ref,
    )

    /** The playable tracks the station has not offered yet, remembered as its songs. */
    private fun songs(tracks: List<CompanionDiscoveryResult>, station: Active): List<Song> =
        stationPreviews(tracks).mapNotNull { (track, song) ->
            if (station.tracks.containsKey(song.id)) return@mapNotNull null
            station.tracks[song.id] = CompanionStationRef(externalId = track.externalId, provider = track.provider)
            song
        }

    private fun queueChanged(outlook: Outlook) {
        if (!outlook.connected) return
        val station = active
        if (outlook.isRadio) {
            // A radio stream is something else playing.
            if (station?.started == true) end()
            return
        }
        val current = outlook.currentId
        val now = SystemClock.elapsedRealtime()
        val left = previous
        if (left.id != current) previous = Previous(current, now, outlook.currentDuration)
        if (station == null) return

        // How long the song that ended was current: a short one was skipped.
        val leftId = left.id
        if (leftId != null && leftId != current) {
            station.tracks[leftId]?.let { track ->
                station.history += track
                val threshold = if (left.duration > 0) minOf(SKIP_SECONDS, left.duration / 2) else SKIP_SECONDS
                if (now - left.since < threshold * 1000) {
                    station.feedback += CompanionStationFeedback(track.externalId, track.provider, CompanionStationSignal.Skip)
                }
            }
        }
        if (current == null) return
        if (!station.tracks.containsKey(current)) {
            // Something else plays: the station has ended. Until one of its
            // songs played (a replacement still being confirmed), it waits.
            if (station.started) end()
            return
        }
        station.started = true
        val remaining = outlook.upcomingIds.count { station.tracks.containsKey(it) }
        if (remaining <= REFILL_AT && !station.fetching && station.exhausted < MAX_EMPTY_REFILLS) {
            station.fetching = true
            refill(station)
        }
    }

    private fun refill(station: Active) {
        val generation = generation
        val history = station.history.toList()
        val feedback = station.feedback.toList()
        station.history.clear()
        station.feedback.clear()
        scope.launch {
            try {
                val next = companion.stationNext(payload(station.ref, station.sessionId, history, feedback))
                if (generation != this@CompanionStationPlayer.generation || active !== station) return@launch
                station.sessionId = next.sessionId
                val songs = songs(next.tracks, station)
                station.exhausted = if (songs.isEmpty()) station.exhausted + 1 else 0
                player.appendCompanionPreviews(songs)
            } catch (cancelled: CancellationException) {
                throw cancelled
            } catch (_: Exception) {
                // Sent again with the next refill.
                if (generation == this@CompanionStationPlayer.generation && active === station) {
                    station.history.addAll(0, history)
                    station.feedback.addAll(0, feedback)
                }
            } finally {
                station.fetching = false
            }
        }
    }

    private companion object {
        const val REFILL_AT = 3
        const val PAGE = 8L
        const val MAX_EMPTY_REFILLS = 2

        /** Leaving a track before this much of it counts as a skip. */
        const val SKIP_SECONDS = 30.0
    }
}
