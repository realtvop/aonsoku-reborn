package github.realtvop.aonsoku.plugins.core

import android.content.Context
import github.realtvop.aonsoku.sdk.generated.HostDownloadEvent
import github.realtvop.aonsoku.sdk.generated.HostDownloadRequest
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
import okhttp3.OkHttpClient

internal class NativeCoreHost(
    private val http: HostHttpAdapter,
    private val sockets: HostWebSocketAdapter,
    private val secure: HostSecureStorageAdapter,
    private val sql: HostSqlAdapter,
) : HostService, Closeable {
    override suspend fun httpRequest(payload: HostHttpRequest) = http.httpRequest(payload)
    override suspend fun downloadToFile(payload: HostDownloadRequest, emit: suspend (List<HostDownloadEvent>) -> Unit) =
        http.downloadToFile(payload, emit)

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

    override fun close() = sql.close()

    companion object {
        private val network = OkHttpClient()

        fun production(context: Context): NativeCoreHost = NativeCoreHost(
            HostHttpAdapter(network), HostWebSocketAdapter(network),
            HostSecureStorageAdapter(CoreKeystoreStorage(context)), HostSqlAdapter.production(context),
        )
    }
}
