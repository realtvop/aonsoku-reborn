package github.realtvop.aonsoku.player

import github.realtvop.aonsoku.data.api.SubsonicJson
import github.realtvop.aonsoku.data.model.Song
import kotlinx.serialization.json.JsonElement
import kotlinx.serialization.json.JsonObject
import kotlinx.serialization.json.JsonPrimitive
import kotlinx.serialization.json.jsonObject
import java.util.UUID

/**
 * One listen as the play history stores it: the whole song, so it shows
 * without looking it up, with a UUID and the time the listen started next to
 * its fields, under the web's names. Entries of older versions lack both.
 */
internal object PlayHistoryEntries {
    private const val EVENT_ID = "historyEventId"
    private const val PLAYED_AT = "historyPlayedAt"

    /** [startedAt] is in ms. */
    fun encode(song: Song, startedAt: Long): String = encode(
        song,
        mapOf(
            EVENT_ID to JsonPrimitive(UUID.randomUUID().toString()),
            PLAYED_AT to JsonPrimitive(startedAt),
        ),
    )

    fun decode(entry: String): Song? =
        runCatching { SubsonicJson.json.decodeFromString(Song.serializer(), entry) }.getOrNull()

    /** The same listen of the song [copies] has for its ID; [entry] itself without one. */
    fun replace(entry: String, copies: Map<String, Song>): String {
        val copy = decode(entry)?.let { copies[it.id] } ?: return entry
        val listen = SubsonicJson.json.parseToJsonElement(entry).jsonObject
            .filterKeys { it == EVENT_ID || it == PLAYED_AT }
        return encode(copy, listen)
    }

    private fun encode(song: Song, listen: Map<String, JsonElement>): String =
        JsonObject(SubsonicJson.json.encodeToJsonElement(Song.serializer(), song).jsonObject + listen).toString()
}
