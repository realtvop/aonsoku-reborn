package github.realtvop.aonsoku.plugins.core

import github.realtvop.aonsoku.sdk.generated.HostHttpRequest
import github.realtvop.aonsoku.sdk.generated.HostHttpResponse
import github.realtvop.aonsoku.sdk.generated.HostLyricsClearSongDataPayload
import github.realtvop.aonsoku.sdk.generated.HostLyricsGetCachedTextPayload
import github.realtvop.aonsoku.sdk.generated.HostLyricsGetChoicePayload
import github.realtvop.aonsoku.sdk.generated.HostLyricsGetStructuredPayload
import github.realtvop.aonsoku.sdk.generated.HostLyricsSaveCachedTextPayload
import github.realtvop.aonsoku.sdk.generated.HostLyricsSaveChoicePayload
import github.realtvop.aonsoku.sdk.generated.HostLyricsSaveStructuredPayload
import github.realtvop.aonsoku.sdk.generated.HostLyricsService
import github.realtvop.aonsoku.sdk.generated.HostService
import github.realtvop.aonsoku.sdk.generated.HostDownloadEvent
import github.realtvop.aonsoku.sdk.generated.HostDownloadRequest
import github.realtvop.aonsoku.sdk.generated.HostSecureDeletePayload
import github.realtvop.aonsoku.sdk.generated.HostSecureGetPayload
import github.realtvop.aonsoku.sdk.generated.HostSecureSetPayload
import github.realtvop.aonsoku.sdk.generated.HostSqlTransactionPayload
import github.realtvop.aonsoku.sdk.generated.HostWebSocketEvent
import github.realtvop.aonsoku.sdk.generated.HostWebSocketRequest
import github.realtvop.aonsoku.sdk.generated.HostWsClosePayload
import github.realtvop.aonsoku.sdk.generated.HostWsSendPayload
import github.realtvop.aonsoku.sdk.generated.SqlExecuteResult
import github.realtvop.aonsoku.sdk.generated.SqlQueryResult
import github.realtvop.aonsoku.sdk.generated.SqlStatement
import github.realtvop.aonsoku.sdk.rpc.RpcFrameTransport
import kotlinx.coroutines.async
import kotlinx.coroutines.channels.Channel
import kotlinx.coroutines.runBlocking
import kotlinx.coroutines.withTimeout
import org.json.JSONObject
import org.junit.Assert.assertEquals
import org.junit.Assert.assertTrue
import org.junit.Test

class CoreBridgeTest {
    @Test
    fun registersCoreClientsAndHostHandlersOnTheSameTransport() = runBlocking {
        withTimeout(5_000) {
            val transport = CorePeer()
            val host = TestHost()
            CoreRuntimeBridge(transport, host, host).use { bridge ->
                val queue = async { bridge.client.queue.needsReplacementConfirmation() }
                val queueRequest = transport.next(channel = 0, type = "Request")
                assertEquals("Queue.needsReplacementConfirmation", queueRequest.getString("tag"))
                transport.succeed(queueRequest.getString("id"), true)
                assertTrue(queue.await())

                val lyrics = async { bridge.client.lyrics.clearNegativeCache() }
                val lyricsRequest = transport.next(channel = 0, type = "Request")
                assertEquals("Lyrics.clearNegativeCache", lyricsRequest.getString("tag"))

                transport.deliver(1, """
                    {"_tag":"Request","id":1,"tag":"Host.httpRequest","headers":[],"payload":{
                        "body":null,"headers":{},"method":"GET","timeoutMs":1000,"url":"https://lyrics.example.test"
                    }}
                """.trimIndent())
                val http = transport.next(channel = 1, type = "Exit")
                assertEquals(1, http.getInt("requestId"))
                val httpResult = http.getJSONObject("exit").getJSONObject("value")
                assertEquals("https://lyrics.example.test", httpResult.getString("body"))
                assertEquals(200, httpResult.getInt("status"))

                transport.deliver(1, """
                    {"_tag":"Request","id":2,"tag":"HostLyrics.getChoice","headers":[],"payload":{"songKey":"track"}}
                """.trimIndent())
                val storage = transport.next(channel = 1, type = "Exit")
                assertEquals(2, storage.getInt("requestId"))
                assertEquals("Success", storage.getJSONObject("exit").getString("_tag"))
                assertTrue(storage.getJSONObject("exit").isNull("value"))

                transport.succeed(lyricsRequest.getString("id"), JSONObject.NULL)
                lyrics.await()
            }
            assertEquals(0, transport.subscriberCount)
        }
    }

