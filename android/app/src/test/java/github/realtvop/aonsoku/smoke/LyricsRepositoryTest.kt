package github.realtvop.aonsoku.smoke

import android.app.Application
import github.realtvop.aonsoku.data.lyrics.Lyrics
import github.realtvop.aonsoku.data.lyrics.LyricsCandidate
import github.realtvop.aonsoku.data.lyrics.LyricsRepository
import github.realtvop.aonsoku.data.lyrics.LyricsSong
import github.realtvop.aonsoku.data.lyrics.LyricsStore
import github.realtvop.aonsoku.data.lyrics.LyricsText
import github.realtvop.aonsoku.settings.LyricsSource
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertNotNull
import org.junit.Assert.assertNull
import org.junit.Assert.assertTrue
import org.junit.Before
import org.junit.Rule
import org.junit.Test
import org.junit.runner.RunWith
import org.robolectric.RobolectricTestRunner
import org.robolectric.annotation.Config
import java.io.File
import kotlinx.coroutines.async
import github.realtvop.aonsoku.data.api.ApiException
import github.realtvop.aonsoku.sdk.generated.LyricsDataText
import github.realtvop.aonsoku.sdk.generated.LyricsSetChoicePayload
import github.realtvop.aonsoku.sdk.generated.LyricsSetChoicePayloadChoice
import github.realtvop.aonsoku.sdk.generated.LyricsSongQuery

/**
 * The lyric lookups and per-song choices on the real services, against the
 * fake server standing in for the music server, LRCLIB, and a custom lyrics
 * server.
 */
@RunWith(RobolectricTestRunner::class)
@Config(application = Application::class)
class LyricsRepositoryTest {
    @get:Rule
    val world = SmokeWorld()

    private val lyrics get() = world.graph.lyrics

    private val lowTide = LyricsSong("so-al-3-1", "Blue Meridian", "Low Tide", "Tidal Hours", 180.0)
    private val undertow = LyricsSong("so-al-3-2", "Blue Meridian", "Undertow", "Tidal Hours", 187.0)
    private val slackWater = LyricsSong("so-al-3-3", "Blue Meridian", "Slack Water", "Tidal Hours", 194.0)
    private val harbor = LyricsSong("so-al-2-1", "Aurora Lane", "Harbor", "Paper Boats", 180.0)

    @Before
    fun signIn() {
        world.signIn()
        world.waitUntil("the server to be in reach") { world.graph.network.online }
    }

    private fun requests(endpoint: String) = world.server.requests.count { it == endpoint }

    private fun useCustomServer(first: Boolean = true) = world.graph.settings.update {
        it.copy(
            lyrics = it.lyrics.copy(
                customServerEnabled = true,
                customServerUrl = world.server.customLyricsUrl,
                sourcePriority = if (first) {
                    listOf(LyricsSource.Custom, LyricsSource.Navidrome, LyricsSource.LrcLib)
                } else {
                    listOf(LyricsSource.Navidrome, LyricsSource.LrcLib, LyricsSource.Custom)
                },
            ),
        )
    }

    private fun choices() = world.graph.settings.current.lyrics.selected

    @Test
    fun signOutDrainsLyricsAndRejectsStaleStorageWrites() {
        world.server.lyricsBodyDelayMillis = 5_000
        val loading = world.graph.scope.async { lyrics.load(lowTide) }
        world.waitUntil("an in-flight lyrics request") { requests("getLyricsBySongId") == 1 }
        world.await { world.graph.signOut() }
        assertTrue(loading.isCancelled)
        assertTrue(choices().isEmpty())
        assertNull(world.await { world.graph.services.library.getLyrics(lowTide.id) })

        val stale = LyricsCandidate("stale", null, null, "old account lyrics", null)
        val error = world.await { runCatching { lyrics.choose(lowTide, stale, 0) }.exceptionOrNull() }
        assertTrue(error is ApiException.NotSignedIn)
        assertNull(world.await { lyrics.load(slackWater) }.text)
        assertEquals(1, requests("getLyricsBySongId"))

        // Even an RPC issued on a bridge with no admitted account cannot write host data.
        val rejected = world.await {
            val client = world.graph.coreBridge().client.lyrics
            runCatching {
                client.setChoice(LyricsSetChoicePayload(
                    LyricsSetChoicePayloadChoice(LyricsDataText(null, "old account lyrics"), "stale", false, 0),
                    LyricsSongQuery("", "", 1.0, lowTide.id, "", "Old song"),
                ))
            }.isFailure
        }
        assertTrue(rejected)
        assertTrue(choices().isEmpty())
    }

