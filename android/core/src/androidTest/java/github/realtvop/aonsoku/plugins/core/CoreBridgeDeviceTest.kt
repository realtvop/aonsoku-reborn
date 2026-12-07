package github.realtvop.aonsoku.plugins.core

import android.content.Context
import android.system.Os
import android.system.OsConstants
import androidx.test.core.app.ApplicationProvider
import androidx.test.ext.junit.runners.AndroidJUnit4
import github.realtvop.aonsoku.sdk.generated.DownloadPriority
import github.realtvop.aonsoku.sdk.generated.DownloadStatus
import github.realtvop.aonsoku.sdk.generated.HostFilePath
import github.realtvop.aonsoku.sdk.generated.HostFileSystemExistsErrorException
import github.realtvop.aonsoku.sdk.generated.HostFileTransferRequest
import github.realtvop.aonsoku.sdk.generated.HostLyricsClearSongDataPayload
import github.realtvop.aonsoku.sdk.generated.HostLyricsGetCachedTextPayload
import github.realtvop.aonsoku.sdk.generated.HostLyricsGetChoicePayload
import github.realtvop.aonsoku.sdk.generated.HostLyricsGetStructuredPayload
import github.realtvop.aonsoku.sdk.generated.HostLyricsGetStructuredSuccessItem
import github.realtvop.aonsoku.sdk.generated.HostLyricsSaveCachedTextPayload
import github.realtvop.aonsoku.sdk.generated.HostLyricsSaveChoicePayload
import github.realtvop.aonsoku.sdk.generated.HostLyricsSaveStructuredPayload
import github.realtvop.aonsoku.sdk.generated.HostLyricsService
import github.realtvop.aonsoku.sdk.generated.HostSecureDeletePayload
import github.realtvop.aonsoku.sdk.generated.HostSecureGetPayload
import github.realtvop.aonsoku.sdk.generated.HostSecureSetPayload
import github.realtvop.aonsoku.sdk.generated.HostSqlExecuteErrorException
import github.realtvop.aonsoku.sdk.generated.HostSqlTransactionErrorException
import github.realtvop.aonsoku.sdk.generated.HostSqlTransactionPayload
import github.realtvop.aonsoku.sdk.generated.OfflineCancelPayload
import github.realtvop.aonsoku.sdk.generated.OfflineEnqueueRequest
import github.realtvop.aonsoku.sdk.generated.OfflineErrorKind
import github.realtvop.aonsoku.sdk.generated.OfflineGetCachedSongPayload
import github.realtvop.aonsoku.sdk.generated.PlaybackPlayPayload
import github.realtvop.aonsoku.sdk.generated.PlaybackSourceMode
import github.realtvop.aonsoku.sdk.generated.PlaybackStateStatus
import github.realtvop.aonsoku.sdk.generated.QueueSetContextQueuePayload
import github.realtvop.aonsoku.sdk.generated.QueueSong
import github.realtvop.aonsoku.sdk.generated.SessionState
import github.realtvop.aonsoku.sdk.generated.SignInInput
import github.realtvop.aonsoku.sdk.generated.SongQuery
import github.realtvop.aonsoku.sdk.generated.SqlStatement
import github.realtvop.aonsoku.sdk.generated.SqlValue
import java.io.File
import java.net.InetAddress
import java.nio.ByteBuffer
import java.nio.ByteOrder
import java.security.KeyStore
import java.util.concurrent.TimeUnit
import kotlinx.coroutines.delay
import kotlinx.coroutines.flow.first
import kotlinx.coroutines.runBlocking
import kotlinx.coroutines.withTimeout
import okhttp3.mockwebserver.Dispatcher
import okhttp3.mockwebserver.MockResponse
import okhttp3.mockwebserver.MockWebServer
import okhttp3.mockwebserver.RecordedRequest
import okio.Buffer
import org.junit.Assert.assertArrayEquals
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertNotNull
import org.junit.Assert.assertNull
import org.junit.Assert.assertTrue
import org.junit.Test
import org.junit.runner.RunWith

