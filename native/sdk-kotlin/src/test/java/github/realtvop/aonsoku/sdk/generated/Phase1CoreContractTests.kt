package github.realtvop.aonsoku.sdk.generated

import github.realtvop.aonsoku.sdk.phase0.ContractVectors
import github.realtvop.aonsoku.sdk.rpc.EffectRpcSdk
import github.realtvop.aonsoku.sdk.rpc.RpcCause
import github.realtvop.aonsoku.sdk.rpc.RpcChannel
import github.realtvop.aonsoku.sdk.rpc.RpcExit
import github.realtvop.aonsoku.sdk.rpc.RpcFrameTransport
import github.realtvop.aonsoku.sdk.rpc.RpcMessage
import github.realtvop.aonsoku.sdk.rpc.RpcVoid
import github.realtvop.aonsoku.sdk.rpc.decodeFrame
import github.realtvop.aonsoku.sdk.rpc.rpcJson
import kotlinx.coroutines.async
import kotlinx.coroutines.channels.Channel
import kotlinx.coroutines.flow.toList
import kotlinx.coroutines.test.StandardTestDispatcher
import kotlinx.coroutines.test.runTest
import kotlinx.serialization.KSerializer
import kotlinx.serialization.builtins.ListSerializer
import kotlinx.serialization.builtins.nullable
import kotlinx.serialization.builtins.serializer
import kotlinx.serialization.json.JsonArray
import kotlinx.serialization.json.JsonElement
import kotlinx.serialization.json.JsonNull
import kotlinx.serialization.json.JsonObject
import kotlinx.serialization.json.JsonPrimitive
import kotlinx.serialization.json.jsonArray
import kotlinx.serialization.json.jsonObject
import org.junit.Assert.assertEquals
import org.junit.Assert.assertNull
import org.junit.Assert.assertTrue
import org.junit.Assert.fail
import org.junit.Test

class Phase1CoreContractTests {
    @Test
    fun generatedQueueAndLyricsUseDuplexFrames() = runTest {
        val vectors = loadVectors()
        val core = vectors.core.rpcs
        val hostVectors = vectors.host.rpcs
        val transport = CorePeer()
        val host = LyricsHost()
        EffectRpcSdk(transport, StandardTestDispatcher(testScheduler)).use { sdk ->
            val client = CoreRpcClient(sdk.client)
            HostRpcDispatcher.register(sdk.host, host, host)

            val setContext = core.getValue("Queue.setContextQueue")
            val contextPayload = setContext.payload.first { it.jsonObject.getValue("songs").jsonArray.isNotEmpty() }
            val contextResult = setContext.success.first {
                (it.jsonObject["action"] as? JsonObject)?.get("_tag") == JsonPrimitive("loadSong")
            }
            val context = async {
                client.queue.setContextQueue(rpcJson.decodeFromJsonElement(QueueSetContextQueuePayload.serializer(), contextPayload))
            }
            val contextRequest = transport.request("Queue.setContextQueue")
            assertEquals(contextPayload, contextRequest.payload)
            transport.reply(RpcChannel.CORE, RpcMessage.Exit(contextRequest.id, RpcExit.Success(contextResult)))
            assertEquals(contextResult, rpcJson.encodeToJsonElement(QueueAddToUserQueueSuccess.serializer(), context.await()))

            val state = contextResult.jsonObject.getValue("state")
            val watched = async { client.queue.watchState().toList() }
            val watchRequest = transport.request("Queue.watchState")
            assertEquals(JsonNull, watchRequest.payload)
            transport.reply(RpcChannel.CORE, RpcMessage.Chunk(watchRequest.id, listOf(state)))
            assertEquals(RpcMessage.Ack(watchRequest.id), transport.next(RpcChannel.CORE))
            transport.reply(RpcChannel.CORE, RpcMessage.Exit(watchRequest.id, RpcExit.Success(JsonNull)))
            assertEquals(
                listOf(rpcJson.decodeFromJsonElement(QueueAddToUserQueueSuccessState.serializer(), state)),
                watched.await(),
            )

            val next = core.getValue("Queue.next")
            val failure = checkNotNull(next.error).single()
            val typedError = async {
                try {
                    client.queue.next(QueueNextPayload())
                    fail("Expected a tagged queue error")
                } catch (error: QueueNextErrorException) {
                    assertEquals(failure, rpcJson.encodeToJsonElement(QueueNextErrorException.Serializer, error))
                }
            }
            val nextRequest = transport.request("Queue.next")
            transport.reply(RpcChannel.CORE, RpcMessage.Exit(nextRequest.id, RpcExit.Failure(listOf(RpcCause.Fail(failure)))))
            typedError.await()

            val load = core.getValue("Lyrics.load")
            val loadPayload = load.payload.first()
            val lyrics = async { client.lyrics.load(rpcJson.decodeFromJsonElement(LyricsLoadPayload.serializer(), loadPayload)) }
            val loadRequest = transport.request("Lyrics.load")
            assertEquals(loadPayload, loadRequest.payload)

            val http = hostVectors.getValue("Host.httpRequest")
            val httpPayload = http.payload.first { it.jsonObject.getValue("headers").jsonObject.isNotEmpty() }
            val httpResult = transport.callHost("Host.httpRequest", httpPayload, 1)
            assertEquals(rpcJson.decodeFromJsonElement(HostHttpRequest.serializer(), httpPayload), host.lastRequest)
            assertEquals(rpcJson.encodeToJsonElement(HostHttpResponse.serializer(), LyricsHost.response), httpResult)

            val save = hostVectors.getValue("HostLyrics.saveCachedText").payload.first()
            assertEquals(JsonNull, transport.callHost("HostLyrics.saveCachedText", save, 2))
            val get = hostVectors.getValue("HostLyrics.getCachedText").payload.first()
            assertEquals(save.jsonObject.getValue("text"), transport.callHost("HostLyrics.getCachedText", get, 3))

            val lyricsResult = load.success.first {
                it.jsonObject.getValue("result").jsonObject["_tag"] == JsonPrimitive("synced")
            }
            transport.reply(RpcChannel.CORE, RpcMessage.Exit(loadRequest.id, RpcExit.Success(lyricsResult)))
            assertEquals(lyricsResult, rpcJson.encodeToJsonElement(LyricsLoadSuccess.serializer(), lyrics.await()))
            assertTrue(transport.sent.tryReceive().isFailure)
        }
    }


