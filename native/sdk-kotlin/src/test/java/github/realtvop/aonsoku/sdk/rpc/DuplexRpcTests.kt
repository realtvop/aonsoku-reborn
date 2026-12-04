package github.realtvop.aonsoku.sdk.rpc

import kotlinx.coroutines.CompletableDeferred
import kotlinx.coroutines.ExperimentalCoroutinesApi
import kotlinx.coroutines.async
import kotlinx.coroutines.cancelAndJoin
import kotlinx.coroutines.flow.collect
import kotlinx.coroutines.launch
import kotlinx.coroutines.test.StandardTestDispatcher
import kotlinx.coroutines.test.runCurrent
import kotlinx.coroutines.test.runTest
import kotlinx.serialization.Serializable
import kotlinx.serialization.builtins.serializer
import org.json.JSONObject
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertTrue
import org.junit.Test

@OptIn(ExperimentalCoroutinesApi::class)
class DuplexRpcTests {
    @Serializable
    class DomainFailure(val code: String) : Exception()

    @Test
    fun unarySuccessAndTypedFailure() = runTest {
        val wire = MemoryTransport()
        EffectRpcClient(wire).use { client ->
            val call = async {
                client.callUnary("echo", "音楽 🎵", String.serializer(), String.serializer())
            }
            runCurrent()
            val request = wire.sent.single().getJSONObject("m")
            assertEquals(0, wire.sent.single().getInt("c"))
            assertEquals("Request", request.getString("_tag"))
            assertEquals("echo", request.getString("tag"))
            assertEquals("音楽 🎵", request.getString("payload"))
            assertEquals(0, request.getJSONArray("headers").length())
            val id = JSONObject.quote(request.getString("id"))
            wire.deliver(0, """{"_tag":"Exit","requestId":$id,"exit":{"_tag":"Success","value":"音楽 🎵"}}""")
            assertEquals("音楽 🎵", call.await())

            val failure = async {
                runCatching {
                    client.callUnary("missing", RpcVoid, RpcVoid.serializer(), String.serializer(), DomainFailure.serializer())
                }.exceptionOrNull()
            }
            runCurrent()
            assertTrue(wire.lastMessage.isNull("payload"))
            val failureId = wire.requestId
            wire.deliver(0, """{"_tag":"Exit","requestId":$failureId,"exit":{"_tag":"Failure","cause":[{"_tag":"Fail","error":{"code":"missing"}}]}}""")
            assertEquals("missing", (failure.await() as DomainFailure).code)
        }
    }

    @Test
    fun coreStreamAcknowledgesOnlyAfterTheWholeChunkIsConsumed() = runTest {
        val wire = MemoryTransport()
        EffectRpcClient(wire).use { client ->
            val allowCollector = CompletableDeferred<Unit>()
            val items = mutableListOf<Int>()
            val job = launch {
                client.callStream("numbers", RpcVoid, RpcVoid.serializer(), Int.serializer()).collect {
                    if (it == 2) allowCollector.await()
                    items.add(it)
                }
            }
            runCurrent()
            val id = wire.requestId
            wire.deliver(0, """{"_tag":"Chunk","requestId":$id,"values":[1,2]}""")
            runCurrent()
            for (item in 3..5) wire.deliver(0, """{"_tag":"Chunk","requestId":$id,"values":[$item]}""")
            assertEquals(listOf(1), items)
            assertEquals(listOf("Request"), wire.tags)
            allowCollector.complete(Unit)
            runCurrent()
            assertEquals(listOf(1, 2, 3, 4, 5), items)
            assertEquals(listOf("Request", "Ack", "Ack", "Ack", "Ack"), wire.tags)
            assertEquals(id, JSONObject.quote(wire.lastMessage.getString("requestId")))
            wire.deliver(0, """{"_tag":"Exit","requestId":$id,"exit":{"_tag":"Success","value":null}}""")
            job.join()
        }
    }

    @Test
    fun coreStreamInterruptsAPeerThatExceedsTheDefaultWindow() = runTest {
        val wire = MemoryTransport()
        EffectRpcClient(wire).use { client ->
            val allowCollector = CompletableDeferred<Unit>()
            val failure = async {
                runCatching {
                    client.callStream("numbers", RpcVoid, RpcVoid.serializer(), Int.serializer()).collect {
                        allowCollector.await()
                    }
                }.exceptionOrNull()
            }
            runCurrent()
            val id = wire.requestId
            for (item in 1..5) wire.deliver(0, """{"_tag":"Chunk","requestId":$id,"values":[$item]}""")
            assertEquals(listOf("Request", "Interrupt"), wire.tags)
            allowCollector.complete(Unit)
            assertEquals("protocolError", (failure.await() as RpcDefectException).code)
        }
    }