@RunWith(AndroidJUnit4::class)
class CoreBridgeDeviceTest {
    @Test
    fun sqliteBindingsUpsertAndRollbackOnAndroid(): Unit = runBlocking {
        withTimeout(15_000) {
            withCleanSandbox { context ->
                HostSqlAdapter.production(context).use { sql ->
                    sql.sqlExecute(statement("CREATE TABLE device_probe (id INTEGER PRIMARY KEY, title TEXT NOT NULL)"))
                    val ids = listOf(Long.MIN_VALUE, Long.MAX_VALUE).map { SqlValue.Int(it.toString()) }
                    val original = SqlValue.Text("原曲 🎵")
                    for (id in ids) {
                        val insert = statement("INSERT OR IGNORE INTO device_probe VALUES (?, ?)", id, original)
                        val created = sql.sqlExecute(insert)
                        assertEquals(1L, created.rowsAffected)
                        assertEquals(id.value, created.lastInsertRowId)
                        val ignored = sql.sqlExecute(insert)
                        assertEquals(0L, ignored.rowsAffected)
                        assertNull(ignored.lastInsertRowId)
                    }

                    val updated = SqlValue.Text("Updated")
                    val update = statement("UPDATE device_probe SET title = ? WHERE id = ?", updated, ids.first())
                    assertEquals(1L, sql.sqlExecute(update).rowsAffected)
                    expectFailure<HostSqlTransactionErrorException> {
                        sql.sqlTransaction(HostSqlTransactionPayload(listOf(
                            statement("UPDATE device_probe SET title = ?", SqlValue.Text("Rolled back")),
                            statement("INSERT INTO device_probe VALUES (?, ?)", ids.last(), original),
                        )))
                    }
                    expectFailure<HostSqlExecuteErrorException> {
                        sql.sqlExecute(statement("INSERT INTO device_probe VALUES (?, ?)",
                            SqlValue.Int("9223372036854775808"), original))
                    }
                    assertEquals(
                        listOf(listOf(ids.first(), updated), listOf(ids.last(), original)),
                        sql.sqlQuery(statement("SELECT id, title FROM device_probe ORDER BY id")).rows,
                    )
                }
            }
        }
    }

    @Test
    fun keystoreAndDescriptorRelativeFilesystemOnAndroid(): Unit = runBlocking {
        withTimeout(15_000) {
            withCleanSandbox { context ->
                val secure = HostSecureStorageAdapter(CoreKeystoreStorage(context))
                val key = "device-test"
                val get = HostSecureGetPayload(key)
                val value = "音楽 🎵"
                assertNull(secure.secureGet(get))
                secure.secureSet(HostSecureSetPayload(key, value))
                assertTrue(androidKeyStore().isKeyEntry(keystoreAlias))
                assertEquals(value, HostSecureStorageAdapter(CoreKeystoreStorage(context)).secureGet(get))
                secure.secureDelete(HostSecureDeletePayload(key))
                assertNull(secure.secureGet(get))

                HostFileSystemAdapter.forContext(context, AndroidCoreFiles).use { fs ->
                    val paths = fs.storagePaths()
                    val source = File(paths.tempDir, "track.wav").apply { writeText(value) }
                    val dest = File(paths.downloadsDir, "track.wav")
                    fs.atomicMove(HostFileTransferRequest(fromPath = source.path, toPath = dest.path))
                    assertFalse(fs.exists(HostFilePath(source.path)))
                    assertEquals(value, dest.readText())
                    assertEquals(dest.length().toString(), fs.stat(HostFilePath(dest.path)).sizeBytes)
                    assertTrue(fs.freeBytes(HostFilePath(paths.downloadsDir)).toLong() > 0)

                    val outside = File(context.cacheDir, "aonsoku-device-test-outside").apply { mkdir() }
                    val secret = File(outside, "track.wav").apply { writeText("outside") }
                    val leafLink = File(paths.downloadsDir, "leaf")
                    val dirLink = File(paths.downloadsDir, "directory")
                    try {
                        Os.symlink(secret.path, leafLink.path)
                        Os.symlink(outside.path, dirLink.path)
                        assertTrue(OsConstants.S_ISLNK(Os.lstat(leafLink.path).st_mode))
                        for (path in listOf(leafLink.path, "${dirLink.path}/track.wav", "${paths.downloadsDir}/../downloads/track.wav")) {
                            expectFailure<HostFileSystemExistsErrorException> { fs.exists(HostFilePath(path)) }
                        }
                        assertEquals("outside", secret.readText())
                    } finally {
                        leafLink.delete()
                        dirLink.delete()
                        outside.deleteRecursively()
                    }
                }
            }
        }
    }

