package github.realtvop.aonsoku.plugins.core

import android.app.Application
import android.content.Context
import android.os.Build
import androidx.media3.common.util.UnstableApi
import github.realtvop.aonsoku.sdk.generated.HostDownloadEvent
import github.realtvop.aonsoku.sdk.generated.HostDownloadRequest
import github.realtvop.aonsoku.sdk.generated.HostDownloadToFileError
import github.realtvop.aonsoku.sdk.generated.HostDownloadToFileErrorException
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
import kotlinx.coroutines.CancellationException
import okhttp3.OkHttpClient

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
        val path = try {
            fileSystem?.downloadDestination(payload.destPath) ?: payload.destPath
        } catch (cancelled: CancellationException) {
            throw cancelled
        } catch (error: Exception) {
            throw HostDownloadToFileErrorException(HostDownloadToFileError.HostError(hostNetworkError(error)))
        }
        http.downloadToFile(payload.copy(destPath = path)) { events ->
            emit(events.map { event ->
                if (event is HostDownloadEvent.Completed) event.copy(path = payload.destPath) else event
            })
        }
    }

    override suspend fun wsConnect(payload: HostWebSocketRequest, emit: suspend (List<HostWebSocketEvent>) -> Unit) =
        sockets.wsConnect(payload, emit)
    override suspend fun wsSend(payload: HostWsSendPayload) = sockets.wsSend(payload)
    override suspend fun wsClose(payload: HostWsClosePayload) = sockets.wsClose(payload)

    override suspend fun secureGet(payload: HostSecureGetPayload) = secure.secureGet(payload)
    override suspend fun secureSet(payload: HostSecureSetPayload) = secure.secureSet(payload)
    override suspend fun secureDelete(payload: HostSecureDeletePayload) = secure.secureDelete(payload)

    override suspend fun sqlExecute(payload: SqlStatement) = sql.sqlExecute(payload)
    override suspend fun sqlQuery(payload: SqlStatement) = sql.sqlQuery(payload)
    override suspend fun sqlTransaction(payload: HostSqlTransactionPayload) = sql.sqlTransaction(payload)

    override fun close() {
        try {
            lifecycle?.close()
            systemMedia?.close()
            audioPlayer?.close()
        } finally {
            sql.close()
        }
    }

    companion object {
        private val network = OkHttpClient()

        @androidx.annotation.OptIn(UnstableApi::class)
        fun production(context: Context, audioBackend: CoreAudioPlayerBackend? = null): NativeCoreHost {
            val app = context.applicationContext
            val process = if (Build.VERSION.SDK_INT >= 28) Application.getProcessName()
            else File("/proc/self/cmdline").readText().substringBefore('\u0000')
            // SharedPreferences caches credentials within a process. Keep
            // production ownership in the app process so reopen sees the last write.
            check(process == app.applicationInfo.processName) { "Core runtime belongs to the app process" }
            val focus = CoreAudioFocus(app)
            return NativeCoreHost(
                HostHttpAdapter(network), HostWebSocketAdapter(network),
                HostSecureStorageAdapter(CoreKeystoreStorage(app)), HostSqlAdapter.production(app),
                File(app.noBackupFilesDir, "unified-core.runtime-lock"),
                fileSystem = HostFileSystemAdapter.production(app),
                audioPlayer = HostAudioPlayerAdapter(audioBackend ?: ExoCoreAudioPlayer(app, focus)),
                lifecycle = HostLifecycleAdapter.production(app as Application, focus),
                systemMedia = HostSystemMediaAdapter(AndroidCoreMediaSession(app)),
            )
        }
    }
}
