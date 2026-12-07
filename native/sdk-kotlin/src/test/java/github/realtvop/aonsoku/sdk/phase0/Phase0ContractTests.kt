package github.realtvop.aonsoku.sdk.phase0

import github.realtvop.aonsoku.sdk.rpc.EffectRpcSdk
import github.realtvop.aonsoku.sdk.rpc.RpcChannel
import github.realtvop.aonsoku.sdk.rpc.RpcExit
import github.realtvop.aonsoku.sdk.rpc.RpcFrameTransport
import github.realtvop.aonsoku.sdk.rpc.RpcMessage
import github.realtvop.aonsoku.sdk.rpc.RpcVoid
import github.realtvop.aonsoku.sdk.rpc.decodeFrame
import github.realtvop.aonsoku.sdk.rpc.rpcJson
import kotlinx.coroutines.CompletableDeferred
import kotlinx.coroutines.ExperimentalCoroutinesApi
import kotlinx.coroutines.Job
import kotlinx.coroutines.async
import kotlinx.coroutines.awaitCancellation
import kotlinx.coroutines.cancelAndJoin
import kotlinx.coroutines.channels.Channel
import kotlinx.coroutines.currentCoroutineContext
import kotlinx.coroutines.job
import kotlinx.coroutines.launch
import kotlinx.coroutines.test.StandardTestDispatcher
import kotlinx.coroutines.test.runCurrent
import kotlinx.coroutines.test.runTest
import kotlinx.serialization.KSerializer
import kotlinx.serialization.Serializable
import kotlinx.serialization.builtins.serializer
import kotlinx.serialization.json.JsonElement
import kotlinx.serialization.json.JsonNull
import kotlinx.serialization.json.JsonPrimitive
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertTrue
import org.junit.Test

@OptIn(ExperimentalCoroutinesApi::class)
class Phase0ContractTests {
    @Test
    fun generatedClientAndDispatcherHandleUnaryAndBidirectionalCancellation() = runTest {
        val peer = CorePeer()
        EffectRpcSdk(peer, StandardTestDispatcher(testScheduler)).use { sdk ->
            val client = Phase0CoreClient(sdk.client)
            val started = CompletableDeferred<Pair<String, Job>>()
            val finished = CompletableDeferred<Unit>()
            Phase0HostDispatcher.register(sdk.host, object : Phase0HostService {
                override suspend fun fetchLabel(payload: HostFetchLabelPayload): String = "native:${payload.text}"

                override suspend fun awaitCancel(payload: HostAwaitCancelPayload): String {
                    started.complete(payload.label to currentCoroutineContext().job)
                    try {
                        awaitCancellation()
                    } finally {
                        finished.complete(Unit)
                    }
                }
            })

            val text = "音楽 🎵"
            val echo = async { client.echo(CoreEchoPayload(text)) }
            val echoRequest = peer.request("echo")
            assertEquals(CoreEchoPayload(text), rpcJson.decodeFromJsonElement(CoreEchoPayload.serializer(), echoRequest.payload))
            peer.reply(RpcChannel.CORE, RpcMessage.Exit(echoRequest.id, RpcExit.Success(JsonPrimitive(text))))
            assertEquals(text, echo.await())

            val callHost = async { client.callHost(CoreCallHostPayload(text)) }
            val callRequest = peer.request("callHost")
            val fetchId = JsonPrimitive(1)
            peer.reply(RpcChannel.HOST, RpcMessage.Request(fetchId, "Host.fetchLabel", callRequest.payload, emptyList()))
            val hostExit = peer.next(RpcChannel.HOST) as RpcMessage.Exit
            assertEquals(fetchId, hostExit.requestId)
            assertEquals(RpcExit.Success(JsonPrimitive("native:$text")), hostExit.exit)
            peer.reply(RpcChannel.CORE, RpcMessage.Exit(callRequest.id, hostExit.exit))
            assertEquals("native:$text", callHost.await())

            val call = launch { client.slowCancellable(CoreSlowCancellablePayload(text)) }
            val slow = peer.request("slowCancellable")
            val waitId = JsonPrimitive(2)
            peer.reply(RpcChannel.HOST, RpcMessage.Request(waitId, "Host.awaitCancel", slow.payload, emptyList()))
            val (label, hostJob) = started.await()
            assertEquals(text, label)
            assertTrue(hostJob.isActive)

            call.cancelAndJoin()
            assertTrue(call.isCancelled)
            assertEquals(RpcMessage.Interrupt(slow.id), peer.next(RpcChannel.CORE))
            assertFalse(hostJob.isCancelled)
            peer.reply(RpcChannel.HOST, RpcMessage.Interrupt(waitId))
            hostJob.join()
            assertTrue(hostJob.isCancelled)
            assertTrue(finished.isCompleted)
            assertTrue(peer.sent.tryReceive().isFailure)
        }
    }

