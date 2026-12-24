package github.realtvop.aonsoku.player

import github.realtvop.aonsoku.data.model.Song
import org.json.JSONObject
import org.junit.Assert.assertEquals
import org.junit.Assert.assertSame
import org.junit.Test

class PlayHistoryEntriesTest {
    private val preview = Song(
        id = "companion-preview:/v1/discovery/preview?provider=example&externalId=a",
        title = "A song",
        albumId = "companion-preview:/v1/discovery/items/example/album/b",
        coverArt = "companion-preview:/v1/discovery/artwork?provider=example&id=a",
        duration = 200,
    )

    @Test
    fun `a listen keeps the whole song`() {
        assertEquals(preview, PlayHistoryEntries.decode(PlayHistoryEntries.encode(preview, 5)))
    }

    @Test
    fun `the library's copy takes the place of the song, not of the listen`() {
        val entry = PlayHistoryEntries.encode(preview, 5)
        val copy = Song(id = "library", title = "A song")
        val replaced = PlayHistoryEntries.replace(entry, mapOf(preview.id to copy))

        assertEquals(copy, PlayHistoryEntries.decode(replaced))
        for (key in listOf("historyEventId", "historyPlayedAt")) {
            assertEquals(JSONObject(entry).get(key), JSONObject(replaced).get(key))
        }
        assertSame(entry, PlayHistoryEntries.replace(entry, mapOf("other" to copy)))
    }
}
