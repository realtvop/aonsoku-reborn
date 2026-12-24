package github.realtvop.aonsoku.plugins.preferences

import org.junit.Assert.assertEquals
import org.junit.Test

class PlayHistoryCodecTest {
    @Test
    fun decodeReturnsEmptyListForMissingOrCorruptJson() {
        assertEquals(emptyList<String>(), PlayHistoryCodec.decode(null))
        assertEquals(emptyList<String>(), PlayHistoryCodec.decode("not-json"))
    }

    @Test
    fun decodeReadsWhatEncodeWrote() {
        val history = listOf("song-2", "song-1")
        assertEquals(history, PlayHistoryCodec.decode(PlayHistoryCodec.encode(history)))
    }
}
