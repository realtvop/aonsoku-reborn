package github.realtvop.aonsoku.plugins.core

import androidx.media3.common.Player
import github.realtvop.aonsoku.sdk.generated.HostAudioPlaybackStatus
import org.junit.Assert.assertEquals
import org.junit.Test

class HostAudioPlayerAdapterTest {
    @Test
    fun cachedAutoplayReportsLoadingWhileTheReadyItemIsStillPaused() {
        assertEquals(HostAudioPlaybackStatus.Loading, coreAudioPlaybackStatus(
            Player.STATE_READY, isPlaying = false, playWhenReady = false, awaitingAutoplay = true,
        ))
        assertEquals(HostAudioPlaybackStatus.Playing, coreAudioPlaybackStatus(
            Player.STATE_READY, isPlaying = true, playWhenReady = true, awaitingAutoplay = false,
        ))
    }

    @Test
    fun remoteAutoplayReportsStartupUntilPlayingAndHonorsPause() {
        assertEquals(HostAudioPlaybackStatus.Buffering, coreAudioPlaybackStatus(
            Player.STATE_BUFFERING, isPlaying = false, playWhenReady = true, awaitingAutoplay = false,
        ))
        assertEquals(HostAudioPlaybackStatus.Loading, coreAudioPlaybackStatus(
            Player.STATE_READY, isPlaying = false, playWhenReady = true, awaitingAutoplay = false,
        ))
        assertEquals(HostAudioPlaybackStatus.Paused, coreAudioPlaybackStatus(
            Player.STATE_READY, isPlaying = false, playWhenReady = false, awaitingAutoplay = false,
        ))
    }
}
