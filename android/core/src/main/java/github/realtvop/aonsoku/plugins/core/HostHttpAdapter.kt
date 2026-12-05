package github.realtvop.aonsoku.plugins.core

import github.realtvop.aonsoku.sdk.generated.HostDownloadEvent
import github.realtvop.aonsoku.sdk.generated.HostDownloadRequest
import github.realtvop.aonsoku.sdk.generated.HostDownloadToFileError
import github.realtvop.aonsoku.sdk.generated.HostDownloadToFileErrorException
import github.realtvop.aonsoku.sdk.generated.HostErrorKind
import github.realtvop.aonsoku.sdk.generated.HostHttpRequest
import github.realtvop.aonsoku.sdk.generated.HostHttpRequestError
import github.realtvop.aonsoku.sdk.generated.HostHttpRequestErrorException
import github.realtvop.aonsoku.sdk.generated.HostHttpResponse
import java.io.File
import java.io.IOException
import java.io.InterruptedIOException
import java.net.ConnectException
import java.net.NoRouteToHostException
import java.net.SocketTimeoutException
import java.net.UnknownHostException
import java.nio.ByteBuffer
import java.nio.charset.CharacterCodingException
import java.util.Locale
import java.util.concurrent.TimeUnit
import java.util.concurrent.atomic.AtomicBoolean
import kotlin.coroutines.resumeWithException
import kotlinx.coroutines.CancellationException
import kotlinx.coroutines.CompletableDeferred
import kotlinx.coroutines.channels.Channel
import kotlinx.coroutines.flow.buffer
import kotlinx.coroutines.flow.callbackFlow
import kotlinx.coroutines.suspendCancellableCoroutine
import okhttp3.Call
import okhttp3.Callback
import okhttp3.Authenticator
import okhttp3.OkHttpClient
import okhttp3.Request
import okhttp3.RequestBody.Companion.toRequestBody
import okhttp3.Response
import okio.ByteString.Companion.decodeBase64
import okio.ByteString.Companion.toByteString

internal fun hostNetworkError(error: Exception, dispatched: Boolean = false): HostErrorKind = when {
    error is CancellationException -> HostErrorKind.Cancelled
    error is SocketTimeoutException || error is InterruptedIOException -> HostErrorKind.Timeout
    !dispatched && (error is UnknownHostException || error is ConnectException || error is NoRouteToHostException) -> HostErrorKind.Connection
    error is IOException -> HostErrorKind.Network
    else -> HostErrorKind.Other
}

internal fun coreRequest(url: String, headers: Map<String, String>): Request.Builder =
    Request.Builder().url(url).apply {
        val target = build().url
        require(target.username.isEmpty() && target.password.isEmpty())
        headers.forEach { (name, value) -> header(name, value) }
    }

internal class HostHttpAdapter(client: OkHttpClient) {
    private class Dispatch(val idempotent: Boolean) {
        val started = AtomicBoolean()
        var responseCode: Int? = null
    }

    // The network interceptor runs after route establishment and before headers
    // are written. Present terminal write responses to OkHttp as a status that
    // cannot trigger a follow-up, then restore the actual status at the port.
    private val client = client.newBuilder().retryOnConnectionFailure(false)
        .followRedirects(false).followSslRedirects(false)
        .authenticator(Authenticator.NONE).proxyAuthenticator(Authenticator.NONE)
        .addNetworkInterceptor { chain ->
            val state = checkNotNull(chain.request().tag(Dispatch::class.java))
            state.started.set(true)
            val response = chain.proceed(chain.request())
            if (!state.idempotent && response.code in followUpStatuses) {
                state.responseCode = response.code
                response.newBuilder().code(599).build()
            } else response
        }.build()

    suspend fun httpRequest(payload: HostHttpRequest): HostHttpResponse {
        val dispatch = dispatch(payload)
        try {
            val call = call(payload, dispatch)
            return suspendCancellableCoroutine { continuation ->
                continuation.invokeOnCancellation { call.cancel() }
                call.enqueue(object : Callback {
                    override fun onFailure(call: Call, e: IOException) {
                        continuation.resumeWithException(e)
                    }

                    override fun onResponse(call: Call, response: Response) {
                        val result = runCatching {
                            response.use {
                                val source = it.body?.source()
                                require(it.body?.contentLength()?.let { length -> length <= maxBodyBytes } != false)
                                require(source?.request(maxBodyBytes + 1) != true)
                                val bytes = source?.readByteArray() ?: ByteArray(0)
                                val headers = it.headers.toMultimap().mapKeys { (name, _) -> name.lowercase(Locale.ROOT) }
                                    .mapValues { (_, values) -> values.joinToString(", ") }.toMutableMap()
                                require(headers.entries.sumOf { (key, value) -> key.length + value.length } <= maxHeaderCharacters)
                                val body = try {
                                    Charsets.UTF_8.newDecoder().decode(ByteBuffer.wrap(bytes)).toString()
                                } catch (_: CharacterCodingException) {
                                    headers["content-transfer-encoding"] = "base64"
                                    bytes.toByteString().base64()
                                }
                                HostHttpResponse(body, headers, (dispatch.responseCode ?: it.code).toLong())
                            }
                        }
                        continuation.resumeWith(result)
                    }
                })
            }
        } catch (cancelled: CancellationException) {
            throw cancelled
        } catch (error: Exception) {
            throw HostHttpRequestErrorException(HostHttpRequestError.HostError(hostNetworkError(error, dispatch.started.get())))
        }
    }

