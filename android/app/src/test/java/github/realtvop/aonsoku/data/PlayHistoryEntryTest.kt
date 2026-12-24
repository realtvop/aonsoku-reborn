package github.realtvop.aonsoku.data

import github.realtvop.aonsoku.data.model.Song
import org.junit.Assert.assertEquals
import org.junit.Assert.assertNull
import org.junit.Test

class PlayHistoryEntryTest {
    private val preview = Song(
        id = "companion-preview:/v1/discovery/preview?provider=example&externalId=a",
        title = "A song",
        albumId = "companion-preview:/v1/discovery/items/example/album/b",
        coverArt = "companion-preview:/v1/discovery/artwork?provider=example&id=a",
        duration = 200,
    )

    @Test
    fun `a listen keeps the whole song`() {
        assertEquals(preview, PlayHistoryEntry.decode("a", PlayHistoryEntry.encode(preview))?.song)
        assertNull(PlayHistoryEntry.decode("a", "[]"))
    }

    @Test
    fun `an entry of the preferences keeps its listen, if it has one`() {
        val song = PlayHistoryEntry.encode(preview)
        val stored = song.dropLast(1) + ""","historyEventId":"a","historyPlayedAt":5}"""
        val kept = PlayHistoryEntry.kept(stored)

        assertEquals("a", kept?.eventId)
        assertEquals(5L, kept?.playedAt)
        assertEquals(song, kept?.song)
        assertNull(PlayHistoryEntry.kept(song)?.eventId)
        assertNull(PlayHistoryEntry.kept(song)?.playedAt)
    }
}