    @Test
    fun goldenContractVectorsRoundTripThroughGeneratedSerializers() {
        val vectors = loadVectors()
        assertEquals(1, vectors.version)
        assertEquals(0, vectors.core.channel)
        assertEquals(1, vectors.host.channel)
        val golden = Phase1GoldenVectors(vectors)

        golden.schema("LyricsData", LyricsData.serializer())
        golden.schema("LyricsResult", LyricsResult.serializer())
        golden.schema("LyricsSettingsInput", LyricsSettingsInput.serializer())
        golden.schema("LyricsSongQuery", LyricsSongQuery.serializer())
        golden.schema("QueueSong", QueueSong.serializer())
        golden.schema("QueueSourceId", QueueSourceId.serializer())
        golden.schema("SubsonicLyricsParams", SubsonicLyricsParams.serializer())
        golden.schema("HostHttpRequest", HostHttpRequest.serializer())
        golden.schema("HostHttpResponse", HostHttpResponse.serializer())

        golden.rpc("Lyrics.clearNegativeCache", RpcVoid.serializer(), RpcVoid.serializer())
        golden.rpc("Lyrics.load", LyricsLoadPayload.serializer(), LyricsLoadSuccess.serializer(),
            LyricsLoadErrorException.Serializer)
        golden.rpc("Lyrics.parse", LyricsParsePayload.serializer(), LyricsResult.serializer())
        golden.rpc("Lyrics.searchCustom", LyricsSearchCustomPayload.serializer(), ListSerializer(LyricsSearchCustomSuccessItem.serializer()),
            LyricsSearchCustomErrorException.Serializer)
        golden.rpc("Lyrics.setChoice", LyricsSetChoicePayload.serializer(), RpcVoid.serializer(),
            LyricsSetChoiceErrorException.Serializer)
        golden.mutation("Queue.addToUserQueue", QueueAddToUserQueuePayload.serializer(), QueueAddToUserQueueErrorException.Serializer)
        golden.mutation("Queue.clear", RpcVoid.serializer(), QueueClearErrorException.Serializer)
        golden.rpc("Queue.exportHandoffState", RpcVoid.serializer(), QueueExportHandoffStateSuccess.serializer())
        golden.rpc("Queue.getState", RpcVoid.serializer(), QueueAddToUserQueueSuccessState.serializer())
        golden.mutation("Queue.markAsShuffled", QueueMarkAsShuffledPayload.serializer(), QueueMarkAsShuffledErrorException.Serializer)
        golden.rpc("Queue.needsReplacementConfirmation", RpcVoid.serializer(), Boolean.serializer())
        golden.mutation("Queue.next", QueueNextPayload.serializer(), QueueNextErrorException.Serializer)
        golden.mutation("Queue.onTrackEnded", RpcVoid.serializer(), QueueOnTrackEndedErrorException.Serializer)
        golden.rpc("Queue.peekNextDeterministic", RpcVoid.serializer(), QueueSong.serializer().nullable)
        golden.mutation("Queue.playAtIndex", QueuePlayAtIndexPayload.serializer(), QueuePlayAtIndexErrorException.Serializer)
        golden.mutation("Queue.previous", QueuePreviousPayload.serializer(), QueuePreviousErrorException.Serializer)
        golden.mutation("Queue.removeFromUserQueue", QueueRemoveFromUserQueuePayload.serializer(), QueueRemoveFromUserQueueErrorException.Serializer)
        golden.mutation("Queue.reorderContextQueue", QueueReorderContextQueuePayload.serializer(), QueueReorderContextQueueErrorException.Serializer)
        golden.mutation("Queue.reorderUserQueue", QueueReorderUserQueuePayload.serializer(), QueueReorderUserQueueErrorException.Serializer)
        golden.mutation("Queue.restoreState", QueueRestoreStatePayload.serializer(), QueueRestoreStateErrorException.Serializer)
        golden.mutation("Queue.setContextQueue", QueueSetContextQueuePayload.serializer(), QueueSetContextQueueErrorException.Serializer)
        golden.mutation("Queue.setLoopState", QueueSetLoopStatePayload.serializer(), QueueSetLoopStateErrorException.Serializer)
        golden.mutation("Queue.setShuffle", QueueSetShufflePayload.serializer(), QueueSetShuffleErrorException.Serializer)
        golden.mutation("Queue.updateContextQueue", QueueUpdateContextQueuePayload.serializer(), QueueUpdateContextQueueErrorException.Serializer)
        golden.rpc("Queue.watchState", RpcVoid.serializer(), QueueAddToUserQueueSuccessState.serializer())
        golden.rpc("Host.httpRequest", HostHttpRequest.serializer(), HostHttpResponse.serializer(),
            HostHttpRequestErrorException.Serializer)
        golden.rpc("HostLyrics.clearSongData", HostLyricsClearSongDataPayload.serializer(), RpcVoid.serializer(),
            HostLyricsClearSongDataErrorException.Serializer)
        golden.rpc("HostLyrics.getCachedText", HostLyricsGetCachedTextPayload.serializer(), HostLyricsGetCachedTextSuccess.serializer().nullable,
            HostLyricsGetCachedTextErrorException.Serializer)
        golden.rpc("HostLyrics.getChoice", HostLyricsGetChoicePayload.serializer(), HostLyricsGetChoiceSuccess.serializer().nullable,
            HostLyricsGetChoiceErrorException.Serializer)
        golden.rpc("HostLyrics.getStructured", HostLyricsGetStructuredPayload.serializer(), ListSerializer(HostLyricsGetStructuredSuccessItem.serializer()),
            HostLyricsGetStructuredErrorException.Serializer)
        golden.rpc("HostLyrics.saveCachedText", HostLyricsSaveCachedTextPayload.serializer(), RpcVoid.serializer(),
            HostLyricsSaveCachedTextErrorException.Serializer)
        golden.rpc("HostLyrics.saveChoice", HostLyricsSaveChoicePayload.serializer(), RpcVoid.serializer(),
            HostLyricsSaveChoiceErrorException.Serializer)
        golden.rpc("HostLyrics.saveStructured", HostLyricsSaveStructuredPayload.serializer(), RpcVoid.serializer(),
            HostLyricsSaveStructuredErrorException.Serializer)

        golden.assertComplete()
    }

