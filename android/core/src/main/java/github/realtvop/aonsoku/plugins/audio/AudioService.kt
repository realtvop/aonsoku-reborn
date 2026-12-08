package github.realtvop.aonsoku.plugins.audio

import kotlinx.coroutines.flow.SharedFlow
import kotlinx.coroutines.flow.StateFlow

data class AudioPlaybackSnapshot(
    val state: String = "idle",
    val songId: String? = null,
    val currentTimeSeconds: Double = 0.0,
    val durationSeconds: Double = 0.0,
    val bufferedTimeSeconds: Double = 0.0,
    val isPlaying: Boolean = false,
    val isBuffering: Boolean = false,
    /**
     * The player means to play. ExoPlayer turns [isPlaying] false while it
     * waits for audio; this stays true then, until playback is paused.
     */
    val playWhenReady: Boolean = false,
    val volume: Double = 0.0,
    /** Set while an internet radio station is playing instead of the queue. */
    val radioId: String? = null,
)

data class AudioQueueSnapshot(
    val contextSongs: List<QueueSong> = emptyList(),
    val currentIndex: Int = 0,
    val sourceId: QueueSourceId? = null,
    val sourceName: String? = null,
    val userQueue: List<QueueSong> = emptyList(),
    val isInUserQueue: Boolean = false,
    val playedUserQueueHistory: List<QueueSong> = emptyList(),
    val isShuffleActive: Boolean = false,
    val repeatMode: String = "off",
    val currentSong: QueueSong? = null,
)

sealed interface AudioCommand {
    data object Play : AudioCommand
    data object Pause : AudioCommand
    data object TogglePlayPause : AudioCommand
    data object Stop : AudioCommand
    data object Next : AudioCommand
    data object Previous : AudioCommand
    data class Seek(val positionSeconds: Double) : AudioCommand
    data class SetVolume(val value: Double) : AudioCommand
    data class SetShuffle(val enabled: Boolean) : AudioCommand
    data class SetRepeat(val mode: String) : AudioCommand
    data class SetSleepTimer(val seconds: Double, val mode: String) : AudioCommand
    data object CancelSleepTimer : AudioCommand
    data class SetContextQueue(
        val songs: List<QueueSong>,
        val currentIndex: Int,
        val autoplay: Boolean,
        val startTime: Double?,
        val sourceId: QueueSourceId?,
        val sourceName: String?,
        val repeatMode: String?,
    ) : AudioCommand
    data class UpdateContextQueue(val songs: List<QueueSong>, val currentIndex: Int) : AudioCommand
    data class ReorderContextQueue(val fromIndex: Int, val toIndex: Int) : AudioCommand
    data class AddToUserQueue(val songs: List<QueueSong>, val position: String) : AudioCommand
    data class RemoveFromUserQueue(val indices: List<Int>) : AudioCommand
    data object ClearUserQueue : AudioCommand
    data class PlayAtIndex(val index: Int, val startTime: Double?) : AudioCommand

    /** Jump to the song at [index] of the user queue. */
    data class PlayUserQueueAt(val index: Int) : AudioCommand
    data class ReorderUserQueue(val fromIndex: Int, val toIndex: Int) : AudioCommand
    /** Replace the queue with a single internet radio stream. */
    data class PlayRadio(
        val radioId: String,
        val name: String,
        val streamUrl: String,
        /** Secondary line for the system media surface (for example "Radio"). */
        val subtitle: String,
    ) : AudioCommand

    /** Stop playback and drop the queue, the radio stream, and persisted state. */
    data object ClearPlayback : AudioCommand
}

sealed interface AudioCommandResult {
    data object Success : AudioCommandResult
    data class Failure(val code: String, val message: String) : AudioCommandResult
}

sealed interface AudioEvent {
    data class PlaybackStateChanged(val snapshot: AudioPlaybackSnapshot) : AudioEvent
    data class Progress(val snapshot: AudioPlaybackSnapshot) : AudioEvent
    data class BufferingChanged(val snapshot: AudioPlaybackSnapshot) : AudioEvent
    data class DurationChanged(val snapshot: AudioPlaybackSnapshot) : AudioEvent
    data class Ended(val reason: String, val snapshot: AudioPlaybackSnapshot) : AudioEvent
    data class RemoteCommand(val command: String, val position: Double?) : AudioEvent
    data class SleepTimerFired(val reason: String, val snapshot: AudioPlaybackSnapshot) : AudioEvent
    data class Error(val code: String, val message: String, val snapshot: AudioPlaybackSnapshot) : AudioEvent
    data class SystemVolumeChanged(val volume: Double) : AudioEvent
    data class RouteChanged(val reason: String) : AudioEvent
}

/**
 * Typed boundary of the Media3 service, which plays internet radio and
 * projects the core's playback into the system media surfaces. Songs, the
 * queue, handoff and scrobbling belong to the core. Implementations
 * serialize player mutations on the Android main thread.
 */
interface AudioService {
    val playbackState: StateFlow<AudioPlaybackSnapshot>
    val events: SharedFlow<AudioEvent>

    suspend fun execute(command: AudioCommand): AudioCommandResult
    fun requestAudioFocus(): Boolean
    fun getSystemVolume(): Double
    fun setSystemVolume(value: Double): Double
    fun getSleepTimerRemaining(): Double

    /** "duration" or "endOfTrack"; only meaningful while a timer is pending. */
    fun getSleepTimerMode(): String

    /** Whether the current item is liked, shown on the system media surface. */
    fun setLikeActive(active: Boolean)
}
