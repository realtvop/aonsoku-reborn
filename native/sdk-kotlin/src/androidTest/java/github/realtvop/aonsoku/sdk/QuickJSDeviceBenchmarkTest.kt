package github.realtvop.aonsoku.sdk

import android.content.Context
import android.os.SystemClock
import android.util.Log
import androidx.test.core.app.ApplicationProvider
import androidx.test.ext.junit.runners.AndroidJUnit4
import github.realtvop.aonsoku.sdk.generated.CoreRpcClient
import github.realtvop.aonsoku.sdk.generated.HostHttpRequest
import github.realtvop.aonsoku.sdk.generated.HostHttpResponse
import github.realtvop.aonsoku.sdk.generated.HostLyricsGetCachedTextPayload
import github.realtvop.aonsoku.sdk.generated.HostLyricsGetCachedTextSuccess
import github.realtvop.aonsoku.sdk.generated.HostLyricsGetChoicePayload
import github.realtvop.aonsoku.sdk.generated.HostLyricsGetChoiceSuccess
import github.realtvop.aonsoku.sdk.generated.HostLyricsGetStructuredPayload
import github.realtvop.aonsoku.sdk.generated.HostLyricsGetStructuredSuccessItem
import github.realtvop.aonsoku.sdk.generated.HostLyricsSaveCachedTextPayload
import github.realtvop.aonsoku.sdk.generated.HostSecureGetPayload
import github.realtvop.aonsoku.sdk.generated.LyricsLoadPayload
import github.realtvop.aonsoku.sdk.generated.LyricsResult
import github.realtvop.aonsoku.sdk.generated.LyricsResultSyncedLinesItem
import github.realtvop.aonsoku.sdk.generated.LyricsSettingsInput
import github.realtvop.aonsoku.sdk.generated.LyricsSettingsInputSourcePriorityItem
import github.realtvop.aonsoku.sdk.generated.LyricsSongQuery
import github.realtvop.aonsoku.sdk.generated.QueueSetContextQueuePayload
import github.realtvop.aonsoku.sdk.generated.QueueSong
import github.realtvop.aonsoku.sdk.generated.SessionState
import github.realtvop.aonsoku.sdk.quickjs.QuickJSHost
import github.realtvop.aonsoku.sdk.rpc.EffectRpcSdk
import github.realtvop.aonsoku.sdk.rpc.RpcChannel
import github.realtvop.aonsoku.sdk.rpc.RpcMessage
import github.realtvop.aonsoku.sdk.rpc.RpcVoid
import github.realtvop.aonsoku.sdk.rpc.decodeFrame
import java.io.File
import java.util.Locale
import java.util.concurrent.atomic.AtomicInteger
import kotlinx.coroutines.CompletableDeferred
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.awaitCancellation
import kotlinx.coroutines.cancelAndJoin
import kotlinx.coroutines.currentCoroutineContext
import kotlinx.coroutines.delay
import kotlinx.coroutines.isActive
import kotlinx.coroutines.launch
import kotlinx.coroutines.runBlocking
import kotlinx.coroutines.withTimeout
import kotlinx.serialization.builtins.nullable
import kotlinx.serialization.builtins.ListSerializer
import kotlinx.serialization.builtins.serializer
import kotlinx.serialization.json.JsonObject
import kotlinx.serialization.json.buildJsonObject
import kotlinx.serialization.json.jsonPrimitive
import kotlinx.serialization.json.put
import org.junit.Assert.assertEquals
import org.junit.Assert.assertTrue
import org.junit.Test
import org.junit.runner.RunWith

