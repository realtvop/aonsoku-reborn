package github.realtvop.aonsoku.sdk.rpc

import java.io.Closeable
import java.util.UUID
import kotlinx.coroutines.CancellationException
import kotlinx.coroutines.CompletableDeferred
import kotlinx.coroutines.CoroutineDispatcher
import kotlinx.coroutines.CoroutineScope
import kotlinx.coroutines.CoroutineStart
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.Job
import kotlinx.coroutines.SupervisorJob
import kotlinx.coroutines.cancel
import kotlinx.coroutines.currentCoroutineContext
import kotlinx.coroutines.ensureActive
import kotlinx.coroutines.launch
import kotlinx.serialization.DeserializationStrategy
import kotlinx.serialization.SerializationStrategy
import kotlinx.serialization.json.JsonElement
import kotlinx.serialization.json.JsonNull

private typealias Emit = suspend (List<JsonElement>) -> Unit
private typealias Handler = suspend (JsonElement, Emit, () -> Unit) -> RpcExit
private typealias EncodeFailure = (Throwable) -> JsonElement?

/** Serves the Effect core's calls to native handlers over channel 1. */
class HostRpcServer(
    private val transport: RpcFrameTransport,
    dispatcher: CoroutineDispatcher = Dispatchers.Default,
) : Closeable {
    private class Active {
        lateinit var job: Job
        var ack: CompletableDeferred<Unit>? = null
        var discardReplied = false
    }

    private val scope = CoroutineScope(SupervisorJob() + dispatcher)
    private val lock = Any()
    private val handlers = mutableMapOf<String, Handler>()
    private val active = mutableMapOf<Any, Active>()
    private var ending = false
    private var closed = false
    private var unsubscribed = false
    private val unsubscribe = transport.onFrame(::receive)
    private val unsubscribeFailure = transport.onFailure { stop() }

    fun <P, S> registerUnary(
        tag: String,
        payloadSerializer: DeserializationStrategy<P>,
        successSerializer: SerializationStrategy<S>,
        handler: suspend (P) -> S,
    ) = register(tag, payloadSerializer, { null }) { payload, _ ->
        handler(payload).encode(successSerializer, "host unary response")
    }

    fun <P, S, E : Throwable> registerUnary(
        tag: String,
        payloadSerializer: DeserializationStrategy<P>,
        successSerializer: SerializationStrategy<S>,
        errorType: Class<E>,
        errorSerializer: SerializationStrategy<E>,
        handler: suspend (P) -> S,
    ) = register(tag, payloadSerializer, domainEncoder(errorType, errorSerializer)) { payload, _ ->
        handler(payload).encode(successSerializer, "host unary response")
    }

    /** Each non-empty emission suspends until the peer acknowledges the whole chunk. */
    fun <P, T> registerStream(
        tag: String,
        payloadSerializer: DeserializationStrategy<P>,
        itemSerializer: SerializationStrategy<T>,
        handler: suspend (P, suspend (List<T>) -> Unit) -> Unit,
    ) = registerStream(tag, payloadSerializer, itemSerializer, { null }, handler)

    fun <P, T, E : Throwable> registerStream(
        tag: String,
        payloadSerializer: DeserializationStrategy<P>,
        itemSerializer: SerializationStrategy<T>,
        errorType: Class<E>,
        errorSerializer: SerializationStrategy<E>,
        handler: suspend (P, suspend (List<T>) -> Unit) -> Unit,
    ) = registerStream(tag, payloadSerializer, itemSerializer, domainEncoder(errorType, errorSerializer), handler)

    private fun <P, T> registerStream(
        tag: String,
        payloadSerializer: DeserializationStrategy<P>,
        itemSerializer: SerializationStrategy<T>,
        encodeFailure: EncodeFailure,
        handler: suspend (P, suspend (List<T>) -> Unit) -> Unit,
    ) = register(tag, payloadSerializer, encodeFailure) { payload, emit ->
        handler(payload) { items ->
            if (items.isNotEmpty()) emit(items.map { it.encode(itemSerializer, "host stream chunk") })
        }
        JsonNull
    }

    private fun <P> register(
        tag: String,
        payloadSerializer: DeserializationStrategy<P>,
        encodeFailure: EncodeFailure,
        handler: suspend (P, Emit) -> JsonElement,
    ) {
        synchronized(lock) {
            check(!closed) { "Host RPC server is closed" }
            handlers[tag] = { wire, emit, started ->
                try {
                    val payload = wire.decode(payloadSerializer, "host payload for $tag")
                    currentCoroutineContext().ensureActive()
                    started()
                    RpcExit.Success(handler(payload, emit))
                } catch (_: CancellationException) {
                    RpcExit.Failure(listOf(RpcCause.Interrupt()))
                } catch (error: Throwable) {
                    try {
                        val domainError = encodeFailure(error)
                        if (domainError == null) die(error) else RpcExit.Failure(listOf(RpcCause.Fail(domainError)))
                    } catch (encodingError: Exception) {
                        die(encodingError)
                    }
                }
            }
        }
    }

    private fun receive(frame: String) {
        try {
            when (val message = decodeFrame(frame, RpcChannel.HOST)) {
                null -> Unit
                is RpcMessage.Request -> start(message)?.start()
                is RpcMessage.Ack -> {
                    val ack = synchronized(lock) {
                        val request = active[message.requestId.requestKey()]
                        request?.ack.also { request?.ack = null }
                    }
                    ack?.complete(Unit)
                }
                is RpcMessage.Interrupt -> {
                    val request = synchronized(lock) { remove(message.requestId.requestKey()) }
                    request?.job?.cancel()
                }
                RpcMessage.Ping -> synchronized(lock) {
                    if (!closed) sendControl(RpcMessage.Pong)
                }
                RpcMessage.Eof -> synchronized(lock) { ending = active.isNotEmpty() }
                else -> throw RpcDefectException.protocol("Unexpected host-bound RPC message")
            }
        } catch (error: Exception) {
            val defect = RpcDefectException.protocol("Could not receive host RPC frame", error)
            synchronized(lock) {
                if (!closed) sendControl(RpcMessage.Defect(defect.encode()))
            }
        }
    }

    private fun start(request: RpcMessage.Request): Job? = synchronized(lock) {
        if (closed) return null
        val notification = request.isNotification == true
        val discard = request.discard == true && !notification
        val key = if (notification) UUID.randomUUID() else request.id.requestKey()
        if (ending || key in active) {
            if (!notification) {
                val defect = RpcDefectException.protocol("Host RPC request arrived after Eof or reused an active ID")
                sendControl(RpcMessage.Defect(defect.encode()))
            }
            return null
        }
        val handler = handlers[request.tag]
        if (handler == null) {
            if (!notification) {
                val defect = RpcDefectException.protocol("Unknown host RPC tag: ${request.tag}")
                sendControl(RpcMessage.Exit(request.id, die(defect)))
            }
            return null
        }
        val call = Active()
        call.job = scope.launch(start = CoroutineStart.LAZY) {
            val exit = handler(request.payload, { values ->
                currentCoroutineContext().ensureActive()
                if (!notification && !discard) emit(request, key, call, values)
            }, {
                if (discard) synchronized(lock) {
                    if (active[key] === call) {
                        call.discardReplied = true
                        sendControl(RpcMessage.Exit(request.id, RpcExit.Success(JsonNull)))
                    }
                }
            })
            synchronized(lock) {
                // An Interrupt or close can remove this generation before the handler returns.
                if (active[key] === call) {
                    remove(key)
                    call.ack?.cancel()
                    if (!notification && !call.discardReplied) sendControl(RpcMessage.Exit(request.id, exit))
                }
            }
        }
        active[key] = call
        call.job
    }

    private suspend fun emit(request: RpcMessage.Request, key: Any, call: Active, values: List<JsonElement>) {
        val ack = CompletableDeferred<Unit>()
        try {
            synchronized(lock) {
                if (active[key] !== call) throw CancellationException("Host RPC call ended")
                if (call.ack != null) throw RpcDefectException.protocol("Concurrent host RPC chunk emissions")
                call.ack = ack
                transport.send(RpcChannel.HOST, RpcMessage.Chunk(request.id, values))
            }
            ack.await()
        } finally {
            synchronized(lock) {
                if (call.ack === ack) call.ack = null
            }
        }
    }

    private fun remove(key: Any): Active? {
        val request = active.remove(key)
        if (active.isEmpty()) ending = false
        return request
    }

    private fun sendControl(message: RpcMessage) {
        try {
            transport.send(RpcChannel.HOST, message)
        } catch (_: Exception) {
            // A disconnected transport has no peer to receive a terminal frame.
        }
    }

    private fun stop() {
        synchronized(lock) {
            if (closed) return
            closed = true
            active.clear()
            handlers.clear()
        }
        scope.cancel()
    }

    override fun close() {
        stop()
        synchronized(lock) {
            if (unsubscribed) return
            unsubscribed = true
        }
        unsubscribe()
        unsubscribeFailure()
    }

    /** Closes the server and waits for every native handler to finish unwinding. */
    suspend fun shutdown() {
        close()
        scope.coroutineContext[Job]?.join()
    }

    private fun <E : Throwable> domainEncoder(type: Class<E>, serializer: SerializationStrategy<E>): EncodeFailure =
        { error -> if (type.isInstance(error)) type.cast(error)!!.encode(serializer, "host domain error") else null }

    private fun die(error: Throwable): RpcExit.Failure {
        val defect = error as? RpcDefectException ?: RpcDefectException("hostDefect", error.toString())
        return RpcExit.Failure(listOf(RpcCause.Die(defect.encode())))
    }
}
