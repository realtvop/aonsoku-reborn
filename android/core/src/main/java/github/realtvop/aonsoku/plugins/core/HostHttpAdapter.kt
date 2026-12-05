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
import java.net.SocketTimeoutException
import java.net.UnknownHostException
import java.nio.ByteBuffer
import java.nio.charset.CharacterCodingException
import java.util.Locale
import java.util.concurrent.TimeUnit
import kotlin.coroutines.resumeWithException
import kotlinx.coroutines.CancellationException
import kotlinx.coroutines.channels.Channel
import kotlinx.coroutines.channels.awaitClose
import kotlinx.coroutines.flow.buffer
import kotlinx.coroutines.flow.callbackFlow
import kotlinx.coroutines.suspendCancellableCoroutine
import okhttp3.Call
import okhttp3.Callback
import okhttp3.OkHttpClient
import okhttp3.Request
import okhttp3.RequestBody.Companion.toRequestBody
import okhttp3.Response
import okio.ByteString.Companion.decodeBase64
import okio.ByteString.Companion.toByteString

internal fun hostNetworkError(error: Exception, cancelled: Boolean = false): HostErrorKind = when {
    cancelled || error is CancellationException -> HostErrorKind.Cancelled
    error is SocketTimeoutException || error is InterruptedIOException -> HostErrorKind.Timeout
    error is UnknownHostException || error is ConnectException -> HostErrorKind.Connection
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
    // Core owns alternate-address selection and decides whether a write can retry.
    private val client = client.newBuilder().retryOnConnectionFailure(false)
        .followRedirects(false).followSslRedirects(false).build()

    suspend fun httpRequest(payload: HostHttpRequest): HostHttpResponse {
        try {
            val call = call(payload)
            return suspendCancellableCoroutine { continuation ->
                continuation.invokeOnCancellation { call.cancel() }
                call.enqueue(object : Callback {
                    override fun onFailure(call: Call, e: IOException) {
                        continuation.resumeWithException(e)
                    }

                    override fun onResponse(call: Call, response: Response) {
                        val result = runCatching {
                            response.use {
                                val bytes = it.body?.bytes() ?: ByteArray(0)
                                val headers = it.headers.toMultimap().mapKeys { (name, _) -> name.lowercase(Locale.ROOT) }
                                    .mapValues { (_, values) -> values.joinToString(", ") }.toMutableMap()
                                val body = try {
                                    Charsets.UTF_8.newDecoder().decode(ByteBuffer.wrap(bytes)).toString()
                                } catch (_: CharacterCodingException) {
                                    headers["content-transfer-encoding"] = "base64"
                                    bytes.toByteString().base64()
                                }
                                HostHttpResponse(body, headers, it.code.toLong())
                            }
                        }
                        continuation.resumeWith(result)
                    }
                })
            }
        } catch (cancelled: CancellationException) {
            throw cancelled
        } catch (error: Exception) {
            throw HostHttpRequestErrorException(HostHttpRequestError.HostError(hostNetworkError(error)))
        }
    }

    suspend fun downloadToFile(payload: HostDownloadRequest, emit: suspend (List<HostDownloadEvent>) -> Unit) {
        val events = callbackFlow {
            val destination = File(payload.destPath)
            require(destination.isAbsolute)
            val call = call(payload.request)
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
                                if (call.isCanceled()) throw CancellationException("Download cancelled")
                                check(staging.renameTo(destination))
                                trySend(HostDownloadEvent.Completed(destination.path))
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
            awaitClose { call.cancel() }
        }.buffer(Channel.CONFLATED)
        try {
            events.collect { emit(listOf(it)) }
        } catch (cancelled: CancellationException) {
            throw cancelled
        } catch (error: Exception) {
            throw HostDownloadToFileErrorException(HostDownloadToFileError.HostError(hostNetworkError(error)))
        }
    }

    private fun call(payload: HostHttpRequest): Call {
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
        return client.newCall(builder.build()).also { it.timeout().timeout(payload.timeoutMs, TimeUnit.MILLISECONDS) }
    }
}