@RunWith(AndroidJUnit4::class)
class QuickJSDeviceBenchmarkTest {
    @Test
    fun phase0BenchmarkAndBidirectionalInterrupt(): Unit = runBlocking {
        withTimeout(30_000) {
            val filename = "phase0-core.bundle.js"
            val bundle = bundle(filename)
            val started = SystemClock.elapsedRealtimeNanos()
            QuickJSHost().use { runtime ->
                EffectRpcSdk(runtime).use { sdk ->
                    val text = "音楽 🎵"
                    val entered = CompletableDeferred<String>()
                    val exited = CompletableDeferred<Boolean>()
                    sdk.host.registerUnary("Host.fetchLabel", JsonObject.serializer(), String.serializer()) {
                        "native:${it.getValue("text").jsonPrimitive.content}"
                    }
                    sdk.host.registerUnary("Host.awaitCancel", JsonObject.serializer(), String.serializer()) { payload ->
                        try {
                            entered.complete(payload.getValue("label").jsonPrimitive.content)
                            awaitCancellation()
                        } finally {
                            exited.complete(!currentCoroutineContext().isActive)
                        }
                    }

                    runtime.evalModule(bundle, filename)
                    assertEquals(text, sdk.phase0TextCall("echo", "text", text))
                    val coldStartMs = millisecondsSince(started)
                    val idleRss = rssKiB()
                    val peak = AtomicInteger(idleRss)
                    val sampling = CompletableDeferred<Unit>()
                    val sampler = launch(Dispatchers.IO) {
                        while (isActive) {
                            peak.accumulateAndGet(rssKiB(), ::maxOf)
                            sampling.complete(Unit)
                            delay(5)
                        }
                    }
                    var count = 0
                    sampling.await()
                    val streamStarted = SystemClock.elapsedRealtimeNanos()
                    val stream10kMs = try {
                        sdk.songs(10_000).collect { song ->
                            assertEquals("song-${++count}", song.getValue("id").jsonPrimitive.content)
                        }
                        millisecondsSince(streamStarted)
                    } finally {
                        sampler.cancelAndJoin()
                    }
                    assertEquals(10_000, count)
                    val peakRss = maxOf(peak.get(), rssKiB())
                    runtime.runGC()
                    // The echo returns after GC has run on the same QuickJS worker.
                    assertEquals(text, sdk.phase0TextCall("echo", "text", text))
                    val postGcRss = rssKiB()

                    val chunkSizes = mutableListOf<Int>()
                    val unsubscribe = runtime.onFrame { frame ->
                        val chunk = decodeFrame(frame, RpcChannel.CORE) as? RpcMessage.Chunk
                        if (chunk != null) chunkSizes += chunk.values.size
                    }
                    try {
                        sdk.songs(401).collect {}
                    } finally {
                        unsubscribe()
                    }
                    assertEquals(listOf(200, 200, 1), chunkSizes)

                    assertEquals("native:$text", sdk.phase0TextCall("callHost", "text", text))
                    assertEquals(0L, sdk.cleanupCount())
                    val call = launch { sdk.phase0TextCall("slowCancellable", "label", text) }
                    assertEquals(text, entered.await())
                    call.cancelAndJoin()
                    assertTrue("The reverse Interrupt must cancel the native handler", exited.await())
                    while (sdk.cleanupCount() == 0L) delay(1)
                    assertEquals(1L, sdk.cleanupCount())

                    Log.i("AonsokuBench", String.format(
                        Locale.US,
                        "[ANDROID_BENCH] bundleKB=%.2f coldStartMs=%.2f idleRssMB=%.2f " +
                            "stream10kMs=%.2f peakRssMB=%.2f postGcRssMB=%.2f",
                        bundle.toByteArray(Charsets.UTF_8).size / 1024.0, coldStartMs, idleRss / 1024.0,
                        stream10kMs, peakRss / 1024.0, postGcRss / 1024.0,
                    ))
                }
            }
        }
    }