    private fun loadVectors(): ContractVectors =
        checkNotNull(javaClass.getResourceAsStream("/core-contract-vectors.json")).bufferedReader().use {
            rpcJson.decodeFromString(it.readText())
        }

    private class CorePeer : RpcFrameTransport {
        private val handlers = mutableListOf<(String) -> Unit>()
        val sent = Channel<Pair<RpcChannel, RpcMessage>>(Channel.UNLIMITED)

        override fun sendFrame(utf8Json: String) {
            for (channel in RpcChannel.entries) {
                val message = decodeFrame(utf8Json, channel) ?: continue
                check(sent.trySend(channel to message).isSuccess)
                return
            }
            error("Frame has no RPC channel")
        }

        override fun onFrame(handler: (String) -> Unit): () -> Unit {
            handlers.add(handler)
            return { handlers.remove(handler) }
        }

        fun reply(channel: RpcChannel, message: RpcMessage) {
            val encoded = rpcJson.encodeToString(RpcMessage.serializer(), message)
            handlers.toList().forEach { it("""{"c":${channel.wire},"m":$encoded}""") }
        }

        suspend fun next(expectedChannel: RpcChannel): RpcMessage {
            val (channel, message) = sent.receive()
            assertEquals(expectedChannel, channel)
            return message
        }

        suspend fun request(expectedTag: String): RpcMessage.Request =
            (next(RpcChannel.CORE) as RpcMessage.Request).also { assertEquals(expectedTag, it.tag) }

        suspend fun callHost(tag: String, payload: JsonElement, number: Int): JsonElement {
            val id = JsonPrimitive(number)
            reply(RpcChannel.HOST, RpcMessage.Request(id, tag, payload, emptyList()))
            val exit = next(RpcChannel.HOST) as RpcMessage.Exit
            assertEquals(id, exit.requestId)
            return (exit.exit as RpcExit.Success).value
        }
    }