    private class CorePeer : RpcFrameTransport {
        private val handlers = mutableListOf<(String) -> Unit>()
        private val sent = Channel<JSONObject>(Channel.UNLIMITED)
        val subscriberCount: Int get() = handlers.size

        override fun sendFrame(utf8Json: String) {
            check(sent.trySend(JSONObject(utf8Json)).isSuccess)
        }

        override fun onFrame(handler: (String) -> Unit): () -> Unit {
            handlers.add(handler)
            return { handlers.remove(handler) }
        }

        fun deliver(channel: Int, message: String) {
            handlers.toList().forEach { it("""{"c":$channel,"m":$message}""") }
        }

        fun succeed(id: String, value: Any) {
            deliver(0, """
                {"_tag":"Exit","requestId":${JSONObject.quote(id)},"exit":{"_tag":"Success","value":$value}}
            """.trimIndent())
        }

        suspend fun next(channel: Int, type: String): JSONObject {
            val frame = sent.receive()
            assertEquals(channel, frame.getInt("c"))
            return frame.getJSONObject("m").also { assertEquals(type, it.getString("_tag")) }
        }
    }

    private class TestHost : HostService, HostLyricsService {
        override suspend fun downloadToFile(payload: HostDownloadRequest, emit: suspend (List<HostDownloadEvent>) -> Unit): Unit = error("Unexpected downloadToFile")
        override suspend fun secureDelete(payload: HostSecureDeletePayload): Unit = error("Unexpected secureDelete")
        override suspend fun secureGet(payload: HostSecureGetPayload): String? = null
        override suspend fun secureSet(payload: HostSecureSetPayload): Unit = error("Unexpected secureSet")
        override suspend fun sqlExecute(payload: SqlStatement): SqlExecuteResult = error("Unexpected sqlExecute")
        override suspend fun sqlQuery(payload: SqlStatement): SqlQueryResult = error("Unexpected sqlQuery")
        override suspend fun sqlTransaction(payload: HostSqlTransactionPayload): List<SqlExecuteResult> = error("Unexpected sqlTransaction")
        override suspend fun wsClose(payload: HostWsClosePayload): Unit = error("Unexpected wsClose")
        override suspend fun wsConnect(payload: HostWebSocketRequest, emit: suspend (List<HostWebSocketEvent>) -> Unit): Unit = error("Unexpected wsConnect")
        override suspend fun wsSend(payload: HostWsSendPayload): Unit = error("Unexpected wsSend")

        override suspend fun httpRequest(payload: HostHttpRequest): HostHttpResponse =
            HostHttpResponse(body = payload.url, headers = emptyMap(), status = 200)

        override suspend fun getChoice(payload: HostLyricsGetChoicePayload): Nothing? {
            assertEquals("track", payload.songKey)
            return null
        }

        override suspend fun clearSongData(payload: HostLyricsClearSongDataPayload): Unit = error("Unexpected clear")
        override suspend fun getCachedText(payload: HostLyricsGetCachedTextPayload): Nothing = error("Unexpected cache read")
        override suspend fun getStructured(payload: HostLyricsGetStructuredPayload): Nothing = error("Unexpected structured read")
        override suspend fun saveCachedText(payload: HostLyricsSaveCachedTextPayload): Unit = error("Unexpected cache write")
        override suspend fun saveChoice(payload: HostLyricsSaveChoicePayload): Unit = error("Unexpected choice write")
        override suspend fun saveStructured(payload: HostLyricsSaveStructuredPayload): Unit = error("Unexpected structured write")
    }
}
