package github.realtvop.aonsoku.plugins.audio

import android.os.Looper
import androidx.media3.common.MediaItem
import androidx.media3.common.MediaMetadata
import androidx.media3.common.Player
import androidx.media3.common.SimpleBasePlayer
import androidx.media3.common.util.UnstableApi
import com.google.common.util.concurrent.Futures
import com.google.common.util.concurrent.ListenableFuture
import github.realtvop.aonsoku.sdk.generated.HostNowPlayingInfo
import github.realtvop.aonsoku.sdk.generated.HostSystemMediaCommand

/** Projects the Core or remote queue into the service's Media3 session. */
@UnstableApi
internal class CoreSessionPlayer(
    private val dispatch: (HostSystemMediaCommand) -> Unit,
) : SimpleBasePlayer(Looper.getMainLooper()) {
    private var info: HostNowPlayingInfo? = null
    private var localPlayIntent = false
    private var artworkData: ByteArray? = null

    fun update(info: HostNowPlayingInfo?, localPlayIntent: Boolean, artworkData: ByteArray? = null) {
        this.info = info
        this.localPlayIntent = localPlayIntent
        this.artworkData = artworkData
        invalidateState()
    }

    override fun getState(): State {
        val current = info ?: return State.Builder().build()
        val commands = Player.Commands.Builder()
            .addAll(COMMAND_GET_CURRENT_MEDIA_ITEM, COMMAND_GET_TIMELINE, COMMAND_GET_METADATA,
                COMMAND_PLAY_PAUSE, COMMAND_STOP, COMMAND_RELEASE)
            .addIf(COMMAND_SEEK_IN_CURRENT_MEDIA_ITEM, current.canSeek)
            .addIf(COMMAND_SEEK_TO_MEDIA_ITEM, current.canSeek)
            .addIf(COMMAND_SEEK_TO_NEXT, current.canNext)
            .addIf(COMMAND_SEEK_TO_NEXT_MEDIA_ITEM, current.canNext)
            .addIf(COMMAND_SEEK_TO_PREVIOUS, current.canPrevious)
            .addIf(COMMAND_SEEK_TO_PREVIOUS_MEDIA_ITEM, current.canPrevious)
            .build()
        val item = MediaItem.Builder().setMediaId(current.songId)
            .setMediaMetadata(MediaMetadata.Builder()
                .setTitle(current.title).setArtist(current.artist).setAlbumTitle(current.album)
                .setArtworkData(artworkData, MediaMetadata.PICTURE_TYPE_FRONT_COVER).build())
            .build()
        val playlist = listOf(MediaItemData.Builder(current.songId)
            .setMediaItem(item)
            .setIsSeekable(current.canSeek)
            .setDurationUs((current.durationSec.coerceAtLeast(0.0) * 1_000_000).toLong())
            .build())
        val buffering = (localPlayIntent && !current.isPlaying) ||
            (current.isPlaying && current.playbackRate <= 0.0)
        return State.Builder()
            .setAvailableCommands(commands)
            .setPlaylist(playlist)
            .setCurrentMediaItemIndex(0)
            .setContentPositionMs((current.positionSec.coerceAtLeast(0.0) * 1_000).toLong())
            .setPlaybackState(if (buffering) STATE_BUFFERING else STATE_READY)
            .setPlayWhenReady(current.isPlaying || localPlayIntent, PLAY_WHEN_READY_CHANGE_REASON_USER_REQUEST)
            .build()
    }

    override fun handleSetPlayWhenReady(playWhenReady: Boolean): ListenableFuture<*> =
        send(if (playWhenReady) HostSystemMediaCommand.Play else HostSystemMediaCommand.Pause)

    override fun handleStop(): ListenableFuture<*> = send(HostSystemMediaCommand.Stop)

    // Releases only this projection; the core or remote playback goes on.
    override fun handleRelease(): ListenableFuture<*> = Futures.immediateVoidFuture()

    override fun handleSeek(mediaItemIndex: Int, positionMs: Long, seekCommand: Int): ListenableFuture<*> =
        send(when (seekCommand) {
            COMMAND_SEEK_TO_NEXT, COMMAND_SEEK_TO_NEXT_MEDIA_ITEM -> HostSystemMediaCommand.Next
            COMMAND_SEEK_TO_PREVIOUS, COMMAND_SEEK_TO_PREVIOUS_MEDIA_ITEM -> HostSystemMediaCommand.Previous
            else -> HostSystemMediaCommand.Seek(positionMs.coerceAtLeast(0) / 1_000.0)
        })

    private fun send(command: HostSystemMediaCommand): ListenableFuture<*> {
        dispatch(command)
        return Futures.immediateVoidFuture()
    }
}
