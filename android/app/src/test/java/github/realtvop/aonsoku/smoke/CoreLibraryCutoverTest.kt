package github.realtvop.aonsoku.smoke

import android.app.Application
import github.realtvop.aonsoku.data.AlbumListRequest
import github.realtvop.aonsoku.data.SongListRequest
import github.realtvop.aonsoku.plugins.bridge.ServerCredentials
import github.realtvop.aonsoku.plugins.bridge.SubsonicAuthBuilder
import github.realtvop.aonsoku.plugins.audio.AudioCacheUtils
import github.realtvop.aonsoku.plugins.data.db.entity.SongEntity
import github.realtvop.aonsoku.sdk.generated.SongQuery
import github.realtvop.aonsoku.sdk.generated.StarTarget
import github.realtvop.aonsoku.sdk.generated.SessionState as CoreSessionState
import github.realtvop.aonsoku.session.LoginResult
import github.realtvop.aonsoku.session.SessionState
import kotlinx.coroutines.async
import kotlinx.coroutines.coroutineScope
import kotlinx.coroutines.flow.first
import okhttp3.mockwebserver.MockResponse
import okhttp3.mockwebserver.SocketPolicy
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertNotNull
import org.junit.Assert.assertNull
import org.junit.Assert.assertSame
import org.junit.Assert.assertTrue
import org.junit.Rule
import org.junit.Test
import org.junit.runner.RunWith
import org.robolectric.RobolectricTestRunner
import org.robolectric.annotation.Config
import java.io.File
import java.security.KeyStore
import java.util.concurrent.CountDownLatch

@RunWith(RobolectricTestRunner::class)
@Config(application = Application::class)
class CoreLibraryCutoverTest {
    @get:Rule
    val world = SmokeWorld(initializeOnStart = false)

    @Test
    fun terminalCoreReadFailureMarksServerUnreachableAndForegroundProbesAgain() {
        world.initializeGraph()
        world.signIn()
        val graph = world.graph
        val fallback = FakeSubsonicServer().apply { start() }
        try {
            assertTrue(world.await { graph.session.saveServerUrls(world.server.url, fallback.url) })
            assertTrue(world.await { graph.network.checkNow() })

            world.server.responseOverrides["getAlbum"] = { MockResponse().setResponseCode(401) }
            world.await { graph.library.albumDetails("al-2") }
            assertTrue(graph.network.online)
            assertFalse(fallback.requested("getAlbum"))

            world.server.responseOverrides.remove("getAlbum")
            world.await { graph.library.albumDetails("missing-album") }
            assertTrue(graph.network.online)
            assertFalse(fallback.requested("getAlbum"))

            world.server.responseOverrides["getAlbum"] = {
                MockResponse().setSocketPolicy(SocketPolicy.DISCONNECT_AFTER_REQUEST)
            }
            assertNotNull(world.await { graph.library.albumDetails("al-2") })
            assertTrue(graph.network.online)
            assertTrue(fallback.requested("getAlbum"))

            fallback.responseOverrides["getAlbum"] = {
                MockResponse().setSocketPolicy(SocketPolicy.DISCONNECT_AFTER_REQUEST)
            }
            val primaryAttempts = world.server.requests.count { it == "getAlbum" }
            val fallbackAttempts = fallback.requests.count { it == "getAlbum" }
            world.await { graph.library.albumDetails("al-2") }
            assertTrue(world.server.requests.count { it == "getAlbum" } > primaryAttempts)
            assertTrue(fallback.requests.count { it == "getAlbum" } > fallbackAttempts)
            assertFalse(graph.network.online)

            val pings = world.server.requests.count { it == "ping" } + fallback.requests.count { it == "ping" }
            graph.onForeground()
            world.waitUntil("authenticated reachability to recover") { graph.network.online }
            assertTrue(world.server.requests.count { it == "ping" } + fallback.requests.count { it == "ping" } > pings)
        } finally {
            fallback.shutdown()
        }
    }

    @Test
    fun closesAdmissionDuringAProbeAndNeverReusesTheOldClientForTheReplacement() {
        world.initializeGraph()
        world.signIn()
        val graph = world.graph
        val outgoing = world.await { graph.accountClient() }
        val gate = CountDownLatch(1)
        val replacement = FakeSubsonicServer().apply { pingGate = gate; start() }
        try {
            val change = graph.scope.async { graph.session.saveServerUrls(replacement.url, "") }
            world.waitUntil("the replacement's probe to begin") { replacement.requested("ping") }
            assertNull(graph.session.credentials)
            assertTrue(world.await { runCatching { graph.accountClient() }.isFailure })
            gate.countDown()
            assertTrue(world.await { change.await() })
            assertEquals(replacement.url, graph.session.credentials?.serverUrl)
            val star = StarTarget(songIds = listOf("so-al-1-1"))
            assertTrue(world.await { runCatching { outgoing.subsonic.star(star) }.isFailure })
            assertFalse(replacement.requested("star"))
            world.await { graph.accountClient().subsonic.star(star) }
            assertTrue(replacement.requested("star"))
        } finally {
            gate.countDown()
            replacement.shutdown()
        }
    }

