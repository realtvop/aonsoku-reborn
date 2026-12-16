package github.realtvop.aonsoku.plugins.core

import android.app.Application
import android.content.Context
import android.os.Build
import github.realtvop.aonsoku.plugins.audio.AudioCacheService
import androidx.media3.common.util.UnstableApi
import github.realtvop.aonsoku.sdk.generated.HostCancelDownloadError
import github.realtvop.aonsoku.sdk.generated.HostCancelDownloadErrorException
import github.realtvop.aonsoku.sdk.generated.HostCancelDownloadPayload
import github.realtvop.aonsoku.sdk.generated.HostDownloadEvent
import github.realtvop.aonsoku.sdk.generated.HostDownloadRequest
import github.realtvop.aonsoku.sdk.generated.HostDownloadToFileError
import github.realtvop.aonsoku.sdk.generated.HostDownloadToFileErrorException
import github.realtvop.aonsoku.sdk.generated.HostErrorKind
import github.realtvop.aonsoku.sdk.generated.HostHttpRequest
import github.realtvop.aonsoku.sdk.generated.HostSecureDeletePayload
import github.realtvop.aonsoku.sdk.generated.HostSecureGetPayload
import github.realtvop.aonsoku.sdk.generated.HostSecureSetPayload
import github.realtvop.aonsoku.sdk.generated.HostService
import github.realtvop.aonsoku.sdk.generated.HostSqlTransactionPayload
import github.realtvop.aonsoku.sdk.generated.HostWebSocketEvent
import github.realtvop.aonsoku.sdk.generated.HostWebSocketRequest
import github.realtvop.aonsoku.sdk.generated.HostWsClosePayload
import github.realtvop.aonsoku.sdk.generated.HostWsSendPayload
import github.realtvop.aonsoku.sdk.generated.SqlStatement
import java.io.Closeable
import java.io.File
import java.io.RandomAccessFile
import java.nio.channels.OverlappingFileLockException
import java.util.concurrent.atomic.AtomicBoolean
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.withContext
import okhttp3.OkHttpClient

/** Filesystem and process primitives supplied by the host environment. */
class CoreHostPlatform(val files: CoreFiles, val processName: () -> String) {
    companion object {
        internal val android = CoreHostPlatform(AndroidCoreFiles) {
            if (Build.VERSION.SDK_INT >= 28) Application.getProcessName()
            else File("/proc/self/cmdline").readText().substringBefore('\u0000')
        }
    }
}