    private class LyricsHost : HostService, HostLyricsService {
        private val texts = mutableMapOf<Pair<String, String>, HostLyricsGetCachedTextSuccess>()
        var lastRequest: HostHttpRequest? = null
            private set

        override suspend fun httpRequest(payload: HostHttpRequest): HostHttpResponse {
            lastRequest = payload
            return response
        }

        override suspend fun getCachedText(payload: HostLyricsGetCachedTextPayload): HostLyricsGetCachedTextSuccess? =
            texts[payload.songKey to payload.cacheKey]

        override suspend fun saveCachedText(payload: HostLyricsSaveCachedTextPayload) {
            texts[payload.songKey to payload.cacheKey] = payload.text
        }

        override suspend fun clearSongData(payload: HostLyricsClearSongDataPayload): Unit = error("Unexpected clear")
        override suspend fun getChoice(payload: HostLyricsGetChoicePayload): Nothing = error("Unexpected choice lookup")
        override suspend fun saveChoice(payload: HostLyricsSaveChoicePayload): Unit = error("Unexpected choice save")
        override suspend fun getStructured(payload: HostLyricsGetStructuredPayload): Nothing = error("Unexpected structured lookup")
        override suspend fun saveStructured(payload: HostLyricsSaveStructuredPayload): Unit = error("Unexpected structured save")

        companion object {
            val response = HostHttpResponse(body = "lyrics", headers = mapOf("content-type" to "text/plain"), status = 200)
        }
    }
}

private class Phase1GoldenVectors(private val vectors: ContractVectors) {
    private val checkedRpcs = mutableSetOf<String>()
    private val checkedSchemas = mutableSetOf<String>()

    fun <T> schema(name: String, serializer: KSerializer<T>) {
        val channel = if (name.startsWith("Host")) vectors.host else vectors.core
        check(channel.schemas.getValue(name), serializer, name)
        checkedSchemas.add(name)
    }

    fun <P> mutation(tag: String, payload: KSerializer<P>, error: KSerializer<*>) {
        rpc(tag, payload, QueueAddToUserQueueSuccess.serializer(), error)
    }

    fun <P, S> rpc(tag: String, payload: KSerializer<P>, success: KSerializer<S>, error: KSerializer<*>? = null) {
        val channel = if (tag.startsWith("Host")) vectors.host else vectors.core
        val rpc = channel.rpcs.getValue(tag)
        assertEquals(tag == "Queue.watchState", rpc.stream)
        val optionalPayloadKeys = when (tag) {
            "Queue.setContextQueue" -> setOf("sourceId", "sourceName")
            "Lyrics.load" -> setOf("subsonic")
            else -> emptySet()
        }
        check(rpc.payload, payload, "$tag payload", optionalPayloadKeys)
        check(rpc.success, success, "$tag success")
        if (error == null) {
            assertNull(tag, rpc.error)
        } else {
            check(checkNotNull(rpc.error), error, "$tag error")
        }
        checkedRpcs.add(tag)
    }

    fun assertComplete() {
        assertEquals(vectors.core.rpcs.keys + vectors.host.rpcs.keys, checkedRpcs)
        assertEquals(vectors.core.schemas.keys + vectors.host.schemas.keys, checkedSchemas)
    }

    private fun <T> check(samples: List<JsonElement>, serializer: KSerializer<T>, label: String, optionalKeys: Set<String> = emptySet()) {
        assertTrue(label, samples.isNotEmpty())
        for (sample in samples) {
            val decoded = rpcJson.decodeFromJsonElement(serializer, sample)
            assertEquals(label, omitOptionalNulls(sample, optionalKeys), rpcJson.encodeToJsonElement(serializer, decoded))
        }
    }

    // The generated optionals encode null as a missing key. Required nullable fields keep null.
    private fun omitOptionalNulls(value: JsonElement, optionalKeys: Set<String> = emptySet()): JsonElement = when (value) {
        is JsonObject -> {
            val keys = if ("streamUrl" in value) optionalKeys + songOptionalKeys else optionalKeys
            JsonObject(value.filterNot { (key, child) -> key in keys && child == JsonNull }.mapValues { (key, child) ->
                omitOptionalNulls(child, if (key == "replayGain") replayGainOptionalKeys else emptySet())
            })
        }
        is JsonArray -> JsonArray(value.map { omitOptionalNulls(it) })
        else -> value
    }

    private companion object {
        val songOptionalKeys = setOf("albumId", "artistId", "cachedFileUri", "coverArtId", "extraJson", "replayGain")
        val replayGainOptionalKeys = setOf("albumGain", "albumPeak", "trackGain", "trackPeak")
    }
}