    @Test
    fun fencesUnownedAudioAndErasesOwnedAudioBeforeAdmittingAnotherAccount() {
        world.initializeGraph()
        val graph = world.graph
        val id = "so-al-1-1"
        fun legacyFile() = File(
            AudioCacheUtils.getCacheDirectory(graph.application, createIfNeeded = true),
            "${AudioCacheUtils.cacheId(id)}.wav",
        ).apply { writeText("old account audio") }
        val unowned = legacyFile()
        assertNull(graph.services.audioCache.file(id))
        world.signIn()
        assertFalse(unowned.exists())

        val owned = legacyFile()
        assertEquals(owned, graph.services.audioCache.file(id))
        world.signIn(username = "another-user")
        assertFalse(owned.exists())
        assertNull(graph.services.audioCache.file(id))
        assertEquals("another-user", graph.session.credentials?.username)
    }

    @Test
    fun failedLegacyEraseKeepsTheSwitchPendingAndTheOldFilesInaccessible() {
        world.initializeGraph()
        world.signIn()
        val graph = world.graph
        val id = "so-al-1-1"
        val directory = AudioCacheUtils.getCacheDirectory(graph.application, createIfNeeded = true)
        val old = File(directory, "${AudioCacheUtils.cacheId(id)}.wav").apply { writeText("old account audio") }
        val parent = checkNotNull(directory.parentFile)
        assertTrue(parent.setWritable(false))
        try {
            assertTrue(directory.setWritable(false))
            assertEquals(LoginResult.Failed, world.await {
                graph.session.login(world.server.url, "another-user", SmokeWorld.PASSWORD)
            })
            assertTrue(old.exists())
            assertNull(graph.services.audioCache.file(id))
            assertNull(graph.session.credentials)
            val persisted = graph.application.getSharedPreferences("aonsoku_unified_core", 0)
            assertTrue(persisted.contains("session.state.v1"))
            assertTrue(world.await { graph.coreBridge().client.session.getState() } is CoreSessionState.PendingSwitch)
        } finally {
            directory.setWritable(true)
            parent.setWritable(true)
        }
        world.await { graph.session.restore() }
        assertFalse(old.exists())
        assertEquals("another-user", graph.session.credentials?.username)
    }

    @Test
    fun recoversFromARestoredSessionWhoseKeystoreKeyIsMissing() {
        world.initializeGraph()
        world.signIn()
        val graph = world.graph
        val oldClient = world.await { graph.accountClient() }
        val id = "old-account"
        world.await { graph.services.library.upsertSong(SongEntity(id = id, title = id, artistId = id)) }
        val coreAudio = File(graph.application.noBackupFilesDir, "unified-core/downloads/restored.wav")
            .apply { parentFile?.mkdirs(); writeText("restored account audio") }
        val prefs = graph.application.getSharedPreferences("aonsoku_unified_core", 0)
        assertTrue(prefs.contains("session.state.v1"))
        KeyStore.getInstance("AndroidKeyStore").apply {
            load(null)
            deleteEntry("aonsoku_unified_core")
        }

        world.await { graph.session.restore() }
        assertEquals(SessionState.SignedOut, graph.session.state.value)
        assertNull(graph.services.authentication.getCredentials())
        assertNull(world.await { graph.services.library.getSong(id) })
        assertFalse(coreAudio.exists())
        assertFalse(prefs.contains("session.state.v1"))
        assertTrue(world.await { runCatching { oldClient.subsonic.ping() }.isFailure })
        world.signIn(username = "another-user")
        assertTrue(prefs.contains("session.state.v1"))
        assertEquals("another-user", graph.session.credentials?.username)
    }

    @Test
    fun restoresLegacySigningSecretAndStagesRoomBeforeAnySync() {
        val graph = world.graph
        val secret = SubsonicAuthBuilder.generateToken(SmokeWorld.PASSWORD)
        graph.services.authentication.storeCredentials(
            ServerCredentials(world.server.url, SmokeWorld.USERNAME, secret, "token", "1.16.1", "navidrome", null),
        )
        val song = SongEntity(id = "legacy-song", title = "Migrated offline track", artistId = "legacy-artist")
        world.await { graph.services.library.upsertSong(song) }
        // Prevent any metadata sync from replacing the seeded Room rows.
        world.server.failPing = true
        graph.network.clearReachability()
        world.initializeGraph()
        assertTrue(
            org.robolectric.shadows.ShadowLog.getLogsForTag("AppGraph")
                .joinToString("\n") { it.throwable?.stackTraceToString().orEmpty() },
            graph.session.state.value is SessionState.SignedIn,
        )
        val result = world.await {
            val bridge = graph.coreBridge()
            assertTrue(bridge.client.session.getState() is CoreSessionState.SignedIn)
            bridge.client.library.querySongs(SongQuery(ids = listOf(song.id))).single()
        }
        assertEquals(song.title, result.title)
        assertEquals(song.artistId, result.artistId)
        assertEquals(secret, graph.session.credentials?.password)
        assertFalse(world.server.requested("search3"))
    }