    @Test
    fun structuredLyricsAreKeptInTheLibrary() {
        val first = world.await { lyrics.load(lowTide) }
        assertEquals(listOf("eng", "spa"), first.structured.map { it.lang })
        assertTrue(first.structured.first().synced)
        assertNotNull(world.await { world.graph.services.library.getLyrics(lowTide.id) })

        val again = world.await { lyrics.load(lowTide) }
        assertEquals(first.structured, again.structured)
        assertEquals(1, requests("getLyricsBySongId"))
    }

    @Test
    fun textComesFromTheFirstSourceThatHasItAndIsCached() {
        val fromServer = world.await { lyrics.load(undertow) }
        assertTrue(fromServer.text?.value.orEmpty().startsWith("[00:00.20]Pulled under"))
        assertEquals(0, requests("lrclib"))

        val fromLrcLib = world.await { lyrics.load(slackWater) }
        assertTrue(fromLrcLib.text?.value.orEmpty().startsWith("Still water"))

        world.await { lyrics.load(undertow) }
        world.await { lyrics.load(slackWater) }
        assertEquals(2, requests("getLyrics"))
        assertEquals(1, requests("lrclib"))
    }

    @Test
    fun reopeningThePackagedCoreUsesTheNativeLyricsCache() {
        val original = world.await { lyrics.load(slackWater) }
        assertTrue(original.text?.value.orEmpty().startsWith("Still water"))
        assertEquals(1, requests("lrclib"))
        world.await {
            world.graph.services.shutdownCoreBridge()
            world.graph.session.restore()
        }

        assertEquals(original, world.await { lyrics.load(slackWater) })
        assertEquals(1, requests("lrclib"))
    }

    @Test
    fun authenticatedCustomLyricsKeepTheRawTextWithoutReusingItFromDisk() {
        useCustomServer()
        world.graph.settings.update { it.copy(lyrics = it.lyrics.copy(customServerPassword = "test-token")) }

        val first = world.await { lyrics.load(undertow) }
        assertEquals("[00:00.20]First entry of Undertow\n[00:02.00]Its second line", first.text?.value)
        assertEquals("test-token", world.server.customLyricsAuthorization)
        assertEquals(first, world.await { lyrics.load(undertow) })
        assertEquals(2, requests("custom-lyrics"))
    }

    @Test
    fun olderCachedTextStillWorksOfflineWithoutMakingRequests() {
        val application = world.graph.application
        val store = LyricsStore(File(application.filesDir, "lyrics"), File(application.cacheDir, "lyrics"))
        val cached = LyricsText("An answer saved before the cutover")
        val loaded = world.await {
            store.cache(slackWater, "194::plain:Navidrome,LrcLib:off:auto", cached)
            world.graph.network.markServerUnreachable()
            lyrics.load(slackWater)
        }
        assertEquals(cached, loaded.text)
        assertEquals(0, requests("getLyricsBySongId"))
        assertEquals(0, requests("lrclib"))
    }

    @Test
    fun aSongWithoutLyricsIsNotLookedUpAgainRightAway() {
        val nothing = world.await { lyrics.load(harbor) }
        assertTrue(nothing.structured.isEmpty())
        assertNull(nothing.text)

        world.await { lyrics.load(harbor) }
        assertEquals(1, requests("getLyricsBySongId"))
        assertEquals(1, requests("getLyrics"))
        assertEquals(1, requests("lrclib"))
    }

    @Test
    fun lrcLibIsLeftAloneWhenTurnedOff() {
        world.graph.settings.update { it.copy(lrcLibEnabled = false) }
        assertNull(world.await { lyrics.load(slackWater) }.text)
        assertEquals(0, requests("lrclib"))
    }

    @Test
    fun aCustomServerIsOnlyAskedInItsTurn() {
        useCustomServer(first = false)
        world.await { lyrics.load(undertow) }
        assertEquals(0, requests("custom-lyrics"))

        useCustomServer(first = true)
        val custom = world.await { lyrics.load(undertow) }
        assertEquals("[00:00.20]First entry of Undertow\n[00:02.00]Its second line", custom.text?.value)
        assertEquals(1, requests("getLyrics"))
    }

    @Test
    fun aChosenEntryIsKeptOnTheDeviceAndUsedFromThere() {
        useCustomServer()
        val candidates = world.await { lyrics.candidates("Undertow", "Blue Meridian") }
        assertEquals(listOf("entry-1", "entry-2"), candidates.map { it.id })

        world.await { lyrics.choose(undertow, candidates[1], index = 1) }
        val choice = choices().getValue(undertow.key)
        assertEquals("entry-2", choice.key)
        assertEquals("Undertow (Live)", choice.title)
        assertTrue(choice.hasRomaji)

        val asked = requests("custom-lyrics")
        val chosen = world.await { lyrics.load(undertow) }
        assertEquals("[00:00.20]Second entry of Undertow\n[00:02.00]Sung live", chosen.text?.value)
        assertEquals("[00:00.20]Sekando entori", chosen.text?.romaji)
        assertEquals(asked, requests("custom-lyrics"))
    }

