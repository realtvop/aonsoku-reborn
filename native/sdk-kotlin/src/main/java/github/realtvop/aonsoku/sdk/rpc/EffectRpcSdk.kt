package github.realtvop.aonsoku.sdk.rpc

import java.io.Closeable
import java.util.UUID
import kotlinx.coroutines.CancellationException
import kotlinx.coroutines.CompletableDeferred
import kotlinx.coroutines.CoroutineDispatcher
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.NonCancellable
import kotlinx.coroutines.channels.Channel
import kotlinx.coroutines.currentCoroutineContext
import kotlinx.coroutines.ensureActive
import kotlinx.coroutines.flow.Flow
import kotlinx.coroutines.flow.flow
import kotlinx.coroutines.withContext
import kotlinx.serialization.DeserializationStrategy
import kotlinx.serialization.SerializationStrategy
import kotlinx.serialization.json.JsonElement
import kotlinx.serialization.json.JsonPrimitive

/** Both directions of a duplex RPC connection. Closing the SDK releases its subscriptions. */
class EffectRpcSdk(transport: RpcFrameTransport, hostDispatcher: CoroutineDispatcher = Dispatchers.Default) : Closeable {
    val client = EffectRpcClient(transport)
    val host = HostRpcServer(transport, hostDispatcher)

    override fun close() {
        try {
            host.close()
        } finally {
            client.close()
        }
    }
}

/** Calls the Effect core over channel 0. */
class EffectRpcClient(private val transport: RpcFrameTransport) : Closeable {
    /** Receives decoded domain failures at the call boundary, after the remote handler finishes. */
    @Volatile
    var onDomainFailure: ((tag: String, failure: JsonElement) -> Unit)? = null

    private open class Pending {
        val exit = CompletableDeferred<RpcExit>()

        open fun finish(result: Result<RpcExit>) {
            result.fold(exit::complete, exit::completeExceptionally)
        }
    }

    private class Streaming(val windowSize: Int) : Pending() {
        val chunks = Channel<List<JsonElement>>(windowSize)
        // Includes the chunk currently in the collector.
        var outstanding = 0

        override fun finish(result: Result<RpcExit>) {
            super.finish(result)
            chunks.close()
        }
    }

    private val lock = Any()
    private val pending = mutableMapOf<JsonPrimitive, Pending>()
    private var closed = false
    private var transportError: RpcDefectException? = null
    private val unsubscribe = transport.onFrame(::receive)
    private val unsubscribeFailure = transport.onFailure { error ->
        synchronized(lock) {
            val failure = RpcDefectException.protocol("RPC transport failed", error)
            transportError = failure
            fail(failure)
        }
    }

    suspend fun <P, S> callUnary(
        tag: String,
        payload: P,
        payloadSerializer: SerializationStrategy<P>,
        successSerializer: DeserializationStrategy<S>,
    ): S = unary(tag, payload, payloadSerializer, successSerializer, ::decodeUntypedFailure)

    suspend fun <P, S, E : Throwable> callUnary(
        tag: String,
        payload: P,
        payloadSerializer: SerializationStrategy<P>,
        successSerializer: DeserializationStrategy<S>,
        errorSerializer: DeserializationStrategy<E>,
    ): S = unary(tag, payload, payloadSerializer, successSerializer) { it.decode(errorSerializer, "domain error") }

    fun <P, T> callStream(
        tag: String,
        payload: P,
        payloadSerializer: SerializationStrategy<P>,
        itemSerializer: DeserializationStrategy<T>,
        windowSize: Int = 4,
    ): Flow<T> = stream(tag, payload, payloadSerializer, itemSerializer, windowSize, ::decodeUntypedFailure)

    fun <P, T, E : Throwable> callStream(
        tag: String,
        payload: P,
        payloadSerializer: SerializationStrategy<P>,
        itemSerializer: DeserializationStrategy<T>,
        errorSerializer: DeserializationStrategy<E>,
        windowSize: Int = 4,
    ): Flow<T> = stream(tag, payload, payloadSerializer, itemSerializer, windowSize) {
        it.decode(errorSerializer, "domain error")
    }

    private suspend fun <P, S> unary(
        tag: String,
        payload: P,
        payloadSerializer: SerializationStrategy<P>,
        successSerializer: DeserializationStrategy<S>,
        decodeFailure: DecodeFailure,
    ): S {
        val request = request(tag, payload, payloadSerializer)
        val response = Pending()
        try {
            start(request, response)
            return response.exit.await().observedValue(tag, decodeFailure).decode(successSerializer, "unary response")
        } finally {
            withContext(NonCancellable) { interrupt(request.id) }
        }
    }