    @Test
    fun productionQueueAndLyricsRoundTripThroughJni(): Unit = runBlocking {
        withTimeout(15_000) {
            val filename = "aonsoku-core.bundle.js"
            QuickJSHost().use { runtime ->
                EffectRpcSdk(runtime).use { sdk ->
                    val secureRead = CompletableDeferred<String>()
                    sdk.host.registerUnary("Host.secureGet", HostSecureGetPayload.serializer(), String.serializer().nullable) {
                        secureRead.complete(it.key)
                        null
                    }
                    val httpRequest = CompletableDeferred<HostHttpRequest>()
                    sdk.host.registerUnary("Host.httpRequest", HostHttpRequest.serializer(), HostHttpResponse.serializer()) {
                        httpRequest.complete(it)
                        HostHttpResponse(body = """{"syncedLyrics":"[00:01.00]音楽 🎵"}""", headers = emptyMap(), status = 200)
                    }
                    sdk.host.registerUnary("HostLyrics.getChoice", HostLyricsGetChoicePayload.serializer(),
                        HostLyricsGetChoiceSuccess.serializer().nullable) { null }
                    sdk.host.registerUnary("HostLyrics.getStructured", HostLyricsGetStructuredPayload.serializer(),
                        ListSerializer(HostLyricsGetStructuredSuccessItem.serializer())) { emptyList() }
                    sdk.host.registerUnary("HostLyrics.getCachedText", HostLyricsGetCachedTextPayload.serializer(),
                        HostLyricsGetCachedTextSuccess.serializer().nullable) { null }
                    val saved = CompletableDeferred<HostLyricsSaveCachedTextPayload>()
                    sdk.host.registerUnary("HostLyrics.saveCachedText", HostLyricsSaveCachedTextPayload.serializer(),
                        RpcVoid.Serializer) {
                        saved.complete(it)
                        RpcVoid
                    }
                    runtime.evalModule(bundle(filename), filename)
                    val core = CoreRpcClient(sdk.client)
                    assertEquals(SessionState.SignedOut, core.session.getState())
                    assertEquals("session.state.v1", secureRead.await())

                    val song = QueueSong(
                        album = "Album", artist = "Artist", duration = 4.0, id = "jni-track",
                        streamUrl = "https://example.invalid/song", title = "音楽 🎵",
                    )
                    core.queue.setContextQueue(QueueSetContextQueuePayload(false, 0, songs = listOf(song)))
                    val queue = core.queue.getState()
                    assertEquals(listOf(song), queue.contextQueue.songs)
                    assertEquals(song.id, queue.currentSongId)

                    val lyrics = core.lyrics.load(LyricsLoadPayload(
                        settings = LyricsSettingsInput("", "", true, null, false, listOf(LyricsSettingsInputSourcePriorityItem.Lrclib)),
                        song = LyricsSongQuery(song.album, song.artist, song.duration, song.id, "track.flac", song.title),
                    ))
                    assertEquals(LyricsResult.Synced(false, listOf(
                        LyricsResultSyncedLinesItem(4_000, "", 1_000, "音楽 🎵", ""),
                    )), lyrics.result)
                    val request = httpRequest.await()
                    assertEquals("GET", request.method)
                    assertTrue(request.url.startsWith("https://lrclib.net/api/get?"))
                    assertEquals("[00:01.00]音楽 🎵", saved.await().text.value)
                    core.session.shutdown()
                    sdk.host.shutdown()
                }
            }
        }
    }

    private fun bundle(filename: String) = ApplicationProvider.getApplicationContext<Context>()
        .assets.open(filename).bufferedReader(Charsets.UTF_8).use { it.readText() }

    private suspend fun EffectRpcSdk.phase0TextCall(tag: String, field: String, value: String) =
        client.callUnary(tag, buildJsonObject { put(field, value) }, JsonObject.serializer(), String.serializer())

    private suspend fun EffectRpcSdk.cleanupCount() =
        client.callUnary("cleanupCount", RpcVoid, RpcVoid.Serializer, Long.serializer())

    private fun EffectRpcSdk.songs(count: Int) =
        client.callStream("streamSongs", buildJsonObject { put("count", count) }, JsonObject.serializer(), JsonObject.serializer())

    private fun millisecondsSince(started: Long) = (SystemClock.elapsedRealtimeNanos() - started) / 1_000_000.0

    private fun rssKiB(): Int = File("/proc/self/status").useLines { lines ->
        lines.first { it.startsWith("VmRSS:") }.removePrefix("VmRSS:").trim().removeSuffix("kB").trim().toInt()
    }
}