    @Test
    fun choosingAnEntryKeepsTheOffsetOfTheSong() {
        useCustomServer()
        world.await { lyrics.setOffset(undertow, 0.5) }
        world.await {
            lyrics.choose(undertow, LyricsCandidate(id = "x", lyrics = "[00:01.00]chosen"), index = 0)
        }
        val choice = choices().getValue(undertow.key)
        assertEquals("x", choice.key)
        assertEquals(0.5, choice.offset, 0.0)
        // An entry without names is called like the song.
        assertEquals("Undertow", choice.title)
        assertEquals("Blue Meridian", choice.artist)

        // Without an offset the entry stays chosen.
        world.await { lyrics.setOffset(undertow, 0.0) }
        assertEquals("x", choices().getValue(undertow.key).key)
    }

    @Test
    fun coreDisplayAppliesTheSelectedLrcFileOffset() {
        useCustomServer()
        val chosen = LyricsCandidate(id = "timed", lyrics = "[offset:400]\n[00:01.00]chosen")
        val display = world.await {
            lyrics.choose(undertow, chosen, index = 0)
            lyrics.loadForDisplay(undertow)
        } as Lyrics.Synced

        assertEquals("chosen", display.lines.single().text)
        assertEquals(1_400L, display.lines.single().startMs)
    }

    @Test
    fun offsetsAreRoundedLimitedAndForgottenAtZero() {
        world.await { lyrics.setOffset(lowTide, 0.34) }
        assertEquals(0.3, choices().getValue(lowTide.key).offset, 1e-9)
        world.await { lyrics.setOffset(lowTide, -7.0) }
        assertEquals(LyricsRepository.OFFSET_MIN, choices().getValue(lowTide.key).offset, 0.0)
        world.await { lyrics.setOffset(lowTide, 0.0) }
        assertTrue(choices().isEmpty())
    }

    @Test
    fun lyricsTurnedOffAreNotLookedUp() {
        world.await { lyrics.setDisabled(lowTide, true) }
        assertTrue(choices().getValue(lowTide.key).disabled)
        val nothing = world.await { lyrics.load(lowTide) }
        assertTrue(nothing.structured.isEmpty())
        assertEquals(0, requests("getLyricsBySongId"))

        world.await { lyrics.setDisabled(lowTide, false) }
        assertTrue(choices().isEmpty())
        assertFalse(world.await { lyrics.load(lowTide) }.structured.isEmpty())
    }

    @Test
    fun onlyTheNewestChoicesAreKept() {
        useCustomServer()
        world.await { lyrics.choose(undertow, LyricsCandidate(id = "old", lyrics = "old lyrics"), index = 0) }
        world.await {
            repeat(LyricsRepository.MAX_CHOICES) { number ->
                lyrics.setOffset(LyricsSong("so-$number", "Artist", "Song $number"), 0.1)
            }
        }
        assertEquals(LyricsRepository.MAX_CHOICES, choices().size)
        assertFalse(undertow.key in choices())

        // The lyrics of the choice that had to go went with it: the server is asked again.
        val text = world.await { lyrics.load(undertow) }.text
        assertEquals("[00:00.20]First entry of Undertow\n[00:02.00]Its second line", text?.value)
    }

    @Test
    fun changingAChoiceAnnouncesThatLyricsMayDiffer() {
        val before = lyrics.revision.value
        world.await { lyrics.setDisabled(lowTide, true) }
        assertEquals(before + 1, lyrics.revision.value)
    }

    @Test
    fun clearingTheAccountDropsChoicesStructuredTextAndMisses() {
        world.await {
            lyrics.load(lowTide)
            lyrics.load(slackWater)
            lyrics.load(harbor)
            lyrics.choose(undertow, LyricsCandidate(id = "personal", lyrics = "My lyrics"), index = 0)
        }
        assertEquals(2, requests("lrclib"))
        val before = lyrics.revision.value

        world.await { lyrics.clearAccount() }
        assertEquals(before + 1, lyrics.revision.value)
        assertTrue(choices().isEmpty())
        assertNull(world.await { world.graph.services.library.getLyrics(lowTide.id) })

        world.await {
            lyrics.load(slackWater)
            lyrics.load(harbor)
        }
        assertEquals(4, requests("lrclib"))
    }
}
