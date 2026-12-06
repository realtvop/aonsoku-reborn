package github.realtvop.aonsoku.smoke

import android.app.Application
import github.realtvop.aonsoku.data.AlbumListRequest
import github.realtvop.aonsoku.data.SongListRequest
import github.realtvop.aonsoku.plugins.bridge.ServerCredentials
import github.realtvop.aonsoku.plugins.bridge.SubsonicAuthBuilder
import github.realtvop.aonsoku.plugins.data.db.entity.SongEntity
import github.realtvop.aonsoku.sdk.generated.SongQuery
import github.realtvop.aonsoku.sdk.generated.SessionState as CoreSessionState
import github.realtvop.aonsoku.session.LoginResult
import github.realtvop.aonsoku.session.SessionState
import kotlinx.coroutines.async
import kotlinx.coroutines.coroutineScope
import kotlinx.coroutines.flow.first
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

@RunWith(RobolectricTestRunner::class)
@Config(application = Application::class)
class CoreLibraryCutoverTest {
    @get:Rule
    val world = SmokeWorld(initializeOnStart = false)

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
