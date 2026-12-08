package github.realtvop.aonsoku.data.api

import kotlinx.serialization.builtins.ListSerializer
import kotlinx.serialization.json.Json
import kotlinx.serialization.serializer

/** The lenient JSON the app uses for the media models it stores and caches. */
object SubsonicJson {
    val json = Json {
        ignoreUnknownKeys = true
        isLenient = true
        coerceInputValues = true
        explicitNulls = false
    }

    inline fun <reified T> encodeList(items: List<T>): String =
        json.encodeToString(ListSerializer(serializer<T>()), items)

    inline fun <reified T> decodeList(raw: String): List<T> =
        runCatching { json.decodeFromString(ListSerializer(serializer<T>()), raw) }
            .getOrDefault(emptyList())
}
