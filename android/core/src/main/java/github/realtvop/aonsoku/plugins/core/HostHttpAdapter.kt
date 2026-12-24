package github.realtvop.aonsoku.plugins.core

import github.realtvop.aonsoku.plugins.debug.NativeLogger
import github.realtvop.aonsoku.sdk.generated.HostCancelDownloadError
import github.realtvop.aonsoku.sdk.generated.HostCancelDownloadErrorException
import github.realtvop.aonsoku.sdk.generated.HostCancelDownloadPayload
import github.realtvop.aonsoku.sdk.generated.HostDownloadEvent
import github.realtvop.aonsoku.sdk.generated.HostDownloadRequest
import github.realtvop.aonsoku.sdk.generated.HostDownloadToFileError
import github.realtvop.aonsoku.sdk.generated.HostDownloadToFileErrorException
import github.realtvop.aonsoku.sdk.generated.HostErrorKind
import github.realtvop.aonsoku.sdk.generated.HostHttpRequest
import github.realtvop.aonsoku.sdk.generated.HostHttpRequestError
import github.realtvop.aonsoku.sdk.generated.HostHttpRequestErrorException
import github.realtvop.aonsoku.sdk.generated.HostHttpResponse
import java.io.ByteArrayOutputStream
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
import kotlin.concurrent.thread
import kotlin.coroutines.resumeWithException
import kotlinx.coroutines.CancellationException
import kotlinx.coroutines.CompletableDeferred
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.NonCancellable
import kotlinx.coroutines.channels.Channel
import kotlinx.coroutines.currentCoroutineContext
import kotlinx.coroutines.ensureActive
import kotlinx.coroutines.withContext
import kotlinx.coroutines.suspendCancellableCoroutine
import okhttp3.Call
import okhttp3.Callback
import okhttp3.CookieJar
import okhttp3.Interceptor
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