    @Test
    fun probesCompatibilityAndRetainsFallbackObserverWithoutReplacingTheBridge() {
        world.initializeGraph()
        val graph = world.graph
        world.server.protocolVersion = "1.14.0"
        assertEquals(LoginResult.IncompatibleServer, world.await {
            graph.session.login(world.server.url, SmokeWorld.USERNAME, SmokeWorld.PASSWORD)
        })
        assertNull(graph.session.credentials)
        world.server.protocolVersion = "1.16.1"
        world.signIn()
        val fallback = FakeSubsonicServer()
        fallback.start()
        try {
            val bridge = world.await { graph.coreBridge() }
            assertTrue(world.await { graph.session.saveServerUrls(world.server.url, fallback.url) })
            assertSame(bridge, world.await { graph.coreBridge() })
            world.server.failPing = true
            assertTrue(world.await { graph.session.isServerReachable() })
            world.waitUntil("native credentials to follow the fallback") {
                graph.session.credentials?.serverUrl == fallback.url
            }
            assertEquals(fallback.url, graph.services.authentication.getCredentials()?.serverUrl)
            assertEquals(world.server.url, graph.settings.current.server.primaryUrl)
            assertEquals(fallback.url, (world.await { bridge.client.session.watchState().first() }
                as CoreSessionState.SignedIn).session.activeUrl)
        } finally {
            fallback.shutdown()
        }
    }

    @Test
    fun fullSyncAndLibraryMutationsUseCoreStorageAndSurviveReopen() {
        world.initializeGraph()
        world.signIn()
        val graph = world.graph
        world.waitUntil("core sync to finish") { graph.settings.current.cache.lastSyncedAt != null }
        val artist = world.server.artists.first()
        val song = world.await {
            val albums = graph.library.albums(AlbumListRequest(artistId = artist.id), 0, 15)
            assertTrue(albums.albums.isNotEmpty())
            assertTrue(albums.albums.all { it.artistId == artist.id })
            graph.library.songs(SongListRequest(artistId = artist.id), 0, 15).songs.last()
        }
        assertEquals(artist.id, song.artistId)
        assertEquals(0, world.await { graph.services.library.countSongs() })
        val created = world.await {
            graph.library.setSongStarred(song, true)
            graph.library.setRating(song.id, 4)
            graph.library.createRadio("Another station", "${world.server.url}/radio", "")
            graph.library.createPlaylist("Core mix", "Ordered", songIds = listOf(song.id, song.id))
        }
        assertNotNull(created)
        assertEquals(listOf(song.id, song.id), created!!.entry?.map { it.id })
        assertTrue(world.server.requested("setRating"))
        assertTrue(world.server.requested("createInternetRadioStation"))
        world.await {
            graph.library.removeFromPlaylist(created.id, listOf(0))
            assertEquals(listOf(song.id), graph.library.localPlaylistSongs(created.id).map { it.id })
            graph.library.deletePlaylist(created.id)
            graph.services.shutdownCoreBridge()
            graph.session.restore()
            val stored = graph.coreBridge().client.library.querySongs(SongQuery(ids = listOf(song.id))).single()
            assertNotNull(stored.starredAt)
        }
        assertNotNull(graph.services.authentication.getCredentials())
        world.await { graph.signOut() }
        assertEquals(SessionState.SignedOut, graph.session.state.value)
        assertNull(graph.services.authentication.getCredentials())
        assertEquals(CoreSessionState.SignedOut, world.await { graph.coreBridge().client.session.getState() })
    }

    @Test
    fun concurrentSignOutAndLoginFinishInCallOrder() {
        world.initializeGraph()
        world.signIn()
        val graph = world.graph
        world.await {
            coroutineScope {
                val signOut = async(start = kotlinx.coroutines.CoroutineStart.UNDISPATCHED) { graph.signOut() }
                val login = async { graph.session.login(world.server.url, "next-user", SmokeWorld.PASSWORD) }
                signOut.await()
                assertEquals(LoginResult.Success, login.await())
            }
            assertEquals("next-user", graph.session.credentials?.username)
            assertTrue(graph.coreBridge().client.library.querySongs(SongQuery(limit = 1)).isEmpty())
        }
    }
}
