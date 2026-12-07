package github.realtvop.aonsoku.smoke

import android.app.Application
import android.content.ComponentName
import android.content.Intent
import android.content.Context
import android.media.AudioManager
import github.realtvop.aonsoku.sdk.generated.PlaybackSetVolumePayload
import androidx.media3.common.Player
import androidx.media3.session.MediaController
import androidx.media3.session.SessionToken
import github.realtvop.aonsoku.data.coordination.CoordinationJson
import github.realtvop.aonsoku.data.model.Radio
import github.realtvop.aonsoku.player.QueueSource
import github.realtvop.aonsoku.plugins.audio.AudioCacheSource
import github.realtvop.aonsoku.plugins.audio.AudioCacheUtils
import github.realtvop.aonsoku.plugins.audio.PlaybackService
import github.realtvop.aonsoku.sdk.generated.DownloadPriority
import github.realtvop.aonsoku.sdk.generated.OfflineGetCachedSongPayload
import github.realtvop.aonsoku.sdk.generated.PlaybackApplyHandoffSnapshotPayload
import github.realtvop.aonsoku.sdk.generated.PlaybackSnapshot
import github.realtvop.aonsoku.sdk.generated.PlaybackStateStatus
import github.realtvop.aonsoku.sdk.generated.PlaybackSourceMode
import github.realtvop.aonsoku.sdk.generated.RemoteCommand
import github.realtvop.aonsoku.settings.ReplayGainSettings
import java.io.File
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertNull
import org.junit.Assert.assertTrue
import kotlinx.coroutines.async
import kotlinx.coroutines.coroutineScope
import org.junit.Rule
import org.junit.Test
import org.junit.runner.RunWith
import org.robolectric.RobolectricTestRunner
import org.robolectric.Shadows.shadowOf
import org.robolectric.annotation.Config

/** Uses the packaged QuickJS runtime with the Android host ports and loopback servers. */
@RunWith(RobolectricTestRunner::class)
@Config(application = Application::class)
class CoreMediaCutoverTest {
    @get:Rule
    val world = SmokeWorld()

    private val graph get() = world.graph

    @Test
    fun remotePlayAtIndexKeepsDuplicateContextEntries() {
        world.signIn()
        val (first, second) = world.await { graph.library.albumSongs("al-2").songs }
        val requested = listOf(first.id, first.id, second.id)

        world.await { graph.player.executeCoreRemote(RemoteCommand.PlayAtIndex(index = 1, songIds = requested)) }

        val context = world.await { graph.accountClient().queue.getState() }.contextQueue
        assertEquals(requested, context.songs.map { it.id })
        assertEquals(1L, context.currentIndex)
        assertEquals(first.id, world.await { graph.accountClient().playback.getState() }.currentSong?.id)

        val snapshot = CoordinationJson.decodeFromString(
            PlaybackSnapshot.serializer(),
            FakeCoordinationServer.snapshot(first.id, requested, progress = 0.0, playing = false).toString(),
        )
        assertEquals(listOf(first.id, second.id), world.await { graph.player.handoffSongs(snapshot) }.map { it.id })
    }

    @Test
    fun media3ControllerRoutesNextPreviousPlayPauseAndSeekThroughCore() {
        world.server.throttleStreams = false
        world.signIn()
        world.waitUntil("player observation") { graph.player.state.value.connected }
        val songs = world.await { graph.library.albumSongs("al-2").songs }
        val playback = world.await { graph.accountClient().playback }
        val ids = songs.map { it.id }
        val snapshot = CoordinationJson.decodeFromString(
            PlaybackSnapshot.serializer(),
            FakeCoordinationServer.snapshot(ids.first(), ids, progress = 0.0, playing = false).toString(),
        )
        world.await {
            playback.applyHandoffSnapshot(PlaybackApplyHandoffSnapshotPayload(null, snapshot, graph.player.handoffSongs(snapshot)))
        }

        val token = SessionToken(graph.application, ComponentName(graph.application, PlaybackService::class.java))
        val future = MediaController.Builder(graph.application, token).buildAsync()
        try {
            world.waitUntil("Media3 connection") { future.isDone }
            val controller = future.get()
            world.waitUntil("Core metadata and commands in Media3") {
                controller.currentMediaItem?.mediaId == songs.first().id &&
                    controller.isCommandAvailable(Player.COMMAND_SEEK_TO_NEXT)
            }
            world.waitUntil("native artwork in Media3") {
                controller.mediaMetadata.artworkData?.isNotEmpty() == true
            }
            controller.seekToNext()
            world.waitUntil("Media3 Next") { world.await { playback.getState() }.currentSong?.id == songs[1].id }
            world.waitUntil("second song in Media3") { controller.currentMediaItem?.mediaId == songs[1].id }
            controller.seekToPrevious()
            world.waitUntil("Media3 Previous") { world.await { playback.getState() }.currentSong?.id == songs[0].id }
            world.waitUntil("first song ready in Media3") {
                controller.currentMediaItem?.mediaId == ids.first() &&
                    controller.isCommandAvailable(Player.COMMAND_SEEK_IN_CURRENT_MEDIA_ITEM)
            }
            controller.seekTo(1_000)
            world.waitUntil("Media3 Seek") { world.await { playback.getState() }.positionSec >= 0.99 }
            controller.play()
            world.waitUntil("Media3 Play") { world.await { playback.getState() }.status == PlaybackStateStatus.Playing }
            controller.pause()
            world.waitUntil("Media3 Pause") { world.await { playback.getState() }.status == PlaybackStateStatus.Paused }
        } finally {
            MediaController.releaseFuture(future)
        }
    }