    @Test
    fun generatedFlowDecodesTenThousandSongsAndAcksEachConsumedChunk() = runTest {
        val peer = CorePeer()
        EffectRpcSdk(peer).use { sdk ->
            val client = Phase0CoreClient(sdk.client)
            val allowFirstAck = CompletableDeferred<Unit>()
            var received = 0
            val job = launch {
                client.streamSongs(CoreStreamSongsPayload(10_000)).collect { song ->
                    assertEquals(sampleSong(++received), song)
                    if (received == 200) allowFirstAck.await()
                }
            }
            val request = peer.request("streamSongs")
            assertEquals(CoreStreamSongsPayload(10_000), rpcJson.decodeFromJsonElement(CoreStreamSongsPayload.serializer(), request.payload))
            repeat(50) { batch ->
                val values = (1..200).map { offset ->
                    rpcJson.encodeToJsonElement(Song.serializer(), sampleSong(batch * 200 + offset))
                }
                peer.reply(RpcChannel.CORE, RpcMessage.Chunk(request.id, values))
                if (batch == 0) {
                    runCurrent()
                    assertEquals(200, received)
                    assertTrue(peer.sent.tryReceive().isFailure)
                    allowFirstAck.complete(Unit)
                }
                assertEquals(RpcMessage.Ack(request.id), peer.next(RpcChannel.CORE))
                assertEquals((batch + 1) * 200, received)
            }
            peer.reply(RpcChannel.CORE, RpcMessage.Exit(request.id, RpcExit.Success(JsonNull)))
            job.join()
            assertEquals(10_000, received)
            assertTrue(peer.sent.tryReceive().isFailure)
        }
    }

    @Test
    fun goldenContractVectorsRoundTripThroughGeneratedSerializers() {
        val source = checkNotNull(javaClass.getResourceAsStream("/contract-vectors.json"))
            .bufferedReader().use { it.readText() }
        val vectors = rpcJson.decodeFromString<ContractVectors>(source)
        assertEquals(1, vectors.version)
        assertEquals(0, vectors.core.channel)
        assertEquals(1, vectors.host.channel)
        assertEquals(3, vectors.core.schemas.size)
        assertTrue(vectors.host.schemas.isEmpty())
        assertRoundTrips(vectors.core.schemas.getValue("Song"), Song.serializer())
        assertRoundTrips(vectors.core.schemas.getValue("Phase0Event"), Phase0Event.serializer())
        assertRoundTrips(vectors.core.schemas.getValue("Phase0Status"), Phase0EventLabelChangedStatus.serializer())

        val core = vectors.core.rpcs
        assertEquals(5, core.size)
        core.getValue("echo").assertPayloadAndSuccess(CoreEchoPayload.serializer(), String.serializer())
        val callHost = core.getValue("callHost")
        callHost.assertPayloadAndSuccess(CoreCallHostPayload.serializer(), String.serializer())
        assertRoundTrips(checkNotNull(callHost.error), CoreCallHostErrorException.Serializer)
        core.getValue("cleanupCount").assertPayloadAndSuccess(RpcVoid.serializer(), Long.serializer())
        core.getValue("slowCancellable").assertPayloadAndSuccess(CoreSlowCancellablePayload.serializer(), String.serializer())
        val streamSongs = core.getValue("streamSongs")
        assertTrue(streamSongs.stream)
        streamSongs.assertPayloadAndSuccess(CoreStreamSongsPayload.serializer(), Song.serializer())

        val host = vectors.host.rpcs
        assertEquals(2, host.size)
        host.getValue("Host.fetchLabel").assertPayloadAndSuccess(HostFetchLabelPayload.serializer(), String.serializer())
        host.getValue("Host.awaitCancel").assertPayloadAndSuccess(HostAwaitCancelPayload.serializer(), String.serializer())
    }

    private fun sampleSong(index: Int) = Song(
        id = "song-$index",
        title = "夜の曲 $index",
        artist = "Artist ${index % 64}",
        album = "Album ${(index + 11) / 12}",
        duration = (160 + index % 180).toLong(),
        track = if (index % 13 == 0) null else ((index - 1) % 12 + 1).toLong(),
        coverArtId = if (index % 17 == 0) null else "cover-${(index + 11) / 12}",
        starred = index % 7 == 0,
    )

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

        suspend fun request(expectedTag: String): RpcMessage.Request {
            val request = next(RpcChannel.CORE) as RpcMessage.Request
            assertEquals(expectedTag, request.tag)
            return request
        }
    }
}

@Serializable
internal data class ContractVectors(val version: Int, val core: VectorChannel, val host: VectorChannel)

@Serializable
internal data class VectorChannel(
    val channel: Int,
    val schemas: Map<String, List<JsonElement>>,
    val groups: List<VectorGroup>,
) {
    val rpcs: Map<String, RpcVector>
        get() = groups.flatMap { it.rpcs }.associateBy { it.tag }
}

@Serializable
internal data class VectorGroup(val rpcs: List<RpcVector>)

@Serializable
internal data class RpcVector(
    val tag: String,
    val stream: Boolean,
    val payload: List<JsonElement>,
    val success: List<JsonElement>,
    val error: List<JsonElement>? = null,
) {
    fun <P, S> assertPayloadAndSuccess(payloadType: KSerializer<P>, successType: KSerializer<S>) {
        assertRoundTrips(payload, payloadType)
        assertRoundTrips(success, successType)
    }
}

private fun <T> assertRoundTrips(samples: List<JsonElement>, serializer: KSerializer<T>) {
    assertTrue(samples.isNotEmpty())
    for (sample in samples) {
        val decoded = rpcJson.decodeFromJsonElement(serializer, sample)
        assertEquals(sample, rpcJson.encodeToJsonElement(serializer, decoded))
    }
}