    private fun <P, T> stream(
        tag: String,
        payload: P,
        payloadSerializer: SerializationStrategy<P>,
        itemSerializer: DeserializationStrategy<T>,
        windowSize: Int,
        decodeFailure: DecodeFailure,
    ): Flow<T> = flow {
        if (windowSize <= 0) throw RpcDefectException.protocol("RPC window must be positive")
        val request = request(tag, payload, payloadSerializer)
        val response = Streaming(windowSize)
        try {
            start(request, response)
            for (chunk in response.chunks) {
                val items = chunk.map { it.decode(itemSerializer, "stream chunk") }
                for (item in items) emit(item)
                synchronized(lock) {
                    if (pending[request.id] === response) {
                        response.outstanding--
                        send(RpcMessage.Ack(request.id))
                    }
                }
            }
            response.exit.await().observedValue(tag, decodeFailure).decode(RpcVoid.serializer(), "stream exit")
        } finally {
            withContext(NonCancellable) { interrupt(request.id) }
        }
    }

    private fun RpcExit.observedValue(tag: String, decode: DecodeFailure): JsonElement =
        value { failure -> decode(failure).also { onDomainFailure?.invoke(tag, failure) } }

    private fun <P> request(tag: String, payload: P, serializer: SerializationStrategy<P>) =
        RpcMessage.Request(JsonPrimitive(UUID.randomUUID().toString()), tag, payload.encode(serializer, "payload for $tag"), emptyList())

    private suspend fun start(request: RpcMessage.Request, response: Pending) {
        val context = currentCoroutineContext()
        synchronized(lock) {
            context.ensureActive()
            transportError?.let { throw it }
            check(!closed) { "RPC client is closed" }
            pending[request.id] = response
            send(request)
        }
    }

    private fun receive(frame: String) {
        try {
            val message = decodeFrame(frame, RpcChannel.CORE) ?: return
            synchronized(lock) {
                if (closed) return
                when (message) {
                    is RpcMessage.Chunk -> receiveChunk(message)
                    is RpcMessage.Exit -> pending.remove(message.requestId)?.finish(Result.success(message.exit))
                    is RpcMessage.Defect -> fail(RpcDefectException.remote(message.defect))
                    is RpcMessage.ClientProtocolError ->
                        fail(RpcDefectException.remote(message.error.reason, "clientProtocolError"), message.requestIds)
                    RpcMessage.Pong -> Unit
                    else -> throw RpcDefectException.protocol("Unexpected client-bound RPC message")
                }
            }
        } catch (error: Exception) {
            synchronized(lock) {
                fail(RpcDefectException.protocol("Could not receive RPC frame", error), interrupt = true)
            }
        }
    }

    private fun receiveChunk(message: RpcMessage.Chunk) {
        val response = pending[message.requestId] ?: return
        val problem = when {
            response !is Streaming -> "Received a stream chunk for a unary request"
            response.outstanding >= response.windowSize -> "Peer exceeded the RPC chunk window"
            else -> {
                response.outstanding++
                check(response.chunks.trySend(message.values).isSuccess)
                return
            }
        }
        fail(RpcDefectException.protocol(problem), listOf(message.requestId), interrupt = true)
    }

    private fun send(message: RpcMessage) {
        try {
            transport.send(RpcChannel.CORE, message)
        } catch (error: Exception) {
            throw RpcDefectException.protocol("Could not send RPC frame", error)
        }
    }

    private fun interrupt(id: JsonPrimitive) = synchronized(lock) {
        fail(CancellationException("RPC call cancelled"), listOf(id), interrupt = true)
    }

    private fun fail(error: Throwable, ids: List<JsonPrimitive>? = null, interrupt: Boolean = false) {
        for (id in ids ?: pending.keys.toList()) {
            val response = pending.remove(id) ?: continue
            if (interrupt) {
                // Preserve the original failure if the transport has already gone away.
                try {
                    send(RpcMessage.Interrupt(id))
                } catch (sendError: RpcDefectException) {
                    error.addSuppressed(sendError)
                }
            }
            response.finish(Result.failure(error))
        }
    }

    override fun close() {
        synchronized(lock) {
            if (closed) return
            closed = true
            fail(CancellationException("RPC client closed"), interrupt = true)
        }
        unsubscribe()
        unsubscribeFailure()
    }
}