    @Test
    fun bufferingRetainsForegroundAndTaskRemovalDoesNotStopPreparation() {
        world.server.streamBodyDelayMillis = 5_000
        world.signIn()
        world.waitUntil("player observation") { graph.player.state.value.connected }
        val songs = world.await { graph.library.albumSongs("al-2").songs }
        val client = world.await { graph.accountClient().playback }
        graph.player.playSongs(songs, 0, source = QueueSource.album("al-2"))
        world.waitUntil("Core buffering") { world.await { client.getState() }.status == PlaybackStateStatus.Buffering }
        val service = graph.services.audioService() as PlaybackService
        val shadow = shadowOf(service)
        assertTrue(shadow.isLastForegroundNotificationAttached)
        assertFalse(shadow.isForegroundStopped)
        service.onTaskRemoved(null)
        assertFalse(shadow.isStoppedBySelf)
        world.await { client.pause() }
        world.waitUntil("foreground release on pause") { shadow.isForegroundStopped }
    }

    @Test
    fun notificationCommandsReachTheControlledDeviceThroughCoreCoordination() {
        world.signIn()
        val client = world.await { graph.coreBridge().client }
        world.await { graph.coordination.connect(world.coordination.url, world.server.url, "Phone") }
        val id = "so-al-1-1"
        world.coordination.addDevice("desk", "Desk")
        world.coordination.devicesChanged()
        world.coordination.projection("desk", FakeCoordinationServer.snapshot(id, listOf(id)))
        world.waitUntil("the core projection") { graph.coordination.state.value.snapshots["desk"] != null }

        graph.coordination.enterRemoteControl("desk")
        world.waitUntil("control session") { world.coordination.receivedOfType("control_session_begin").isNotEmpty() }
        world.await {
            val service = graph.services.audioService() as PlaybackService
            service.onStartCommand(Intent(PlaybackService.ACTION_SKIP_NEXT), 0, 1)
        }
        world.waitUntil("the core command to be sent") { world.coordination.receivedOfType("command").isNotEmpty() }
        val sent = world.coordination.receivedOfType("command").single()
        assertEquals("desk", sent.getString("targetDeviceId"))
        assertEquals("next", sent.getJSONObject("command").getString("type"))
        assertEquals(id, world.await { client.coordination.getState() }.deviceSnapshots["desk"]?.snapshot?.songId)
        assertNull(world.await { client.playback.getState() }.currentSong)
    }

    @Test
    fun concurrentDeviceRequestsShareTheRefreshAfterAnUnauthorizedResponse() {
        world.signIn()
        world.await { graph.coordination.connect(world.coordination.url, world.server.url, "Phone") }
        world.waitUntil("first device refresh") { graph.coordination.state.value.devices.isNotEmpty() }
        val coordination = world.await { graph.coreBridge().client.coordination }
        world.coordination.requests.clear()
        world.coordination.invalidateAccessToken()

        world.await {
            coroutineScope {
                val first = async { coordination.refreshDevices() }
                val second = async { coordination.refreshDevices() }
                first.await()
                second.await()
            }
        }

        assertEquals(1, world.coordination.requests.count { it == "POST /v1/auth/token" })
        assertEquals(3, world.coordination.requests.count { it == "GET /v1/devices" })
        assertTrue(world.await { coordination.getState() }.devices.any { it.rpcName == "Phone" })
    }

