package github.realtvop.aonsoku.plugins.core

import github.realtvop.aonsoku.plugins.debug.NativeLogger
import github.realtvop.aonsoku.sdk.generated.HostErrorKind
import github.realtvop.aonsoku.sdk.generated.HostWebSocketEvent
import github.realtvop.aonsoku.sdk.generated.HostWebSocketRequest
import github.realtvop.aonsoku.sdk.generated.HostWsCloseError
import github.realtvop.aonsoku.sdk.generated.HostWsCloseErrorException
import github.realtvop.aonsoku.sdk.generated.HostWsClosePayload
import github.realtvop.aonsoku.sdk.generated.HostWsConnectError
import github.realtvop.aonsoku.sdk.generated.HostWsConnectErrorException
import github.realtvop.aonsoku.sdk.generated.HostWsSendError
import github.realtvop.aonsoku.sdk.generated.HostWsSendErrorException
import github.realtvop.aonsoku.sdk.generated.HostWsSendPayload
import java.util.UUID
import java.util.concurrent.ConcurrentHashMap
import java.util.concurrent.atomic.AtomicBoolean
import kotlinx.coroutines.CancellationException
import kotlinx.coroutines.channels.awaitClose
import kotlinx.coroutines.flow.Flow
import kotlinx.coroutines.flow.callbackFlow
import okhttp3.OkHttpClient
import okhttp3.Response
import okhttp3.WebSocket
import okhttp3.WebSocketListener
import okio.ByteString

internal class HostWebSocketAdapter(client: OkHttpClient) {
    private val client = client.newBuilder().followRedirects(false).followSslRedirects(false).build()
    private val sockets = ConcurrentHashMap<String, WebSocket>()

    fun events(payload: HostWebSocketRequest): Flow<HostWebSocketEvent> = callbackFlow {
        val id = UUID.randomUUID().toString()
        val active = AtomicBoolean(true)
        fun sendEvent(event: HostWebSocketEvent) {
            val sent = trySend(event)
            if (sent.isFailure && !sent.isClosed) {
                close(HostWsConnectErrorException(HostWsConnectError.HostError(HostErrorKind.Network)))
            }
        }

        val request = coreRequest(payload.url, payload.headers).build()
        val socket = client.newWebSocket(request, object : WebSocketListener() {
            override fun onOpen(webSocket: WebSocket, response: Response) {
                val connected = response.request.url
                val requested = request.url
                if (connected.scheme != requested.scheme || connected.host != requested.host || connected.port != requested.port) {
                    webSocket.cancel()
                    close(HostWsConnectErrorException(HostWsConnectError.HostError(HostErrorKind.Other)))
                    return
                }
                sockets[id] = webSocket
                if (!active.get()) {
                    sockets.remove(id, webSocket)
                    return
                }
                NativeLogger.info("WebSocket opened", "core-websocket")
                sendEvent(HostWebSocketEvent.Open(id))
            }

            override fun onMessage(webSocket: WebSocket, text: String) {
                sendEvent(HostWebSocketEvent.Message(text))
            }

            override fun onMessage(webSocket: WebSocket, bytes: ByteString) {
                sendEvent(HostWebSocketEvent.Message(bytes.base64()))
            }

            override fun onClosing(webSocket: WebSocket, code: Int, reason: String) {
                webSocket.close(1000, null)
            }

            override fun onClosed(webSocket: WebSocket, code: Int, reason: String) {
                NativeLogger.info("WebSocket closed code=$code", "core-websocket")
                sendEvent(HostWebSocketEvent.Closed(code.toLong(), reason))
                close()
            }

            override fun onFailure(webSocket: WebSocket, t: Throwable, response: Response?) {
                response?.body?.close()
                val kind = (t as? Exception)?.let { hostNetworkError(it) } ?: HostErrorKind.Other
                if (active.get() && kind != HostErrorKind.Cancelled) {
                    NativeLogger.warn("WebSocket failed kind=$kind", "core-websocket")
                }
                sendEvent(HostWebSocketEvent.Error(kind))
                close()
            }
        })
        awaitClose {
            active.set(false)
            sockets.remove(id)
            socket.cancel()
        }
    }

    suspend fun wsConnect(payload: HostWebSocketRequest, emit: suspend (List<HostWebSocketEvent>) -> Unit) {
        try {
            events(payload).collect { emit(listOf(it)) }
        } catch (cancelled: CancellationException) {
            throw cancelled
        } catch (error: HostWsConnectErrorException) {
            throw error
        } catch (error: Exception) {
            throw HostWsConnectErrorException(HostWsConnectError.HostError(hostNetworkError(error)))
        }
    }

    fun wsSend(payload: HostWsSendPayload) {
        if (sockets[payload.connectionId]?.send(payload.payload) != true) {
            throw HostWsSendErrorException(HostWsSendError.HostError(HostErrorKind.Connection))
        }
    }

    fun wsClose(payload: HostWsClosePayload) {
        val socket = sockets[payload.connectionId] ?: return
        try {
            require(payload.code in 1_000L..4_999L)
            socket.close(payload.code.toInt(), payload.reason)
            sockets.remove(payload.connectionId, socket)
        } catch (_: IllegalArgumentException) {
            throw HostWsCloseErrorException(HostWsCloseError.HostError(HostErrorKind.Other))
        }
    }
}
