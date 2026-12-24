package github.realtvop.aonsoku.data

import github.realtvop.aonsoku.data.api.SubsonicJson
import github.realtvop.aonsoku.data.model.Song
import github.realtvop.aonsoku.sdk.generated.CoordinationHistoryImportEntriesItem
import org.json.JSONObject

/**
 * One listen of the play history: the whole song, so it shows without
 * looking it up. [json] is the song as the core keeps it, under the Subsonic
 * names.
 */
internal class PlayHistoryEntry(val eventId: String, val song: Song, val json: String) {
    companion object {
        fun encode(song: Song): String = SubsonicJson.json.encodeToString(Song.serializer(), song)

        /** Null when [json] is no song. */
        fun decode(eventId: String, json: String): PlayHistoryEntry? =
            song(json)?.let { PlayHistoryEntry(eventId, it, json) }

        /**
         * Reads what the preferences kept: the song with the listen's ID and
         * time next to its fields, under the web's names. Entries of older
         * versions lack both.
         */
        fun kept(entry: String): CoordinationHistoryImportEntriesItem? {
            val song = song(entry) ?: return null
            val listen = JSONObject(entry)
            return CoordinationHistoryImportEntriesItem(
                eventId = listen.optString("historyEventId").ifEmpty { null },
                playedAt = listen.optLong("historyPlayedAt").takeIf { it > 0 },
                song = encode(song),
            )
        }

        private fun song(json: String): Song? =
            runCatching { SubsonicJson.json.decodeFromString(Song.serializer(), json) }.getOrNull()
    }
}