    @Test
    fun playingLegacyAudioSkipsTheCoreLruCopyAndTracksLegacyBudgetChanges() {
        world.server.throttleStreams = false
        world.signIn()
        val quota = 1_000_000L
        graph.settings.update { it.copy(cache = it.cache.copy(lruQuota = quota)) }
        val cache = graph.services.audioCache
        val songs = world.await { graph.library.albumSongs("al-2").songs }
        val song = songs.first()
        val client = world.await { graph.accountClient() }
        world.waitUntil("the initial Core LRU budget") {
            world.await { client.offline.getState() }.policy.maxCacheBytes == quota.toString()
        }
        world.await { cache.request(song.id, AudioCacheSource.Lru) }
        world.waitUntil("the legacy LRU file") { cache.cached.value[song.id]?.source == AudioCacheSource.Lru }
        val bytes = cache.cached.value.getValue(song.id).sizeBytes
        world.waitUntil("the reduced Core LRU budget") {
            world.await { client.offline.getState() }.policy.maxCacheBytes == (quota - bytes).toString()
        }
        graph.player.playSongs(listOf(song), 0)
        world.waitUntil("the legacy source reported to Core") {
            val state = world.await { client.playback.getState() }
            state.currentSong?.id == song.id && state.status == PlaybackStateStatus.Playing &&
                state.sourceMode == PlaybackSourceMode.LocalFile
        }
        assertTrue(world.await { client.offline.getState() }.downloads.none { it.songId == song.id })
        world.await {
            client.playback.stop()
            cache.remove(listOf(song.id))
        }
        world.waitUntil("the restored Core LRU budget") {
            world.await { client.offline.getState() }.policy.maxCacheBytes == quota.toString()
        }
    }

    @Test
    fun radioStopsCoreAndSelectingASongStopsRadioAndRetriesADamagedLegacyFile() {
        world.server.streamBytesPerSecond = 12_000
        val legacySong = "so-al-2-1"
        world.signIn()
        val directory = AudioCacheUtils.getCacheDirectory(graph.application, createIfNeeded = true)
        val damaged = File(directory, "${AudioCacheUtils.cacheId(legacySong)}.wav").apply { writeText("damaged") }
        world.waitUntil("player observation") { graph.player.state.value.connected }
        val client = world.await { graph.coreBridge().client }
        val songs = world.await { graph.library.albumSongs("al-2").songs }
        graph.player.playSongs(songs, 1)
        world.waitUntil("core song before radio") { graph.player.state.value.current?.id == songs[1].id }
        graph.player.playRadio(listOf(Radio("radio", "Radio", "${world.server.url}/rest/stream.view?id=radio")), 0)
        world.waitUntil("radio replacing core") {
            graph.player.state.value.isRadio && world.await { client.playback.getState() }.currentSong == null
        }

        graph.player.playSongs(songs, 0, bypassConfirmation = true)
        world.waitUntil("the core stream after legacy file rejection") {
            val playback = world.await { client.playback.getState() }
            playback.currentSong?.id == legacySong && playback.status == PlaybackStateStatus.Playing && !damaged.exists()
        }
        assertFalse(graph.player.state.value.isRadio)
        assertNull(graph.services.audioService()?.playbackState?.value?.radioId)
    }

    @Test
    fun approvedSameUserServerChangeTransfersPinnedCoreAudioAndKeepsItOutsideTheLruQuota() {
        world.server.throttleStreams = false
        world.signIn()
        val song = world.await { graph.library.albumSongs("al-2").songs.first() }
        graph.offline.download(listOf(song))
        world.waitUntil("pinned download") { song.id in graph.offline.cached.value }
        val file = world.await { graph.coreBridge().client.offline.getCachedSong(OfflineGetCachedSongPayload(song.id)) }!!
        assertTrue(file.pinned)

        val replacement = FakeSubsonicServer().apply { start() }
        try {
            assertTrue(world.await { graph.session.saveServerUrls(replacement.url, "", keepLocalData = true) })
            graph.settings.update { it.copy(cache = it.cache.copy(lruQuota = 1)) }
            graph.onServerChanged()
            world.waitUntil("offline policy and transferred file") {
                val state = world.await { graph.coreBridge().client.offline.getState() }
                state.policy.maxCacheBytes == "1" && state.cachedSongs.orEmpty().any {
                    it.songId == song.id && it.priority == DownloadPriority.Explicit
                }
            }
            assertEquals(file.localPath, world.await {
                graph.coreBridge().client.offline.getCachedSong(OfflineGetCachedSongPayload(song.id))?.localPath
            })
            assertTrue(File(file.localPath).isFile)
            assertFalse(replacement.requested("stream"))
        } finally {
            replacement.shutdown()
        }
    }