    @Test
    fun productionBridgeMigratesDownloadsCancelsPlaysAndShutsDown(): Unit = runBlocking {
        withTimeout(45_000) {
            withCleanSandbox { context ->
                val wav = silentWav()
                MockWebServer().use { server ->
                    server.dispatcher = object : Dispatcher() {
                        override fun dispatch(request: RecordedRequest): MockResponse {
                            val url = checkNotNull(request.requestUrl)
                            return when (url.encodedPath) {
                                "/rest/ping.view", "/rest/scrobble.view" -> MockResponse().setBody(subsonicOk)
                                "/rest/stream.view" -> when (url.queryParameter("id")) {
                                    "wav" -> MockResponse().setHeader("Content-Type", "audio/wav")
                                        .setBody(Buffer().write(wav))
                                    // A mislabeled HTTP 200 exercises media prefix validation.
                                    "xml" -> MockResponse().setHeader("Content-Type", "audio/wav")
                                        .setBody("""<?xml version="1.0"?><subsonic-response status="failed"/>""")
                                    "slow" -> MockResponse().setHeader("Content-Type", "audio/wav")
                                        .setBody(Buffer().write(wav)).throttleBody(8_192, 2, TimeUnit.SECONDS)
                                    else -> MockResponse().setResponseCode(404)
                                }
                                else -> MockResponse().setResponseCode(404)
                            }
                        }
                    }
                    server.start(InetAddress.getByName("127.0.0.1"), 0)
                    val baseUrl = server.url("/").toString().trimEnd('/')
                    val bridge = CoreRuntimeBridge.fromContext(context, UnusedLyrics)
                    val core = bridge.client
                    try {
                        assertEquals(SessionState.SignedOut, core.session.getState())
                        val signedIn = core.session.signIn(SignInInput(
                            password = "device-fixture", primaryServerUrl = baseUrl, username = "device-listener",
                        )) as SessionState.SignedIn
                        assertEquals("device-listener", signedIn.session.account.username)

                        // Query through QuickJS first so the CoreSqlClient commits its migration.
                        assertEquals(emptyList<Any>(), core.library.querySongs(SongQuery()))
                        HostSqlAdapter.production(context).use { sql ->
                            sql.sqlExecute(statement("INSERT INTO songs(id, title, duration) VALUES (?, ?, ?)",
                                SqlValue.Text("wav"), SqlValue.Text("Device track"), SqlValue.Int("5")))
                        }
                        val songs = core.library.querySongs(SongQuery(search = "Device track"))
                        assertEquals("wav", songs.single().id)
                        assertEquals(5L, songs.single().duration)

                        core.offline.enqueue(download("wav"))
                        val complete = core.offline.watchState().first { snapshot ->
                            snapshot.downloads.any { it.songId == "wav" && it.status in terminalStatuses }
                        }.downloads.single { it.songId == "wav" }
                        assertEquals("Download error: ${complete.errorKind}", DownloadStatus.Completed, complete.status)
                        val cached = checkNotNull(core.offline.getCachedSong(OfflineGetCachedSongPayload("wav")))
                        assertEquals(wav.size.toString(), cached.sizeBytes)
                        assertArrayEquals(wav, File(cached.localPath).readBytes())

                        core.offline.enqueue(download("xml"))
                        val rejected = core.offline.watchState().first { snapshot ->
                            snapshot.downloads.any { it.songId == "xml" && it.status in terminalStatuses }
                        }.downloads.single { it.songId == "xml" }
                        assertEquals(DownloadStatus.Failed, rejected.status)
                        assertEquals(OfflineErrorKind.Network, rejected.errorKind)
                        assertNull(core.offline.getCachedSong(OfflineGetCachedSongPayload("xml")))

                        HostFileSystemAdapter.forContext(context, AndroidCoreFiles).use { fs ->
                            val staging = File(fs.storagePaths().tempDir)
                            core.offline.enqueue(download("slow"))
                            withTimeout(10_000) {
                                while (staging.listFiles().orEmpty().none { it.name.startsWith(".") && it.length() > 0 }) {
                                    delay(20)
                                }
                            }
                            // Offline.cancel waits on Host.cancelDownload before returning.
                            core.offline.cancel(OfflineCancelPayload("slow"))
                            assertEquals(DownloadStatus.Cancelled,
                                core.offline.getState().downloads.single { it.songId == "slow" }.status)
                            assertNull(core.offline.getCachedSong(OfflineGetCachedSongPayload("slow")))
                            assertEquals(emptyList<String>(), staging.list()?.toList())
                        }

                        val song = QueueSong(
                            album = "Device album", artist = "Device artist", duration = 5.0, id = "wav",
                            streamUrl = "$baseUrl/unused", title = "Device track",
                        )
                        core.queue.setContextQueue(QueueSetContextQueuePayload(false, 0, songs = listOf(song)))
                        core.playback.play(PlaybackPlayPayload(songId = song.id))
                        val playing = withTimeout(10_000) {
                            core.playback.watchState().first { it.status == PlaybackStateStatus.Playing }
                        }
                        assertEquals(PlaybackSourceMode.LocalFile, playing.sourceMode)
                        assertEquals(song.id, playing.currentSong?.id)
                        core.playback.pause()
                        assertEquals(PlaybackStateStatus.Paused, core.playback.getState().status)
                    } finally {
                        bridge.shutdown()
                    }
                    bridge.shutdown()
                    // Reopening checks that shutdown finished releasing its lease and preserved the session.
                    val reopened = CoreRuntimeBridge.fromContext(context, UnusedLyrics)
                    try {
                        assertTrue(reopened.client.session.getState() is SessionState.SignedIn)
                        assertNotNull(reopened.client.offline.getCachedSong(OfflineGetCachedSongPayload("wav")))
                    } finally {
                        reopened.shutdown()
                    }
                }
            }
        }
    }

