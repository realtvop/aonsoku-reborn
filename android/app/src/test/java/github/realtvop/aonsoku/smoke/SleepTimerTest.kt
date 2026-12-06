package github.realtvop.aonsoku.smoke

import android.app.Application
import github.realtvop.aonsoku.sdk.generated.PlaybackStateStatus
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Rule
import org.junit.Test
import org.junit.runner.RunWith
import org.robolectric.RobolectricTestRunner
import org.robolectric.annotation.Config

/** The sleep timer on the real playback service, against the fake server. */
@RunWith(RobolectricTestRunner::class)
@Config(application = Application::class)
class SleepTimerTest {
    @get:Rule
    val world = SmokeWorld()

    private val player get() = world.graph.player

    @Test
    fun theEndOfTrackTimerStopsBeforeTheNextSongAndPlayReplaysTheCurrentOne() {
        world.signIn()
        world.waitUntil("the library to sync") { world.graph.sync.state.value.phase == "done" }
        world.waitUntil("the player to connect") { player.state.value.connected }
        val songs = world.await { world.graph.library.albumSongs("al-2").songs }
        // The song ends as soon as it has arrived.
        world.server.throttleStreams = false

        player.startEndOfTrackTimer()
        player.playSongs(songs, index = 0)

        world.waitUntil("the timer to fire") {
            player.state.value.current?.id == songs[0].id && !player.sleepTimer.value.active
        }
        val playback = world.await { world.graph.coreBridge().client.playback }
        val ended = world.await { playback.getState() }
        assertEquals(PlaybackStateStatus.Ended, ended.status)
        assertEquals(songs[0].id, ended.currentSong?.id)
        assertFalse(player.sleepTimer.value.active)

        world.server.throttleStreams = true
        player.play()
        world.waitUntil("the current song to restart") {
            val replay = world.await { playback.getState() }
            replay.currentSong?.id == songs[0].id && replay.status == PlaybackStateStatus.Playing
        }
        player.next()
        world.waitUntil("the next song") { player.state.value.current?.id == songs[1].id }
    }
}