    @Test
    fun systemVolumeChangesAndSliderStayInSyncDuringCorePlayback() {
        world.signIn()
        world.waitUntil("player observation") { graph.player.state.value.connected }
        val songs = world.await { graph.library.albumSongs("al-2").songs }
        graph.player.playSongs(songs, 0)
        world.waitUntil("core song") { graph.player.state.value.current?.id == songs.first().id }
        val audio = graph.application.getSystemService(Context.AUDIO_SERVICE) as AudioManager
        val stream = AudioManager.STREAM_MUSIC
        val max = audio.getStreamMaxVolume(stream)
        graph.player.setVolume(1.0)
        assertEquals(max, audio.getStreamVolume(stream))
        audio.setStreamVolume(stream, max / 2, 0)
        graph.application.sendBroadcast(Intent("android.media.VOLUME_CHANGED_ACTION")
            .putExtra("android.media.EXTRA_VOLUME_STREAM_TYPE", stream))
        val expected = (max / 2).toDouble() / max
        world.waitUntil("hardware volume projected to slider") { graph.player.volume.value == expected }
        graph.player.setVolume(0.0)
        assertEquals(0, audio.getStreamVolume(stream))
        assertEquals(0.0, graph.player.volume.value, 0.0)
        assertEquals(1.0, world.await { graph.accountClient().playback.getState() }.volume, 0.0)
    }

    @Test
    fun coreOwnsPlaybackQueueGainAndResumeAcrossRuntimeShutdown() {
        world.server.streamBytesPerSecond = 12_000
        world.signIn()
        world.waitUntil("player observation") { graph.player.state.value.connected }
        val songs = world.await { graph.library.albumSongs("al-2").songs }
        val client = world.await { graph.coreBridge().client }
        graph.settings.update { it.copy(replayGain = ReplayGainSettings(enabled = true, defaultGain = -6)) }
        graph.player.playSongs(songs, 0, source = QueueSource.album("al-2"))
        world.waitUntil("the selected song in the core") {
            graph.player.state.value.current?.id == songs.first().id &&
                world.await { client.playback.getState() }.currentSong?.id == songs.first().id
        }
        graph.player.pause()
        world.waitUntil("paused playback") { world.await { client.playback.getState() }.status == PlaybackStateStatus.Paused }
        graph.player.addToQueueNext(listOf(songs.last()))
        world.await { client.playback.setVolume(PlaybackSetVolumePayload(0.5)) }
        world.waitUntil("core gain and user queue") {
            val playback = world.await { client.playback.getState() }
            val queue = world.await { client.queue.getState() }
            playback.volume == 0.5 && playback.effectiveGain < 0.5 && queue.userQueue.singleOrNull()?.id == songs.last().id
        }
        graph.player.seek(1.0)
        world.waitUntil("the player clock to confirm the seek") {
            val state = world.await { client.playback.getState() }
            (state.clockAnchor?.baseTimeSec ?: 0.0) >= 0.99
        }

        world.await {
            graph.coordination.end()
            graph.offline.stop()
            graph.player.shutdown()
            graph.services.shutdownCoreBridge()
        }
        val streamRequests = world.server.requests.count { it == "stream" }
        world.await {
            graph.session.restore()
            graph.player.primePlayback()
        }
        val restoredClient = world.await { graph.accountClient() }
        val restored = world.await { restoredClient.playback.getState() }
        assertEquals(songs.first().id, restored.currentSong?.id)
        assertEquals(PlaybackStateStatus.Paused, restored.status)
        assertEquals(1.0, restored.positionSec, 0.3)
        assertNull(restored.clockAnchor)
        assertEquals(songs.first().id, graph.player.state.value.current?.id)
        assertFalse(graph.player.state.value.isPlaying)
        assertEquals(1.0, graph.player.progress.value.position, 0.3)
        assertEquals(songs.last().id, world.await { restoredClient.queue.getState() }.userQueue.single().id)
        assertEquals(streamRequests, world.server.requests.count { it == "stream" })

        graph.player.connect()
        graph.player.seek(1.5)
        world.waitUntil("the unloaded song to seek without opening a stream") {
            graph.player.progress.value.position == 1.5
        }
        assertEquals(streamRequests, world.server.requests.count { it == "stream" })
        graph.player.togglePlayPause()
        world.waitUntil("first Play loads the song at the new position") {
            val state = world.await { restoredClient.playback.getState() }
            state.status == PlaybackStateStatus.Playing && (state.clockAnchor?.baseTimeSec ?: 0.0) >= 1.49
        }

        world.await { graph.signOut() }
        world.signIn()
        assertNull(world.await { graph.coreBridge().client.playback.restorePersistedState() }.currentSong)
    }
}
