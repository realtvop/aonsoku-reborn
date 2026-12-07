package github.realtvop.aonsoku.plugins.core

import android.media.AudioManager
import github.realtvop.aonsoku.sdk.generated.HostAudioGainRequest
import github.realtvop.aonsoku.sdk.generated.HostAudioLoadRequest
import github.realtvop.aonsoku.sdk.generated.HostAudioPlayerEvent
import github.realtvop.aonsoku.sdk.generated.HostAudioSeekRequest
import github.realtvop.aonsoku.sdk.generated.HostAudioPreloadRequest
import github.realtvop.aonsoku.sdk.generated.HostCancelDownloadPayload
import github.realtvop.aonsoku.sdk.generated.HostDownloadToFileErrorException
import github.realtvop.aonsoku.sdk.generated.HostDownloadToFileError
import github.realtvop.aonsoku.sdk.generated.HostInterruptionPhase
import github.realtvop.aonsoku.sdk.generated.HostLifecycleEvent
import github.realtvop.aonsoku.sdk.generated.HostNowPlayingInfo
import github.realtvop.aonsoku.sdk.generated.HostPlaybackClockAnchor
import github.realtvop.aonsoku.sdk.generated.HostSystemMediaCommand
import github.realtvop.aonsoku.sdk.generated.HostDownloadEvent
import github.realtvop.aonsoku.sdk.generated.HostDownloadRequest
import github.realtvop.aonsoku.sdk.generated.HostErrorKind
import github.realtvop.aonsoku.sdk.generated.HostHttpRequest
import github.realtvop.aonsoku.sdk.generated.HostHttpRequestError
import github.realtvop.aonsoku.sdk.generated.HostHttpRequestErrorException
import github.realtvop.aonsoku.sdk.generated.HostHttpResponse
import github.realtvop.aonsoku.sdk.generated.HostLyricsClearSongDataPayload
import github.realtvop.aonsoku.sdk.generated.HostLyricsGetCachedTextPayload
import github.realtvop.aonsoku.sdk.generated.HostLyricsGetChoicePayload
import github.realtvop.aonsoku.sdk.generated.HostLyricsGetStructuredPayload
import github.realtvop.aonsoku.sdk.generated.HostLyricsSaveCachedTextPayload
import github.realtvop.aonsoku.sdk.generated.HostLyricsSaveChoicePayload
import github.realtvop.aonsoku.sdk.generated.HostLyricsSaveStructuredPayload
import github.realtvop.aonsoku.sdk.generated.HostLyricsService
import github.realtvop.aonsoku.sdk.generated.HostSecureDeletePayload
import github.realtvop.aonsoku.sdk.generated.HostSecureGetPayload
import github.realtvop.aonsoku.sdk.generated.HostSecureSetPayload
import github.realtvop.aonsoku.sdk.generated.HostService
import github.realtvop.aonsoku.sdk.generated.HostSqlTransactionPayload
import github.realtvop.aonsoku.sdk.generated.HostWebSocketEvent
import github.realtvop.aonsoku.sdk.generated.HostWebSocketRequest
import github.realtvop.aonsoku.sdk.generated.HostWsClosePayload
import github.realtvop.aonsoku.sdk.generated.HostWsSendErrorException
import github.realtvop.aonsoku.sdk.generated.HostWsSendPayload
import github.realtvop.aonsoku.sdk.generated.SessionState
import github.realtvop.aonsoku.sdk.generated.SongQuery
import github.realtvop.aonsoku.sdk.generated.SqlExecuteResult
import github.realtvop.aonsoku.sdk.generated.SqlQueryResult
import github.realtvop.aonsoku.sdk.generated.SqlStatement
import github.realtvop.aonsoku.sdk.rpc.RpcFrameTransport
import java.io.File
import java.nio.file.Files
import java.nio.file.Path
import java.util.concurrent.ConcurrentHashMap
import java.util.concurrent.CountDownLatch
import java.util.concurrent.TimeUnit
import kotlinx.coroutines.CompletableDeferred
import kotlinx.coroutines.CoroutineStart
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.launch
import kotlinx.coroutines.withContext
import kotlinx.coroutines.async
import kotlinx.coroutines.awaitCancellation
import kotlinx.coroutines.channels.Channel
import kotlinx.coroutines.flow.Flow
import kotlinx.coroutines.flow.first
import kotlinx.coroutines.flow.flow
import kotlinx.coroutines.flow.onEach
import kotlinx.coroutines.flow.toList
import kotlinx.coroutines.runBlocking
import kotlinx.coroutines.withTimeout
import okhttp3.OkHttpClient
import okhttp3.Response
import okhttp3.WebSocket
import okhttp3.WebSocketListener
import okhttp3.mockwebserver.Dispatcher
import okhttp3.mockwebserver.MockResponse
import okhttp3.mockwebserver.MockWebServer
import okhttp3.mockwebserver.RecordedRequest
import okhttp3.mockwebserver.SocketPolicy
import okio.Buffer
import org.json.JSONArray
import org.json.JSONObject
import org.junit.Assert.assertArrayEquals
import org.junit.Assert.assertEquals
import org.junit.Assert.assertNull
import org.junit.Assert.assertFalse
import org.junit.Assert.assertThrows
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

    @Test
    fun nativePortsServeSqlSecureStorageAndHttpThroughGeneratedDispatcher() = runBlocking {
        withTimeout(10_000) {
            JdbcCoreTestDatabase().use { database ->
                MockWebServer().use { server ->
                    server.enqueue(MockResponse().setResponseCode(429).addHeader("Retry-After", "10").setBody("請稍候"))
                    val network = OkHttpClient()
                    val sql = HostSqlAdapter({ database.database }, cancellationSignal = { null })
                    val host = NativeCoreHost(
                        HostHttpAdapter(network), HostWebSocketAdapter(network),
                        HostSecureStorageAdapter(MemoryCoreSecureStorage()), sql,
                    )
                    val transport = CorePeer()
                    CoreRuntimeBridge(transport, host, TestHost()).use { bridge ->
                        assertThrows(IllegalStateException::class.java) {
                            CoreRuntimeBridge(CorePeer(), host, TestHost())
                        }
                        val session = async { bridge.client.session.getState() }
                        val request = transport.next(channel = 0, type = "Request")
                        assertEquals("Session.getState", request.getString("tag"))
                        transport.succeed(request.getString("id"), JSONObject("""{"_tag":"signedOut"}"""))
                        assertEquals(SessionState.SignedOut, session.await())

                        val library = async { bridge.client.library.querySongs(SongQuery(search = "Stars")) }
                        val libraryRequest = transport.next(channel = 0, type = "Request")
                        assertEquals("Library.querySongs", libraryRequest.getString("tag"))
                        assertEquals("Stars", libraryRequest.getJSONObject("payload").getString("search"))
                        transport.succeed(libraryRequest.getString("id"), JSONArray())
                        assertEquals(emptyList<Any>(), library.await())

                        val create = statement("CREATE TABLE typed (id INTEGER PRIMARY KEY, n, i, r, t, b)")
                        val created = transport.hostExit("Host.sqlExecute", create).getJSONObject("value")
                        assertEquals(0L, created.getLong("rowsAffected"))
                        assertTrue(created.isNull("lastInsertRowId"))

                        val values = JSONArray("""[
                            {"_tag":"null"},{"_tag":"int","value":"4294967297"},{"_tag":"real","value":1.25},
                            {"_tag":"text","value":"'; DROP TABLE typed; --"},{"_tag":"blobBase64","value":"AAH+/w=="}
                        ]""".trimIndent())
                        val insert = statement("INSERT INTO typed(n,i,r,t,b) VALUES (?, ?, ?, ?, ?)", values)
                        val inserted = transport.hostExit("Host.sqlExecute", insert).getJSONObject("value")
                        assertEquals(1L, inserted.getLong("rowsAffected"))
                        assertEquals("1", inserted.getString("lastInsertRowId"))
                        val badTransaction = JSONObject().put("statements", JSONArray().put(insert)
                            .put(statement("INSERT INTO typed(id) VALUES (1)")))
                        val failed = transport.hostExit("Host.sqlTransaction", badTransaction)
                        assertEquals("Failure", failed.getString("_tag"))
                        val error = failed.getJSONArray("cause").getJSONObject(0).getJSONObject("error")
                        assertEquals("HostError", error.getString("_tag"))
                        assertEquals("other", error.getString("kind"))

                        val commitInsideBatch = JSONObject().put("statements", JSONArray().put(insert)
                            .put(statement("/* ignore */ ; END")))
                        assertEquals("Failure", transport.hostExit("Host.sqlTransaction", commitInsideBatch).getString("_tag"))

                        for (integer in listOf(Long.MIN_VALUE, Long.MAX_VALUE)) {
                            val exact = integer.toString()
                            val param = JSONArray().put(JSONObject().put("_tag", "int").put("value", exact))
                            val insertId = transport.hostExit("Host.sqlExecute", statement("INSERT INTO typed(id) VALUES (?)", param))
                            assertEquals(exact, insertId.getJSONObject("value").getString("lastInsertRowId"))
                            val read = transport.hostExit("Host.sqlQuery", statement("SELECT id FROM typed WHERE id = ?", param))
                            assertEquals(exact, read.getJSONObject("value").getJSONArray("rows")
                                .getJSONArray(0).getJSONObject(0).getString("value"))
                        }

                        val query = statement("SELECT n,i,r,t,b FROM typed WHERE b = ?", JSONArray().put(values.getJSONObject(4)))
                        val result = transport.hostExit("Host.sqlQuery", query).getJSONObject("value")
                        assertEquals(listOf("n", "i", "r", "t", "b"), result.getJSONArray("columns").let { names ->
                            (0 until names.length()).map(names::getString)
                        })
                        val rows = result.getJSONArray("rows")
                        assertEquals(1, rows.length())
                        val row = rows.getJSONArray(0)
                        assertEquals(values.length(), row.length())
                        repeat(values.length()) { column ->
                            val expected = values.getJSONObject(column)
                            val actual = row.getJSONObject(column)
                            assertEquals(expected.getString("_tag"), actual.getString("_tag"))
                            assertEquals(expected.opt("value"), actual.opt("value"))
                        }

                        val key = JSONObject().put("key", "credentials")
                        val credential = JSONObject(key.toString()).put("value", "星")
                        assertTrue(transport.hostExit("Host.secureGet", key).isNull("value"))
                        assertTrue(transport.hostExit("Host.secureSet", credential).isNull("value"))
                        assertEquals("星", transport.hostExit("Host.secureGet", key).getString("value"))
                        assertTrue(transport.hostExit("Host.secureDelete", key).isNull("value"))
                        assertTrue(transport.hostExit("Host.secureGet", key).isNull("value"))

                        val http = transport.hostExit("Host.httpRequest", JSONObject()
                            .put("url", server.url("/rest/ping.view").toString()).put("timeoutMs", 1500)
                            .put("method", "POST").put("body", "AAH+/w==").put("headers", JSONObject()
                                .put("Content-Type", "application/octet-stream").put("Content-Transfer-Encoding", "base64")))
                            .getJSONObject("value")
                        assertEquals(429, http.getInt("status"))
                        assertEquals("10", http.getJSONObject("headers").getString("retry-after"))
                        assertEquals("請稍候", http.getString("body"))
                        val incoming = checkNotNull(server.takeRequest(2, TimeUnit.SECONDS))
                        assertEquals("POST", incoming.method)
                        assertEquals("application/octet-stream", incoming.getHeader("Content-Type"))
                        assertArrayEquals(byteArrayOf(0, 1, -2, -1), incoming.body.readByteArray())
                    }
                    host.close()
                }
            }
        }
    }

    @Test
    fun writesReturnTheFirstResponseAndUpgradeRedirectsStayOnOrigin(): Unit = runBlocking {
        withTimeout(5_000) {
            MockWebServer().use { origin ->
                MockWebServer().use { redirected ->
                    val network = OkHttpClient()
                    val adapter = HostHttpAdapter(network)
                    val payload = HostHttpRequest(
                        body = null, headers = emptyMap(), idempotent = false, method = "GET",
                        timeoutMs = 1_000, url = origin.url("/rest/createPlaylist.view").toString(),
                    )
                    origin.enqueue(MockResponse().setResponseCode(503).addHeader("Retry-After", "0").setBody("busy"))
                    val response = adapter.httpRequest(payload)
                    assertEquals(503L, response.status)
                    assertEquals("0", response.headers["retry-after"])
                    assertEquals("busy", response.body)
                    assertEquals(1, origin.requestCount)

                    for (write in listOf(payload, payload.copy(method = "POST", body = "mutation", idempotent = true))) {
                        origin.enqueue(MockResponse().setResponseCode(307).addHeader("Location", redirected.url("/write")))
                        assertEquals(307L, adapter.httpRequest(write).status)
                    }
                    assertEquals(3, origin.requestCount)

                    origin.enqueue(MockResponse().setResponseCode(302).addHeader("Location", redirected.url("/socket")))
                    val result = HostWebSocketAdapter(network).events(
                        HostWebSocketRequest(emptyMap(), origin.url("/realtime?ticket=test").toString()),
                    ).first()
                    assertTrue(result is HostWebSocketEvent.Error)
                    assertEquals(0, redirected.requestCount)
                }
            }
        }
    }

    @Test
    fun idempotentReadsFollowBoundedRedirectsAndStripCrossOriginCredentials(): Unit = runBlocking {
        withTimeout(5_000) {
            MockWebServer().use { origin ->
                MockWebServer().use { redirected ->
                    val adapter = HostHttpAdapter(OkHttpClient())
                    val headers = mapOf(
                        "Authorization" to "Bearer test", "Cookie" to "session=test",
                        "Proxy-Authorization" to "test", "X-Api-Key" to "test", "Accept" to "application/json",
                    )
                    val payload = HostHttpRequest(
                        body = null, headers = headers, idempotent = true, method = "GET",
                        timeoutMs = 2_000, url = origin.url("/initial?token=test").toString(),
                    )
                    origin.enqueue(MockResponse().setResponseCode(301).addHeader("Location", "/same-origin"))
                    origin.enqueue(MockResponse().setResponseCode(302).addHeader("Location", redirected.url("/metadata")))
                    redirected.enqueue(MockResponse().setBody("metadata"))
                    assertEquals("metadata", adapter.httpRequest(payload).body)
                    val initial = checkNotNull(origin.takeRequest(1, TimeUnit.SECONDS))
                    val sameOrigin = checkNotNull(origin.takeRequest(1, TimeUnit.SECONDS))
                    for ((name, value) in headers) {
                        assertEquals(value, initial.getHeader(name))
                        assertEquals(value, sameOrigin.getHeader(name))
                    }
                    val target = checkNotNull(redirected.takeRequest(1, TimeUnit.SECONDS))
                    assertEquals("/metadata", target.path)
                    for (name in headers.keys - "Accept") assertNull(target.getHeader(name))
                    assertEquals("application/json", target.getHeader("Accept"))

                    repeat(6) { origin.enqueue(MockResponse().setResponseCode(303).addHeader("Location", "/loop")) }
                    assertEquals(303L, adapter.httpRequest(payload.copy(method = "HEAD")).status)
                    repeat(6) {
                        assertEquals("HEAD", checkNotNull(origin.takeRequest(1, TimeUnit.SECONDS)).method)
                    }
                    assertEquals(8, origin.requestCount)
                }
            }
        }
    }

    @Test
    fun idempotentDownloadFollowsCdnRedirectAndPublishesVerifiedAudio(): Unit = runBlocking {
        withTimeout(5_000) {
            withDownloadFixture { origin, fs, directory, http ->
                MockWebServer().use { cdn ->
                    val bytes = "fLaC".toByteArray() + byteArrayOf(0, 1, -1)
                    origin.enqueue(MockResponse().setResponseCode(307).addHeader("Location", cdn.url("/audio.flac")))
                    cdn.enqueue(MockResponse().setHeader("Content-Type", "application/octet-stream").setBody(Buffer().write(bytes)))
                    val destination = directory.resolve("redirected.partial")
                    val download = downloadRequest(origin, destination)
                    val events = mutableListOf<HostDownloadEvent>()
                    http.downloadToFile(
                        download.copy(request = download.request.copy(idempotent = true, headers = mapOf("Cookie" to "session=test"))),
                        fs,
                    ) { events.addAll(it) }

                    assertEquals(HostDownloadEvent.Completed("audio/flac", destination.path), events.last())
                    assertArrayEquals(bytes, destination.readBytes())
                    assertEquals("session=test", checkNotNull(origin.takeRequest(1, TimeUnit.SECONDS)).getHeader("Cookie"))
                    assertNull(checkNotNull(cdn.takeRequest(1, TimeUnit.SECONDS)).getHeader("Cookie"))
                }
            }
        }
    }

    @Test
    fun okhttpStreamsDownloadAndWebSocketEventsAndReleasesCancelledSocket(): Unit = runBlocking {
        withTimeout(10_000) {
            MockWebServer().use { server ->
                val directory = Files.createTempDirectory(Path.of("build"), "core-bridge-").toFile()
                try {
                    val network = OkHttpClient()
                    val fs = fileSystem(directory)
                    val staging = File(fs.storagePaths().tempDir)
                    val content = ByteArray(25_000) { it.toByte() }
                    server.enqueue(MockResponse().setHeader("Content-Type", "audio/flac")
                        .setBody(Buffer().write(content)).throttleBody(8_192, 30, TimeUnit.MILLISECONDS))
                    val destination = staging.resolve("song.bin")
                    val download = HostDownloadRequest(
                        destPath = destination.path,
                        request = HostHttpRequest(body = null, headers = emptyMap(), method = "GET", timeoutMs = 2_000, url = server.url("/download").toString()),
                    )
                    val changes = mutableListOf<HostDownloadEvent>()
                    HostHttpAdapter(network).downloadToFile(download, fs) { changes.addAll(it) }
                    assertArrayEquals(content, destination.readBytes())
                    assertTrue(changes.any { it is HostDownloadEvent.Progress })
                    assertEquals(HostDownloadEvent.Completed("audio/flac", destination.path), changes.last())
                    assertEquals(listOf("song.bin"), staging.list()?.toList())
                    fs.close()

                    val echo = object : WebSocketListener() {
                        override fun onMessage(webSocket: WebSocket, text: String) {
                            webSocket.send("echo:$text")
                        }
                        override fun onClosing(webSocket: WebSocket, code: Int, reason: String) {
                            webSocket.close(code, reason)
                        }
                    }
                    server.enqueue(MockResponse().withWebSocketUpgrade(echo))
                    val sockets = HostWebSocketAdapter(network)
                    val request = HostWebSocketRequest(emptyMap(), server.url("/events").toString())
                    var connectionId = ""
                    val message = sockets.events(request).first { event ->
                        when (event) {
                            is HostWebSocketEvent.Open -> {
                                connectionId = event.connectionId
                                sockets.wsSend(HostWsSendPayload(connectionId, "ping"))
                                false
                            }
                            is HostWebSocketEvent.Message -> true
                            else -> error("Unexpected event $event")
                        }
                    }
                    assertEquals(HostWebSocketEvent.Message("echo:ping"), message)
                    assertThrows(HostWsSendErrorException::class.java) {
                        sockets.wsSend(HostWsSendPayload(connectionId, "late"))
                    }
                    server.enqueue(MockResponse().withWebSocketUpgrade(echo))
                    val closed = sockets.events(request).onEach { event ->
                        if (event is HostWebSocketEvent.Open) {
                            sockets.wsClose(HostWsClosePayload(1000, event.connectionId, "done"))
                        }
                    }.toList()
                    assertEquals(HostWebSocketEvent.Closed(1000, "done"), closed.last())

                    server.enqueue(MockResponse().setSocketPolicy(SocketPolicy.NO_RESPONSE))
                    try {
                        HostHttpAdapter(network).httpRequest(download.request.copy(timeoutMs = 100))
                        error("Expected a timeout")
                    } catch (error: HostHttpRequestErrorException) {
                        assertEquals(HostHttpRequestError.HostError(HostErrorKind.Timeout), error.error)
                    }
                } finally {
                    directory.deleteRecursively()
                }
            }
        }
    }

    @Test
    fun downloadRejectsHttp200SubsonicErrorDocuments(): Unit = runBlocking {
        withTimeout(5_000) {
            withDownloadFixture { server, fs, directory, http ->
                val dest = directory.resolve("song.partial")
                for ((type, body) in listOf(
                    "text/xml" to """<?xml version="1.0"?><subsonic-response status="failed"/>""",
                    "audio/flac" to """{"subsonic-response":{"status":"failed"}}""",
                    "text/html" to "<html>Login required</html>",
                    "application/octet-stream" to "Login required",
                )) {
                    server.enqueue(MockResponse().setHeader("Content-Type", type).setBody(body))
                    try {
                        http.downloadToFile(downloadRequest(server, dest), fs) {}
                        error("Published an error document")
                    } catch (error: HostDownloadToFileErrorException) {
                        assertEquals(HostDownloadToFileError.HostError(HostErrorKind.Network), error.error)
                    }
                    assertEquals(emptyList<String>(), directory.list()?.toList())
                }
            }
        }
    }

    @Test
    fun mp4DownloadRequiresAnAudioTrackBeforePublishing(): Unit = runBlocking {
        fun box(type: String, contents: ByteArray): ByteArray =
            Buffer().writeInt(contents.size + 8).writeUtf8(type).write(contents).readByteArray()

        withTimeout(5_000) {
            withDownloadFixture { server, fs, directory, http ->
                val dest = directory.resolve("song.partial")
                for (handler in listOf("vide", "soun")) {
                    val hdlr = ByteArray(8) + handler.toByteArray() + ByteArray(12)
                    val body = box("ftyp", "isom".toByteArray() + ByteArray(4)) +
                        box("free", ByteArray(512)) +
                        box("moov", box("trak", box("mdia", box("hdlr", hdlr))))
                    server.enqueue(MockResponse().setHeader("Content-Type", "video/mp4").setBody(Buffer().write(body)))
                    if (handler == "soun") {
                        val events = mutableListOf<HostDownloadEvent>()
                        http.downloadToFile(downloadRequest(server, dest), fs) { events.addAll(it) }
                        assertEquals(HostDownloadEvent.Completed("audio/mp4", dest.path), events.last())
                        assertArrayEquals(body, dest.readBytes())
                    } else {
                        try {
                            http.downloadToFile(downloadRequest(server, dest), fs) {}
                            error("Published an MP4 without an audio track")
                        } catch (error: HostDownloadToFileErrorException) {
                            assertEquals(HostDownloadToFileError.HostError(HostErrorKind.Network), error.error)
                        }
                        assertEquals(emptyList<String>(), directory.list()?.toList())
                    }
                }
            }
        }
    }

    @Test
    fun cancelDownloadWaitsForStagingWritesToStop(): Unit = runBlocking {
        withTimeout(5_000) {
            withDownloadFixture { server, fs, directory, http ->
                val dest = directory.resolve("song.partial")
                server.enqueue(MockResponse().setHeader("Content-Type", "audio/flac")
                    .setBody(Buffer().write(ByteArray(65_536) { it.toByte() }))
                    .throttleBody(8_192, 1, TimeUnit.SECONDS))
                val wrote = CompletableDeferred<Unit>()
                val transfer = async {
                    try {
                        http.downloadToFile(downloadRequest(server, dest), fs) { events ->
                            if (events.any { it is HostDownloadEvent.Progress }) wrote.complete(Unit)
                        }
                        error("A cancelled transfer completed")
                    } catch (error: HostDownloadToFileErrorException) {
                        assertEquals(HostDownloadToFileError.HostError(HostErrorKind.Cancelled), error.error)
                    }
                }
                wrote.await()
                assertTrue(directory.list()?.any { it.startsWith(".") && it.endsWith(".partial") } == true)
                http.cancelDownload(HostCancelDownloadPayload(dest.path), fs)
                assertEquals(emptyList<String>(), directory.list()?.toList())
                transfer.await()
                assertEquals(emptyList<String>(), directory.list()?.toList())
            }
        }
    }

    @Test
    fun downloadRejectsParentSwappedForSymlinkAfterRequestWasDispatched(): Unit = runBlocking {
        withTimeout(5_000) {
            withDownloadFixture { server, fs, directory, http ->
                val original = directory.resolve("original")
                val moved = directory.resolve("moved")
                val outside = checkNotNull(directory.parentFile).resolve("outside").apply { mkdir() }
                val publishResponse = CountDownLatch(1)
                server.dispatcher = object : Dispatcher() {
                    override fun dispatch(request: RecordedRequest): MockResponse {
                        check(publishResponse.await(4, TimeUnit.SECONDS))
                        return MockResponse().setHeader("Content-Type", "audio/flac")
                            .setBody(Buffer().write(byteArrayOf(0, 1, -1)))
                    }
                }
                val transfer = async {
                    try {
                        http.downloadToFile(downloadRequest(server, original.resolve("song.partial")), fs) {}
                        error("Published a download after its destination moved")
                    } catch (error: HostDownloadToFileErrorException) {
                        assertEquals(HostDownloadToFileError.HostError(HostErrorKind.Other), error.error)
                    }
                }
                try {
                    checkNotNull(withContext(Dispatchers.IO) { server.takeRequest(2, TimeUnit.SECONDS) })
                    Files.move(original.toPath(), moved.toPath())
                    Files.createSymbolicLink(original.toPath(), outside.toPath())
                    publishResponse.countDown()
                    transfer.await()
                    assertEquals(emptyList<String>(), outside.list()?.toList())
                    assertEquals(emptyList<String>(), moved.list()?.toList())
                } finally {
                    publishResponse.countDown()
                    if (Files.isSymbolicLink(original.toPath())) Files.delete(original.toPath())
                }
            }
        }
    }

    @Test
    fun permanentFocusLossClearsRequestAndExplicitPlayCanReacquire(): Unit = runBlocking {
        withTimeout(2_000) {
            val requests = mutableListOf<(Int) -> Unit>()
            var abandoned = 0
            val focus = CoreAudioFocus { callback ->
                requests.add(callback)
                val abandon: () -> Unit = { abandoned++ }
                abandon
            }
            val interruptions = Channel<HostLifecycleEvent>(Channel.UNLIMITED)
            val collector = launch(start = CoroutineStart.UNDISPATCHED) {
                focus.events.collect { interruptions.send(it) }
            }
            try {
                focus.acquire()
                val first = requests.single()
                first(AudioManager.AUDIOFOCUS_LOSS_TRANSIENT)
                assertEquals(HostLifecycleEvent.AudioInterruption(HostInterruptionPhase.Began, false), interruptions.receive())
                first(AudioManager.AUDIOFOCUS_GAIN)
                assertEquals(HostLifecycleEvent.AudioInterruption(HostInterruptionPhase.Ended, true), interruptions.receive())
                first(AudioManager.AUDIOFOCUS_LOSS)
                assertEquals(HostLifecycleEvent.AudioInterruption(HostInterruptionPhase.Lost, false), interruptions.receive())
                assertEquals(1, abandoned)

                focus.acquire()
                assertEquals(2, requests.size)
                first(AudioManager.AUDIOFOCUS_GAIN)
                requests.last()(AudioManager.AUDIOFOCUS_LOSS_TRANSIENT_CAN_DUCK)
                assertEquals(HostLifecycleEvent.AudioInterruption(HostInterruptionPhase.Began, false), interruptions.receive())
                focus.release()
                assertEquals(2, abandoned)
            } finally {
                collector.cancel()
            }
        }
    }

    @Test
    fun shutdownAwaitsCoreFinalizerReverseCallsBeforeClosingTransport(): Unit = runBlocking {
        withTimeout(5_000) {
            val transport = CorePeer()
            val host = TestHost()
            CoreRuntimeBridge(transport, host, host).use { bridge ->
                val closing = async { bridge.shutdown() }
                val request = transport.next(channel = 0, type = "Request")
                assertEquals("Session.shutdown", request.getString("tag"))
                assertFalse(closing.isCompleted)
                val response = transport.hostExit("Host.secureGet", JSONObject().put("key", "test-finalizer"))
                response.assertSuccess()
                assertTrue(response.isNull("value"))
                transport.succeed(request.getString("id"), JSONObject.NULL)
                closing.await()
                bridge.shutdown()
                assertEquals(0, transport.subscriberCount)
            }
        }
    }

    private fun fileSystem(root: File) = HostFileSystemAdapter(
        root.resolve("cache"), root.resolve("downloads"), root.resolve("staging"), root.resolve("database"), JvmCoreFiles,
    )

    private suspend fun withDownloadFixture(
        test: suspend (MockWebServer, HostFileSystemAdapter, File, HostHttpAdapter) -> Unit,
    ) {
        val root = Files.createTempDirectory(Path.of("build"), "core-bridge-").toFile()
        try {
            MockWebServer().use { server ->
                fileSystem(root).use { fs ->
                    test(server, fs, File(fs.storagePaths().tempDir), HostHttpAdapter(OkHttpClient()))
                }
            }
        } finally {
            root.deleteRecursively()
        }
    }

    private fun downloadRequest(server: MockWebServer, dest: File) = HostDownloadRequest(
        destPath = dest.path,
        request = HostHttpRequest(
            body = null, headers = emptyMap(), method = "GET", timeoutMs = 4_000, url = server.url("/download").toString(),
        ),
    )

    @Test
    fun phase3PortsRoundTripThroughGeneratedDispatcher() = runBlocking {
        withTimeout(10_000) {
            val root = Files.createTempDirectory("aonsoku-core-files").toFile()
            try {
                val fs = HostFileSystemAdapter(
                    root.resolve("cache"), root.resolve("downloads"), root.resolve("temp"), root.resolve("db"), JvmCoreFiles,
                )
                JdbcCoreTestDatabase().use { database ->
                    val network = OkHttpClient()
                    val audio = RecordingCoreAudio()
                    val media = RecordingCoreMedia()
                    val lifecycleEnded = CompletableDeferred<Unit>()
                    val lifecycle = HostLifecycleAdapter {
                        heldEvent(HostLifecycleEvent.NetworkChanged(metered = true, online = true), lifecycleEnded)
                    }
                    val transport = CorePeer()
                    NativeCoreHost(
                        HostHttpAdapter(network), HostWebSocketAdapter(network),
                        HostSecureStorageAdapter(MemoryCoreSecureStorage()),
                        HostSqlAdapter({ database.database }, cancellationSignal = { null }),
                        fileSystem = fs, audioPlayer = HostAudioPlayerAdapter(audio),
                        lifecycle = lifecycle, systemMedia = HostSystemMediaAdapter(media),
                    ).use { host ->
                        CoreRuntimeBridge(transport, host, TestHost()).use {
                            val paths = transport.hostExit("HostFileSystem.storagePaths").getJSONObject("value")
                            val cache = File(paths.getString("cacheDir"))
                            val downloads = File(paths.getString("downloadsDir"))
                            val stage = File(paths.getString("tempDir"), "song.partial")
                            val local = downloads.resolve("song.flac")
                            val copy = cache.resolve("copy.flac")
                            val bytes = byteArrayOf(0, 17, -1)
                            stage.writeBytes(bytes)
                            local.writeText("replace this file")
                            assertArrayEquals(bytes, stage.readBytes())
                            transport.hostExit("HostFileSystem.atomicMove", transfer(stage.path, local.path)).assertSuccess()
                            transport.hostExit("HostFileSystem.copyFile", transfer(local.path, copy.path)).assertSuccess()
                            assertArrayEquals(bytes, local.readBytes())
                            assertArrayEquals(bytes, copy.readBytes())
                            val stat = transport.hostExit("HostFileSystem.stat", fileAt(copy.path)).getJSONObject("value")
                            assertTrue(stat.getBoolean("exists"))
                            assertEquals("3", stat.getString("sizeBytes"))
                            assertTrue(stat.getString("modifiedAtMs").toLong() > 0)
                            val capacity = transport.hostExit("HostFileSystem.freeBytes", fileAt(cache.path))
                            assertTrue(capacity.getString("value").toLong() > 0)

                            val outsideDirectory = root.resolve("cache2").apply { mkdir() }
                            val outside = outsideDirectory.resolve("outside.flac")
                            outside.writeBytes(bytes)
                            val outsideLink = cache.resolve("escape")
                            Files.createSymbolicLink(outsideLink.toPath(), outsideDirectory.toPath())
                            val dangling = cache.resolve("dangling")
                            Files.createSymbolicLink(dangling.toPath(), outsideDirectory.resolve("missing").toPath())
                            for (path in listOf(outside.path, cache.path + "/../cache2/outside.flac",
                                outsideLink.resolve(outside.name).path, outsideLink.resolve("missing").path, dangling.path)) {
                                transport.hostExit("HostFileSystem.stat", fileAt(path)).assertHostError()
                            }
                            transport.hostExit(
                                "HostFileSystem.atomicMove", transfer(copy.path, outsideLink.resolve("new.flac").path),
                            ).assertHostError()
                            transport.hostExit("Host.downloadToFile", JSONObject().put("destPath", outside.path)
                                .put("request", JSONObject("""{
                                    "body":null,"headers":{},"method":"GET","timeoutMs":1000,"url":"http://127.0.0.1:1"
                                }"""))).assertHostError()
                            transport.hostExit("HostFileSystem.delete", fileAt(cache.path).put("recursive", true)).assertHostError()
                            transport.hostExit("HostFileSystem.delete", fileAt(copy.path)).assertSuccess()
                            assertEquals(false, transport.hostExit("HostFileSystem.exists", fileAt(copy.path)).getBoolean("value"))
                            assertArrayEquals(bytes, outside.readBytes())
                            // Remove the fixture links before the test root's recursive cleanup.
                            Files.delete(outsideLink.toPath())
                            Files.delete(dangling.toPath())

                            val source = JSONObject().put("urlOrPath", local.path).put("headers", JSONObject())
                                .put("mimeType", "audio/flac").put("songId", "track")
                            transport.hostExit("HostAudioPlayer.load", JSONObject().put("source", source)
                                .put("startTimeSec", 2.5).put("autoplay", true).put("loadGeneration", 17)).assertSuccess()
                            val preload = JSONObject().put("source", source).put("loadGeneration", 17)
                            transport.hostExit("HostAudioPlayer.preloadNext", preload).assertSuccess()
                            transport.hostExit("HostAudioPlayer.setGain", JSONObject().put("linearGain", 0.5)).assertSuccess()
                            transport.hostExit("HostAudioPlayer.pause").assertSuccess()
                            transport.hostExit("HostAudioPlayer.seek", JSONObject().put("positionSec", 1.25)).assertSuccess()
                            transport.hostExit("HostAudioPlayer.play").assertSuccess()
                            transport.hostExit("HostAudioPlayer.stop").assertSuccess()
                            assertEquals(local.path, audio.loaded?.source?.urlOrPath)
                            assertEquals(17L, audio.loaded?.loadGeneration)
                            assertEquals(17L, audio.preloaded?.loadGeneration)
                            assertEquals(listOf("load", "preload", "gain", "pause", "seek", "play", "stop"), audio.calls)
                            assertEquals(0.5, audio.lastGain, 0.0)

                            transport.hostExit("HostSystemMedia.publishNowPlaying", JSONObject("""{
                                "album":"Album","artist":"Artist","artworkUrl":null,"canNext":true,"canPause":true,
                                "canPlay":false,"canPrevious":false,"canSeek":true,"durationSec":40,
                                "isPlaying":true,"playbackRate":1,"positionSec":2.5,"songId":"track","title":"Song"
                            }""")).assertSuccess()
                            assertEquals("Song", media.info?.title)

                            transport.hostEvent("HostAudioPlayer.events") { event ->
                                assertEquals("clockAnchor", event.getString("_tag"))
                                assertEquals("2000", event.getJSONObject("anchor").getString("anchorMonotonicMs"))
                                assertEquals(17L, event.getLong("loadGeneration"))
                            }
                            audio.ended.await()
                            transport.hostEvent("HostSystemMedia.commands") { event ->
                                assertEquals("seek", event.getString("_tag"))
                                assertEquals(2.5, event.getDouble("positionSec"), 0.0)
                            }
                            media.ended.await()
                            transport.hostEvent("HostLifecycle.events") { event ->
                                assertEquals("networkChanged", event.getString("_tag"))
                                assertTrue(event.getBoolean("online"))
                                assertTrue(event.getBoolean("metered"))
                            }
                            lifecycleEnded.await()
                            transport.hostExit("HostSystemMedia.clear").assertSuccess()
                            assertEquals(null, media.info)
                        }
                    }
                    assertEquals(0, transport.subscriberCount)
                }
            } finally {
                root.deleteRecursively()
            }
        }
    }

    private fun JSONObject.assertSuccess() = assertEquals("Success", getString("_tag"))

    private fun JSONObject.assertHostError() {
        assertEquals("Failure", getString("_tag"))
        val error = getJSONArray("cause").getJSONObject(0).getJSONObject("error")
        assertEquals("HostError", error.getString("_tag"))
        assertEquals("other", error.getString("kind"))
    }

    private fun fileAt(path: String) = JSONObject().put("path", path)

    private fun transfer(from: String, to: String) = JSONObject().put("fromPath", from).put("toPath", to)

    private class RecordingCoreAudio : CoreAudioPlayerBackend {
        val ended = CompletableDeferred<Unit>()
        val calls = mutableListOf<String>()
        var loaded: HostAudioLoadRequest? = null
        var preloaded: HostAudioPreloadRequest? = null
        var lastGain = 1.0

        override suspend fun load(request: HostAudioLoadRequest) {
            loaded = request
            calls += "load"
        }
        override suspend fun preloadNext(request: HostAudioPreloadRequest) {
            preloaded = request
            calls += "preload"
        }
        override suspend fun play() { calls += "play" }
        override suspend fun pause() { calls += "pause" }
        override suspend fun seek(request: HostAudioSeekRequest) { calls += "seek" }
        override suspend fun stop() { calls += "stop" }
        override suspend fun setGain(request: HostAudioGainRequest) {
            lastGain = request.linearGain
            calls += "gain"
        }

        override fun events() = heldEvent(HostAudioPlayerEvent.ClockAnchor(
            HostPlaybackClockAnchor("2000", 2.5, true, 10.0, 1.0), checkNotNull(loaded).loadGeneration,
        ), ended)
    }

    private class RecordingCoreMedia : CoreSystemMediaBackend {
        val ended = CompletableDeferred<Unit>()
        var info: HostNowPlayingInfo? = null

        override suspend fun publishNowPlaying(info: HostNowPlayingInfo) { this.info = info }
        override suspend fun clear() { info = null }
        override fun commands() = heldEvent(HostSystemMediaCommand.Seek(2.5), ended)
    }

    private companion object {
        fun <T> heldEvent(value: T, ended: CompletableDeferred<Unit>): Flow<T> = flow {
            try {
                emit(value)
                awaitCancellation()
            } finally {
                ended.complete(Unit)
            }
        }
    }

    private fun statement(sql: String, params: JSONArray = JSONArray()) =
        JSONObject().put("sql", sql).put("params", params)

    private class MemoryCoreSecureStorage : CoreSecureStorage {
        private val values = ConcurrentHashMap<String, String>()
        override fun get(key: String): String? = values[key]
        override fun set(key: String, value: String) { values[key] = value }
        override fun delete(key: String) { values.remove(key) }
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

        private var nextHostId = 100

        private fun hostRequest(tag: String, payload: Any): Int = nextHostId++.also { id ->
            deliver(1, JSONObject().put("_tag", "Request").put("id", id).put("tag", tag)
                .put("headers", JSONArray()).put("payload", payload).toString())
        }

        suspend fun hostEvent(tag: String, check: (JSONObject) -> Unit) {
            val id = hostRequest(tag, JSONObject.NULL)
            val chunk = next(channel = 1, type = "Chunk")
            assertEquals(id, chunk.getInt("requestId"))
            check(chunk.getJSONArray("values").getJSONObject(0))
            deliver(1, """{"_tag":"Interrupt","requestId":$id}""")
        }

        suspend fun hostExit(tag: String, payload: Any = JSONObject.NULL): JSONObject {
            val id = hostRequest(tag, payload)
            val reply = next(channel = 1, type = "Exit")
            assertEquals(id, reply.getInt("requestId"))
            return reply.getJSONObject("exit")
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
        override suspend fun cancelDownload(payload: HostCancelDownloadPayload): Unit = error("Unexpected cancelDownload")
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