    private suspend fun withCleanSandbox(test: suspend (Context) -> Unit) {
        val context = ApplicationProvider.getApplicationContext<Context>()
        check(context.packageName == "github.realtvop.aonsoku.plugins.test") {
            "Expected a standalone library test APK, got ${context.packageName}"
        }
        clean(context)
        try {
            test(context)
        } finally {
            clean(context)
        }
    }

    private fun clean(context: Context) {
        context.deleteDatabase("unified-core.sqlite")
        context.deleteSharedPreferences(keystoreAlias)
        androidKeyStore().deleteEntry(keystoreAlias)
        listOf(context.noBackupFilesDir, context.cacheDir).forEach { root ->
            check(File(root, "unified-core").deleteRecursively())
        }
        File(context.noBackupFilesDir, "unified-core.runtime-lock").delete()
    }

    private fun androidKeyStore() = KeyStore.getInstance("AndroidKeyStore").apply { load(null) }

    private fun statement(sql: String, vararg params: SqlValue) = SqlStatement(params.toList(), sql)

    private fun download(id: String) = OfflineEnqueueRequest(
        format = "wav", maxBitRate = null, mimeType = "audio/wav", priority = DownloadPriority.Explicit, songId = id,
    )

    private fun silentWav(): ByteArray {
        val sampleRate = 8_000
        val audioBytes = sampleRate * 2 * 5
        return ByteBuffer.allocate(44 + audioBytes).order(ByteOrder.LITTLE_ENDIAN)
            .put("RIFF".toByteArray()).putInt(36 + audioBytes).put("WAVEfmt ".toByteArray())
            .putInt(16).putShort(1).putShort(1).putInt(sampleRate).putInt(sampleRate * 2)
            .putShort(2).putShort(16).put("data".toByteArray()).putInt(audioBytes).array()
    }

    private inline fun <reified T : Throwable> expectFailure(operation: () -> Unit) {
        val failure = runCatching(operation).exceptionOrNull()
        assertEquals(T::class.java, failure?.javaClass)
    }

    private object UnusedLyrics : HostLyricsService {
        override suspend fun clearSongData(payload: HostLyricsClearSongDataPayload) = unexpected()
        override suspend fun getCachedText(payload: HostLyricsGetCachedTextPayload) = unexpected()
        override suspend fun getChoice(payload: HostLyricsGetChoicePayload) = unexpected()
        override suspend fun getStructured(payload: HostLyricsGetStructuredPayload): List<HostLyricsGetStructuredSuccessItem> = unexpected()
        override suspend fun saveCachedText(payload: HostLyricsSaveCachedTextPayload) = unexpected()
        override suspend fun saveChoice(payload: HostLyricsSaveChoicePayload) = unexpected()
        override suspend fun saveStructured(payload: HostLyricsSaveStructuredPayload) = unexpected()

        private fun unexpected(): Nothing = error("Unexpected lyrics storage call")
    }

    private companion object {
        const val keystoreAlias = "aonsoku_unified_core"
        val terminalStatuses = setOf(DownloadStatus.Completed, DownloadStatus.Failed, DownloadStatus.Cancelled)
        const val subsonicOk =
            """{"subsonic-response":{"status":"ok","version":"1.16.1","type":"navidrome","openSubsonic":true}}"""
    }
}