    suspend fun downloadToFile(payload: HostDownloadRequest, emit: suspend (List<HostDownloadEvent>) -> Unit) {
        val dispatch = dispatch(payload.request)
        val events = callbackFlow {
            val destination = File(payload.destPath)
            require(destination.isAbsolute)
            val call = call(payload.request, dispatch)
            val publicationLock = Any()
            var cancelled = false
            val finished = CompletableDeferred<Unit>()
            fun cancel() {
                synchronized(publicationLock) { cancelled = true }
                call.cancel()
            }
            channel.invokeOnClose {
                cancel()
                finished.complete(Unit)
            }
            call.enqueue(object : Callback {
                override fun onFailure(call: Call, e: IOException) {
                    close(e)
                }

                override fun onResponse(call: Call, response: Response) {
                    try {
                        response.use {
                            if (!it.isSuccessful) throw IOException("Download returned an HTTP error")
                            val body = checkNotNull(it.body)
                            val total = body.contentLength().takeIf { size -> size >= 0 }
                            val parent = checkNotNull(destination.parentFile)
                            check(parent.isDirectory || parent.mkdirs() || parent.isDirectory)
                            val staging = File.createTempFile("aonsoku-", ".partial", parent)
                            try {
                                body.byteStream().use { input ->
                                    staging.outputStream().use { output ->
                                        val buffer = ByteArray(DEFAULT_BUFFER_SIZE)
                                        var received = 0L
                                        while (true) {
                                            val size = input.read(buffer)
                                            if (size < 0) break
                                            output.write(buffer, 0, size)
                                            received += size
                                            trySend(HostDownloadEvent.Progress(received, total))
                                        }
                                    }
                                }
                                synchronized(publicationLock) {
                                    if (cancelled) throw CancellationException("Download cancelled")
                                    check(staging.renameTo(destination))
                                    trySend(HostDownloadEvent.Completed(destination.path))
                                }
                            } finally {
                                staging.delete()
                            }
                        }
                        close()
                    } catch (error: Exception) {
                        close(error)
                    }
                }
            })
            try {
                finished.await()
            } finally {
                cancel()
            }
        }.buffer(Channel.CONFLATED)
        try {
            events.collect { emit(listOf(it)) }
        } catch (cancelled: CancellationException) {
            throw cancelled
        } catch (error: Exception) {
            throw HostDownloadToFileErrorException(HostDownloadToFileError.HostError(hostNetworkError(error, dispatch.started.get())))
        }
    }

    private fun dispatch(payload: HostHttpRequest) =
        Dispatch(payload.idempotent == true && payload.method in setOf("GET", "HEAD"))

    private fun call(payload: HostHttpRequest, dispatch: Dispatch): Call {
        require(payload.timeoutMs > 0)
        require(payload.url.startsWith("http://", true) || payload.url.startsWith("https://", true))
        val builder = coreRequest(payload.url, payload.headers)
        val base64 = payload.headers.entries.any { (key, value) ->
            key.equals("Content-Transfer-Encoding", ignoreCase = true) && value.equals("base64", ignoreCase = true)
        }
        val body = payload.body?.let {
            if (base64) checkNotNull(it.decodeBase64()).toByteArray().toRequestBody() else it.toRequestBody()
        }
        if (base64 && body != null) builder.removeHeader("Content-Transfer-Encoding")
        val method = payload.method
        val requiredBody = method in setOf("POST", "PUT", "PATCH", "PROPPATCH", "REPORT")
        builder.method(method, body ?: if (requiredBody) ByteArray(0).toRequestBody() else null)
        return client.newCall(builder.tag(Dispatch::class.java, dispatch).build()).also { it.timeout().timeout(payload.timeoutMs, TimeUnit.MILLISECONDS) }
    }
    companion object {
        private val followUpStatuses = setOf(408, 421, 503)
        private const val maxBodyBytes = 1024L * 1024
        private const val maxHeaderCharacters = 64 * 1024
    }
}
