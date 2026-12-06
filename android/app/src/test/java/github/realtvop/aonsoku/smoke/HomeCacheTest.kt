package github.realtvop.aonsoku.smoke

import android.app.Application
import github.realtvop.aonsoku.data.HomeCache
import github.realtvop.aonsoku.data.HomeSnapshot
import github.realtvop.aonsoku.data.HomeSection
import github.realtvop.aonsoku.data.model.Album
import org.junit.Assert.assertEquals
import org.junit.Assert.assertNull
import org.junit.Rule
import org.junit.Test
import org.junit.runner.RunWith
import org.robolectric.RobolectricTestRunner
import org.robolectric.annotation.Config

@RunWith(RobolectricTestRunner::class)
@Config(application = Application::class)
class HomeCacheTest {
    @get:Rule
    val world = SmokeWorld()

    @Test
    fun reopeningPreservesSelectionOrderAndRandomAgeAcrossDynamicUpdates() {
        val cache = world.graph.homeCache
        val snapshot = HomeSnapshot(
            accountKey = "server:user",
            carousel = listOf(Album(id = "second"), Album(id = "first")),
            sections = mapOf("Explore" to listOf(Album(id = "explore"))),
            carouselUpdatedAt = 1_800_000_000_000L,
        )
        world.await { cache.write(snapshot) }
        // Updating a dynamic section must not slide the recommendation expiry.
        val read = world.await { cache.read("server:user") }!!
        world.await { cache.write(read.copy(sections = read.sections + ("RecentlyAdded" to emptyList()))) }
        val reopened = HomeCache(world.graph.services.preferences)
        val restored = world.await { reopened.read("server:user") }!!
        assertEquals(listOf("second", "first"), restored.carousel!!.map { it.id })
        assertEquals(snapshot.carouselUpdatedAt, restored.carouselUpdatedAt)
        assertNull(world.await { reopened.read("server:other-user") })
    }

    @Test
    fun carouselSamplesLocalMetadataButExploreStillRequestsTheServer() {
        world.signIn()
        world.waitUntil("the library to sync") { world.graph.settings.current.cache.lastSyncedAt != null }
        val before = world.server.calls.count { it.queryParameter("type") == "random" }
        val carousel = world.await { world.graph.library.carouselAlbums(fallbackToLocal = false) }
        assertEquals(minOf(10, world.server.albums.size), carousel.size)
        assertEquals(carousel.size, carousel.map { it.id }.toSet().size)
        assertEquals(before, world.server.calls.count { it.queryParameter("type") == "random" })
        world.await { world.graph.library.homeAlbums(HomeSection.Explore, fallbackToLocal = false) }
        assertEquals(before + 1, world.server.calls.count { it.queryParameter("type") == "random" })
    }

    @Test
    fun realCoreKeepsFreshSeedAcrossSectionRefreshAndRerollsLocally() {
        world.signIn()
        world.waitUntil("the library to sync") { world.graph.settings.current.cache.lastSyncedAt != null }
        val graph = world.graph
        val owner = graph.homeAccountKey()!!
        val freshDate = System.currentTimeMillis() - 60_000
        world.await {
            graph.homeCache.write(HomeSnapshot(owner, listOf(Album("legacy-choice")), carouselUpdatedAt = freshDate))
            val before = graph.homeCache.refresh(owner, manual = false, offline = true)
            assertEquals(listOf("legacy-choice"), before.carousel!!.map { it.id })
            graph.library.homeAlbums(HomeSection.Explore)
            val after = graph.homeCache.refresh(owner, manual = false, offline = true)
            assertEquals(freshDate, after.carouselUpdatedAt)
            assertEquals(world.server.albums.size, after.sections.getValue("explore").size)
            val randomRequests = world.server.calls.count { it.queryParameter("type") == "random" }
            val rerolled = graph.homeCache.refresh(owner, manual = true, offline = true)
            assertEquals(world.server.albums.map { it.id }.toSet(), rerolled.carousel!!.map { it.id }.toSet())
            assertEquals(randomRequests, world.server.calls.count { it.queryParameter("type") == "random" })
        }
    }

    @Test
    fun realCoreReplacesExpiredCarouselDuringOfflineRestore() {
        world.signIn()
        world.waitUntil("the library to sync") { world.graph.settings.current.cache.lastSyncedAt != null }
        val graph = world.graph
        val owner = graph.homeAccountKey()!!
        world.await {
            val age = System.currentTimeMillis() - 86_400_001L
            graph.homeCache.write(HomeSnapshot(owner, listOf(Album("expired-choice")), carouselUpdatedAt = age))
            val refreshed = graph.homeCache.refresh(owner, manual = false, offline = true)
            assertEquals(world.server.albums.map { it.id }.toSet(), refreshed.carousel!!.map { it.id }.toSet())
            org.junit.Assert.assertTrue(refreshed.carouselUpdatedAt!! > age)
        }
    }

    @Test
    fun legacyUntimedSnapshotsRemainReadableWithoutLosingTheirSelection() {
        world.await {
            world.graph.services.preferences.setPreference(
                "home.snapshot.v1",
                """{"accountKey":"server:user","carousel":[{"id":"kept"}],"sections":{}}""",
            )
        }
        val restored = world.await { world.graph.homeCache.read("server:user") }!!
        assertEquals(listOf("kept"), restored.carousel!!.map { it.id })
        assertNull(restored.carouselUpdatedAt)
    }
}