internal class NativeCoreHost(
    private val http: HostHttpAdapter,
    private val sockets: HostWebSocketAdapter,
    private val secure: HostSecureStorageAdapter,
    private val sql: HostSqlAdapter,
    private val namespaceLock: File? = null,
    val fileSystem: HostFileSystemAdapter? = null,
    val audioPlayer: HostAudioPlayerAdapter? = null,
    val lifecycle: HostLifecycleAdapter? = null,
    val systemMedia: HostSystemMediaAdapter? = null,
) : HostService, Closeable {
    private val active = AtomicBoolean(false)

    // The file lock protects the production database and keystore namespace
    // across app processes; the instance guard also fences injected hosts.
    fun claimRuntime(): Closeable {
        check(active.compareAndSet(false, true)) { "Core runtime is already active" }
        val file = try {
            namespaceLock?.let { path ->
                RandomAccessFile(path, "rw").also {
                    try {
                        checkNotNull(it.channel.tryLock()) { "Core runtime is already active" }
                    } catch (error: Throwable) {
                        it.close()
                        if (error is OverlappingFileLockException) {
                            throw IllegalStateException("Core runtime is already active", error)
                        }
                        throw error
                    }
                }
            }
        } catch (error: Throwable) {
            active.set(false)
            throw error
        }
        return Closeable {
            try {
                sql.drain()
                secure.drain()
                fileSystem?.drain()
                file?.close()
            } finally {
                active.set(false)
            }
        }
    }

    override suspend fun httpRequest(payload: HostHttpRequest) = http.httpRequest(payload)
    override suspend fun downloadToFile(payload: HostDownloadRequest, emit: suspend (List<HostDownloadEvent>) -> Unit) {
        val fileSystem = fileSystem
            ?: throw HostDownloadToFileErrorException(HostDownloadToFileError.HostError(HostErrorKind.Other))
        http.downloadToFile(payload, fileSystem, emit)
    }

    override suspend fun cancelDownload(payload: HostCancelDownloadPayload) {
        val fileSystem = fileSystem
            ?: throw HostCancelDownloadErrorException(HostCancelDownloadError.HostError(HostErrorKind.Other))
        http.cancelDownload(payload, fileSystem)
    }

    override suspend fun wsConnect(payload: HostWebSocketRequest, emit: suspend (List<HostWebSocketEvent>) -> Unit) =
        sockets.wsConnect(payload, emit)
    override suspend fun wsSend(payload: HostWsSendPayload) = sockets.wsSend(payload)
    override suspend fun wsClose(payload: HostWsClosePayload) = sockets.wsClose(payload)

    override suspend fun secureGet(payload: HostSecureGetPayload) = secure.secureGet(payload)
    suspend fun readSessionRecord() = secure.readSessionRecord(CoreRuntimeBridge.SESSION_KEY)
    override suspend fun secureSet(payload: HostSecureSetPayload) = secure.secureSet(payload)
    override suspend fun secureDelete(payload: HostSecureDeletePayload) = secure.secureDelete(payload)

    suspend fun stageLegacyLibrary(path: String) = sql.stageLegacyLibrary(path)

    override suspend fun sqlExecute(payload: SqlStatement) = sql.sqlExecute(payload)
    override suspend fun sqlQuery(payload: SqlStatement) = sql.sqlQuery(payload)
    override suspend fun sqlTransaction(payload: HostSqlTransactionPayload) = sql.sqlTransaction(payload)

    suspend fun shutdown() {
        try {
            withContext(Dispatchers.Main.immediate) { closePlatformAdapters() }
        } finally {
            withContext(Dispatchers.IO) { closeStorage() }
        }
    }

    override fun close() {
        http.cancelDownloads()
        try {
            closePlatformAdapters()
        } finally {
            closeStorage()
        }
    }

    private fun closePlatformAdapters() {
        lifecycle?.close()
        try {
            systemMedia?.close()
        } finally {
            audioPlayer?.close()
        }
    }

    private fun closeStorage() {
        try {
            fileSystem?.close()
        } finally {
            sql.close()
        }
    }

    companion object {
        private val network = OkHttpClient()

        @androidx.annotation.OptIn(UnstableApi::class)
        fun create(context: Context, audioBackend: CoreAudioPlayerBackend?, platform: CoreHostPlatform): NativeCoreHost {
            val app = context.applicationContext
            // SharedPreferences caches credentials within a process. Keep
            // runtime ownership in the app process so reopen sees the last write.
            check(platform.processName() == app.applicationInfo.processName) { "Core runtime belongs to the app process" }
            val focus = CoreAudioFocus(app)
            val media = AndroidCoreSystemMedia()
            return NativeCoreHost(
                HostHttpAdapter(network) { url, headers -> StreamCache.openKept(app, url, headers) },
                HostWebSocketAdapter(network),
                HostSecureStorageAdapter(CoreKeystoreStorage(app)), HostSqlAdapter.production(app),
                File(app.noBackupFilesDir, "unified-core.runtime-lock"),
                fileSystem = HostFileSystemAdapter.forContext(app, platform.files),
                audioPlayer = HostAudioPlayerAdapter(audioBackend ?: ExoCoreAudioPlayer(
                    app, focus, AudioCacheService.getInstance(app), media::setLocalPlayIntent,
                )),
                lifecycle = HostLifecycleAdapter.production(app as Application, focus),
                systemMedia = HostSystemMediaAdapter(media),
            )
        }
    }
}