internal class HostHttpAdapter(
    client: OkHttpClient,
    /** Opens what the player kept of a stream URL, or null when it kept none. */
    private val keptStreams: ((url: String, headers: Map<String, String>) -> StreamCache.KeptStream?)? = null,
) {
    private val downloadsLock = Any()
    private val downloads = mutableMapOf<String, Transfer>()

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
        .cookieJar(CookieJar.NO_COOKIES)
        .addInterceptor(::followReadRedirects)
        .addNetworkInterceptor { chain ->
            val state = checkNotNull(chain.request().tag(Dispatch::class.java))
            state.started.set(true)
            val response = chain.proceed(chain.request())
            if (!state.idempotent && response.code in followUpStatuses) {
                state.responseCode = response.code
                response.newBuilder().code(599).build()
            } else response
        }.build()

    private fun followReadRedirects(chain: Interceptor.Chain): Response {
        var request = chain.request()
        if (request.tag(Dispatch::class.java)?.idempotent != true) return chain.proceed(request)
        repeat(maxRedirects) {
            val response = chain.proceed(request)
            if (response.code !in redirectStatuses) return response
            val target = response.header("Location")?.let(request.url::resolve) ?: return response
            if (target.username.isNotEmpty() || target.password.isNotEmpty()) return response
            val source = request.url
            val sameOrigin = source.scheme == target.scheme && source.host == target.host && source.port == target.port
            val redirected = request.newBuilder().url(target)
            if (!sameOrigin) {
                // Custom auth headers are also possible. Forward only known read
                // headers and never reconstruct credentials from the previous URL.
                for (name in request.headers.names()) {
                    if (name.lowercase(Locale.ROOT) !in crossOriginHeaders) redirected.removeHeader(name)
                }
            }
            response.close()
            request = redirected.build()
        }
        return chain.proceed(request)
    }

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
                                val status = dispatch.responseCode ?: it.code
                                if (status >= 400) NativeLogger.warn("HTTP ${payload.method} status=$status", "core-http")
                                HostHttpResponse(body, headers, status.toLong())
                            }
                        }
                        continuation.resumeWith(result)
                    }
                })
            }
        } catch (cancelled: CancellationException) {
            throw cancelled
        } catch (error: Exception) {
            val kind = hostNetworkError(error, dispatch.started.get())
            if (kind != HostErrorKind.Cancelled) NativeLogger.warn("HTTP ${payload.method} failed kind=$kind", "core-http")
            throw HostHttpRequestErrorException(HostHttpRequestError.HostError(kind))
        }
    }

    suspend fun downloadToFile(
        payload: HostDownloadRequest,
        fileSystem: HostFileSystemAdapter,
        emit: suspend (List<HostDownloadEvent>) -> Unit,
    ) {
        val dispatch = dispatch(payload.request)
        try {
            val key = fileSystem.downloadKey(payload.destPath)
            // A song the player streamed is copied from what it kept, so keeping
            // it takes no second transfer; only ranges it never read are fetched.
            val kept = keptStreams?.let { open ->
                withContext(Dispatchers.IO) {
                    runCatching { open(payload.request.url, payload.request.headers) }.getOrNull()
                }
            }
            val context = currentCoroutineContext()
            val download = try {
                val call = if (kept == null) call(payload.request, dispatch) else null
                synchronized(downloadsLock) {
                    context.ensureActive()
                    check(key !in downloads)
                    val destination = fileSystem.downloadDestination(key, createParents = true)
                    val transfer = if (kept != null) KeptCopy(kept, destination, fileSystem, key, payload.destPath)
                        else Download(checkNotNull(call), destination, fileSystem, key, payload.destPath)
                    transfer.also { downloads[key] = it }
                }
            } catch (error: Throwable) {
                kept?.close()
                throw error
            }
            try {
                NativeLogger.debug("Download started", "core-http")
                download.start()
                for (event in download.events) emit(listOf(event))
                NativeLogger.debug("Download completed", "core-http")
            } finally {
                download.cancel()
                withContext(NonCancellable) { download.finished.await() }
                synchronized(downloadsLock) { downloads.remove(key, download) }
            }
        } catch (cancelled: CancellationException) {
            throw cancelled
        } catch (rejected: DownloadRejected) {
            NativeLogger.warn("Download rejected status=${rejected.status}", "core-http")
            throw HostDownloadToFileErrorException(
                HostDownloadToFileError.HostDownloadRejected(rejected.retryAfterSeconds, rejected.status.toLong()),
            )
        } catch (error: Exception) {
            val kind = if (error is DownloadCancelled) HostErrorKind.Cancelled
                else hostNetworkError(error, dispatch.started.get())
            if (kind != HostErrorKind.Cancelled) NativeLogger.warn("Download failed kind=$kind", "core-http")
            throw HostDownloadToFileErrorException(HostDownloadToFileError.HostError(kind))
        }
    }

    suspend fun cancelDownload(payload: HostCancelDownloadPayload, fileSystem: HostFileSystemAdapter) {
        hostPortCall({ HostCancelDownloadErrorException(HostCancelDownloadError.HostError(it)) }) {
            val key = fileSystem.downloadKey(payload.destPath)
            val download = synchronized(downloadsLock) { downloads[key] }
            download?.cancel()
            download?.finished?.await()
        }
    }

    fun cancelDownloads() {
        val active = synchronized(downloadsLock) { downloads.values.toList() }
        active.forEach { it.cancel() }
    }

    private class DownloadCancelled : IOException()

    /** The server answered a download with an HTTP error or with no audio. */
    private class DownloadRejected(response: Response) : IOException("Download was rejected") {
        val status = response.code

        // The header's other form, a date, is ignored.
        val retryAfterSeconds = response.header("Retry-After")?.trim()?.toLongOrNull()
            ?.takeIf { it >= 0 }?.coerceAtMost(86_400)
    }

    private interface Transfer {
        val events: Channel<HostDownloadEvent>
        val finished: CompletableDeferred<Unit>
        fun start()
        fun cancel()
    }

    /** Copies what the player kept of a stream into the download's file. */
    private class KeptCopy(
        private val stream: StreamCache.KeptStream,
        private val destination: CoreFileEntry,
        private val fileSystem: HostFileSystemAdapter,
        private val key: String,
        private val path: String,
    ) : Transfer {
        override val events = Channel<HostDownloadEvent>(Channel.CONFLATED)
        override val finished = CompletableDeferred<Unit>()
        private val publicationLock = Any()
        @Volatile private var cancelled = false

        override fun start() {
            try {
                thread(name = "aonsoku-kept-copy") { finish(runCatching { copy() }.exceptionOrNull()) }
            } catch (error: Exception) {
                finish(error)
            }
        }

        override fun cancel() {
            synchronized(publicationLock) { cancelled = true }
        }

        private fun copy() {
            val buffer = ByteArray(DEFAULT_BUFFER_SIZE)
            val prefix = ByteArrayOutputStream()
            while (prefix.size() < audioPrefixBytes) {
                if (cancelled) throw DownloadCancelled()
                val size = stream.read(buffer, minOf(buffer.size.toLong(), audioPrefixBytes - prefix.size()).toInt())
                if (size < 0) break
                prefix.write(buffer, 0, size)
            }
            val head = prefix.toByteArray()
            val mime = mediaType(null, head) ?: throw IOException("Kept stream is not audio")
            destination.stageAndPublish(replacing = true, write = { output ->
                output.write(head)
                var received = head.size.toLong()
                events.trySend(HostDownloadEvent.Progress(received, stream.length))
                while (true) {
                    if (cancelled) throw DownloadCancelled()
                    val size = stream.read(buffer, buffer.size)
                    if (size < 0) break
                    output.write(buffer, 0, size)
                    received += size
                    events.trySend(HostDownloadEvent.Progress(received, stream.length))
                }
            }, publish = { publish ->
                synchronized(publicationLock) {
                    if (cancelled) throw DownloadCancelled()
                    fileSystem.downloadDestination(key).use { current ->
                        check(destination.directoryIdentity == current.directoryIdentity)
                        publish()
                    }
                }
            })
            events.trySend(HostDownloadEvent.Completed(mime, path))
        }

        private fun finish(error: Throwable?) {
            try {
                runCatching { stream.close() }
                destination.close()
                events.close(if (cancelled) DownloadCancelled() else error)
            } catch (failure: Exception) {
                events.close(failure)
            } finally {
                finished.complete(Unit)
            }
        }
    }

    private class Download(
        private val call: Call,
        private val destination: CoreFileEntry,
        private val fileSystem: HostFileSystemAdapter,
        private val key: String,
        private val path: String,
    ) : Callback, Transfer {
        override val events = Channel<HostDownloadEvent>(Channel.CONFLATED)
        override val finished = CompletableDeferred<Unit>()
        private val publicationLock = Any()
        @Volatile private var cancelled = false

        override fun start() {
            try {
                call.enqueue(this)
            } catch (error: Exception) {
                finish(error)
            }
        }

        override fun cancel() {
            synchronized(publicationLock) { cancelled = true }
            call.cancel()
        }

        override fun onFailure(call: Call, e: IOException) = finish(e)

        override fun onResponse(call: Call, response: Response) {
            val failure = runCatching {
                response.use {
                    if (cancelled) throw DownloadCancelled()
                    if (!it.isSuccessful) throw DownloadRejected(it)
                    val body = checkNotNull(it.body)
                    val total = body.contentLength().takeIf { size -> size >= 0 }
                    val source = body.source()
                    val contentType = body.contentType()?.let { type -> type.type + "/" + type.subtype }
                        ?.lowercase(Locale.ROOT)
                    source.request(512)
                    val header = source.peek().readByteArray(minOf(source.buffer.size, 512))
                    val prefix = if (contentType in mp4Mime || matches(header, "ftyp", 4)) {
                        source.request(audioPrefixBytes)
                        source.peek().readByteArray(minOf(source.buffer.size, audioPrefixBytes))
                    } else header
                    val mime = mediaType(contentType, prefix) ?: throw DownloadRejected(it)
                    destination.stageAndPublish(replacing = true, write = { output ->
                        val buffer = ByteArray(DEFAULT_BUFFER_SIZE)
                        var received = 0L
                        while (true) {
                            if (cancelled) throw DownloadCancelled()
                            val size = source.read(buffer)
                            if (size < 0) break
                            output.write(buffer, 0, size)
                            received += size
                            events.trySend(HostDownloadEvent.Progress(received, total))
                        }
                    }, publish = { publish ->
                        synchronized(publicationLock) {
                            if (cancelled) throw DownloadCancelled()
                            fileSystem.downloadDestination(key).use { current ->
                                check(destination.directoryIdentity == current.directoryIdentity)
                                publish()
                            }
                        }
                    })
                    events.trySend(HostDownloadEvent.Completed(mime, path))
                }
            }.exceptionOrNull()
            finish(failure)
        }

        private fun finish(error: Throwable?) {
            try {
                destination.close()
                events.close(if (cancelled) DownloadCancelled() else error)
            } catch (failure: Exception) {
                events.close(failure)
            } finally {
                // OkHttp reaches this point only after all writes and staging cleanup.
                finished.complete(Unit)
            }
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
        private const val audioPrefixBytes = 64L * 1024
        private val audioMime = Regex("audio/[a-z0-9.+-]+|application/ogg")
        private val mp4Mime = setOf("audio/mp4", "audio/m4a", "audio/x-m4a", "video/mp4", "application/mp4")

        /** The file's type, or null when it is not audio. */
        private fun mediaType(mime: String?, prefix: ByteArray): String? {
            val declared = mime?.takeIf(audioMime::matches)
            val declaredMp4 = mime in mp4Mime
            if (prefix.isEmpty() || (declared == null && !declaredMp4 && mime != null && mime != "application/octet-stream")) {
                return null
            }
            val isMp4 = matches(prefix, "ftyp", 4)
            if (declaredMp4 || isMp4) {
                if (isMp4 && hasMp4AudioTrack(prefix)) return "audio/mp4"
                return null
            }
            val magic = sniffMedia(prefix)
            if (magic != null) return declared ?: magic
            val text = try {
                Charsets.UTF_8.newDecoder().decode(ByteBuffer.wrap(prefix)).toString()
            } catch (_: CharacterCodingException) {
                null
            }
            val isText = text?.all { !it.isISOControl() || it.isWhitespace() } == true
            val leading = prefix.toString(Charsets.UTF_8).trimStart { it.isWhitespace() || it == '\ufeff' }
            val utf16Bom = prefix.size >= 2 &&
                ((prefix[0] == 0xff.toByte() && prefix[1] == 0xfe.toByte()) ||
                    (prefix[0] == 0xfe.toByte() && prefix[1] == 0xff.toByte()))
            if (isText || utf16Bom || leading.firstOrNull() in listOf('<', '{', '[') || declared == null) {
                return null
            }
            return declared
        }

        private fun matches(bytes: ByteArray, marker: String, offset: Int = 0): Boolean =
            bytes.size >= offset + marker.length &&
                marker.indices.all { bytes[it + offset] == marker[it].code.toByte() }

        private fun sniffMedia(bytes: ByteArray): String? {
            if (matches(bytes, "fLaC")) return "audio/flac"
            if (matches(bytes, "OggS")) return "application/ogg"
            if (matches(bytes, "ID3")) return "audio/mpeg"
            if (matches(bytes, "RIFF") && matches(bytes, "WAVE", 8)) return "audio/wav"
            if (bytes.size >= 2 && bytes[0] == 0xff.toByte()) {
                val header = bytes[1].toInt() and 0xff
                if (header != 0xfe && header and 0xe0 == 0xe0 && header and 0x18 != 0x08) {
                    return if (header and 0x06 == 0) "audio/aac" else "audio/mpeg"
                }
            }
            return null
        }

        private fun hasMp4AudioTrack(bytes: ByteArray): Boolean {
            val view = ByteBuffer.wrap(bytes)
            data class Box(val type: Int, val payload: Int, val end: Int)

            fun boxAt(start: Int, end: Int): Box? {
                if (start + 8 > end) return null
                val size32 = view.getInt(start).toLong() and 0xffffffffL
                val header = if (size32 == 1L) 16 else 8
                if (start + header > end) return null
                val size = if (size32 == 1L) view.getLong(start + 8) else size32
                if (size < header || size > end - start) return null
                return Box(view.getInt(start + 4), start + header, start + size.toInt())
            }

            // moov / trak / mdia / hdlr
            val path = intArrayOf(0x6d6f6f76, 0x7472616b, 0x6d646961, 0x68646c72)
            fun containsAudio(start: Int, end: Int, depth: Int): Boolean {
                var cursor = start
                while (cursor < end) {
                    val box = boxAt(cursor, end) ?: return false
                    cursor = box.end
                    if (box.type != path[depth]) continue
                    if (depth == path.lastIndex) {
                        if (box.end - box.payload >= 24 && view.getInt(box.payload) == 0 &&
                            view.getInt(box.payload + 8) == 0x736f756e) return true // soun
                    } else if (containsAudio(box.payload, box.end, depth + 1)) {
                        return true
                    }
                }
                return false
            }

            val ftyp = boxAt(0, bytes.size) ?: return false
            val payloadSize = ftyp.end - ftyp.payload
            return ftyp.type == 0x66747970 && payloadSize >= 8 && payloadSize % 4 == 0 &&
                containsAudio(ftyp.end, bytes.size, 0)
        }

        private const val maxRedirects = 5
        private val redirectStatuses = setOf(300, 301, 302, 303, 307, 308)
        private val crossOriginHeaders = setOf("accept", "accept-encoding", "accept-language", "range")
        private val followUpStatuses = setOf(408, 421, 503)
        private const val maxBodyBytes = 1024L * 1024
        private const val maxHeaderCharacters = 64 * 1024
    }
}