    @Test
    fun reverseUnaryAndStreamUseChannelOneAndWaitForEachAck() = runTest {
        val wire = MemoryTransport()
        HostRpcServer(wire, StandardTestDispatcher(testScheduler)).use { host ->
            host.registerUnary("label", String.serializer(), String.serializer()) { "native $it" }
            host.registerStream("numbers", RpcVoid.serializer(), Int.serializer()) { _, emit ->
                emit(listOf(1, 2))
                emit(listOf(3))
            }
            wire.deliver(1, """{"_tag":"Request","id":7,"tag":"label","payload":"🎵","headers":[]}""")
            runCurrent()
            assertEquals(1, wire.sent.single().getInt("c"))
            assertEquals(7, wire.lastMessage.getInt("requestId"))
            assertEquals("native 🎵", wire.lastMessage.getJSONObject("exit").getString("value"))

            wire.deliver(1, """{"_tag":"Request","id":8,"tag":"numbers","payload":null,"headers":[]}""")
            runCurrent()
            assertEquals(listOf("Exit", "Chunk"), wire.tags)
            assertEquals(2, wire.lastMessage.getJSONArray("values").length())
            wire.deliver(1, """{"_tag":"Ack","requestId":8.0}""")
            runCurrent()
            assertEquals(listOf("Exit", "Chunk", "Chunk"), wire.tags)
            assertEquals(3, wire.lastMessage.getJSONArray("values").getInt(0))
            wire.deliver(1, """{"_tag":"Ack","requestId":8}""")
            runCurrent()
            assertEquals(listOf("Exit", "Chunk", "Chunk", "Exit"), wire.tags)
            assertEquals("Success", wire.lastMessage.getJSONObject("exit").getString("_tag"))
            assertTrue(wire.lastMessage.getJSONObject("exit").isNull("value"))
        }
    }

    @Test
    fun cancellingEitherDirectionInterruptsOnlyTheActiveCall() = runTest {
        val wire = MemoryTransport()
        EffectRpcSdk(wire, StandardTestDispatcher(testScheduler)).use { sdk ->
            val unary = launch {
                sdk.client.callUnary("wait", RpcVoid, RpcVoid.serializer(), RpcVoid.serializer())
            }
            val stream = launch {
                sdk.client.callStream("wait", RpcVoid, RpcVoid.serializer(), Int.serializer()).collect {}
            }
            runCurrent()
            val ids = wire.sent.map { it.getJSONObject("m").getString("id") }
            unary.cancelAndJoin()
            stream.cancelAndJoin()
            assertEquals(listOf("Request", "Request", "Interrupt", "Interrupt"), wire.tags)
            assertEquals(ids, wire.sent.takeLast(2).map {
                assertEquals(0, it.getInt("c"))
                it.getJSONObject("m").getString("requestId")
            })

            var cancelled = false
            sdk.host.registerStream("wait", RpcVoid.serializer(), Int.serializer()) { _, emit ->
                try {
                    emit(listOf(42))
                } finally {
                    cancelled = true
                }
            }
            wire.deliver(1, """{"_tag":"Request","id":"host","tag":"wait","payload":null,"headers":[]}""")
            runCurrent()
            assertEquals("Chunk", wire.tags.last())
            assertFalse(cancelled)
            val beforeInterrupt = wire.sent.size
            wire.deliver(1, """{"_tag":"Interrupt","requestId":"host"}""")
            runCurrent()
            assertTrue(cancelled)
            assertEquals(beforeInterrupt, wire.sent.size)
        }
    }

    @Test
    fun pingPongAndRemoteDefects() = runTest {
        val wire = MemoryTransport()
        EffectRpcSdk(wire, StandardTestDispatcher(testScheduler)).use { sdk ->
            wire.deliver(1, """{"_tag":"Ping"}""")
            assertEquals(1, wire.sent.single().getInt("c"))
            assertEquals(listOf("Pong"), wire.tags)

            val failed = async {
                runCatching {
                    sdk.client.callUnary("wait", RpcVoid, RpcVoid.serializer(), RpcVoid.serializer())
                }.exceptionOrNull()
            }
            runCurrent()
            wire.deliver(0, """{"_tag":"Defect","defect":{"code":"js","message":"boom","stack":"trace"}}""")
            val defect = failed.await() as RpcDefectException
            assertEquals("js", defect.code)
            assertEquals("boom", defect.message)
            assertEquals("trace", defect.jsStack)
            assertEquals(listOf("Pong", "Request"), wire.tags)
        }
    }

    private class MemoryTransport : RpcFrameTransport {
        private val handlers = mutableListOf<(String) -> Unit>()
        val sent = mutableListOf<JSONObject>()
        val lastMessage: JSONObject get() = sent.last().getJSONObject("m")
        val requestId: String get() = JSONObject.quote(lastMessage.getString("id"))
        val tags: List<String> get() = sent.map { it.getJSONObject("m").getString("_tag") }

        override fun sendFrame(utf8Json: String) {
            sent.add(JSONObject(utf8Json))
        }

        override fun onFrame(handler: (String) -> Unit): () -> Unit {
            handlers.add(handler)
            return { handlers.remove(handler) }
        }

        fun deliver(channel: Int, message: String) {
            handlers.toList().forEach { it("""{"c":$channel,"m":$message}""") }
        }
    }
}
