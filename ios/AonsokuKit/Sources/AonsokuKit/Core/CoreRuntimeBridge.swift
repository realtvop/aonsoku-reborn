import AonsokuCoreGenerated
import EffectRpcSDK
import Foundation
import QuickJSHost

public enum CoreRuntimeBridgeError: Error {
    case runtimeAlreadyActive
}

/// Owns a QuickJS runtime and both directions of its RPC connection.
/// Keep the bridge alive for the lifetime of requests issued through its client.
public final class CoreRuntimeBridge: @unchecked Sendable {
    public typealias HostServices = HostService & HostLyricsService

    public let client: CoreRpcClient
    let sessionStorage: any CoreSecureStorage
    private let sql: HostSqlAdapter?
    private let hostServer: HostRpcServer
    private let engine: QuickJSHost
    private let teardown: (@Sendable () async -> Void)?
    private let shutdownLock = NSLock()
    private var shutdownTask: Task<Void, Error>?

    public convenience init(
        lyrics: any HostLyricsService, audioBackend: (any CoreAudioPlayerBackend)? = nil
    ) throws {
        try self.init(host: NativeCoreHost.production(lyrics: lyrics, audioBackend: audioBackend))
    }

    public init(host: (any HostServices)? = nil) throws {
        let host: any HostServices = if let native = host as? NativeCoreHost {
            try native.claimingRuntime()
        } else {
            host ?? UnconfiguredCoreHost()
        }
        let url = AonsokuCoreBundle.url
        let source = try String(contentsOf: url, encoding: .utf8)
        let engine = try QuickJSHost()
        let server = HostRpcServer(transport: engine)
        let ports = UnconfiguredPhase3Ports()
        let native = host as? NativeCoreHost
        HostRpcDispatcher.register(
            on: server, host: host,
            hostAudioPlayer: native?.audioPlayer ?? ports, hostFileSystem: native?.fileSystemService ?? ports,
            hostLifecycle: native?.lifecycle ?? ports, hostLyrics: host, hostSystemMedia: native?.systemMedia ?? ports,
            hostUpload: native?.upload
        )
        let client = CoreRpcClient(client: EffectRpcClient(transport: engine))
        try engine.evalModule(source, filename: url.lastPathComponent)
        sessionStorage = native?.sessionStorage ?? RpcCoreSessionStorage(host: host)
        sql = native?.sql
        self.engine = engine
        self.hostServer = server
        self.client = client
        self.teardown = native?.makeTeardown()
        NativeLogger.shared.info("Runtime started", source: "CoreBridge")
    }

    func stageLegacyLibrary(at path: String) async throws {
        try await sql?.stageLegacyLibrary(at: path)
    }

    func librarySyncDate() async throws -> Date? {
        // Initialize the library schema through the account-scoped RPC first.
        _ = try await client.library.queryAlbums(.init(limit: 0))
        let result = try await sql?.sqlQuery(.init(
            params: [.text(value: "full-sync")],
            sql: "SELECT lastSyncedAt FROM sync_state WHERE key = ?"
        ))
        guard case .int(let value) = result?.rows.first?.first,
              let milliseconds = Double(value) else { return nil }
        return Date(timeIntervalSince1970: milliseconds / 1_000)
    }

    /// Finishes the account scope while reverse RPCs are available, then releases the runtime.
    public func shutdown() async throws {
        let task = shutdownLock.withLock {
            if let shutdownTask { return shutdownTask }
            let task = Task { [client, hostServer, engine, teardown] in
                NativeLogger.shared.info("Runtime shutting down", source: "CoreBridge")
                let outcome: Result<Void, Error>
                do {
                    try await client.session.shutdown()
                    outcome = .success(())
                } catch {
                    outcome = .failure(error)
                }
                await hostServer.shutdown()
                await teardown?()
                await engine.shutdown()
                NativeLogger.shared.info("Runtime stopped", source: "CoreBridge")
                try outcome.get()
            }
            shutdownTask = task
            return task
        }
        try await task.value
    }

    deinit {
        guard shutdownLock.withLock({ shutdownTask == nil }) else { return }
        engine.invalidate()
        Task { [hostServer, engine, teardown] in
            await hostServer.shutdown()
            await teardown?()
            await engine.shutdown()
        }
    }
}

private struct RpcCoreSessionStorage: CoreSecureStorage {
    let host: any HostService

    func get(_ key: String) async throws -> String? { try await host.secureGet(.init(key: key)) }
    func set(_ value: String, for key: String) async throws {
        try await host.secureSet(.init(key: key, value: value))
    }
    func delete(_ key: String) async throws { try await host.secureDelete(.init(key: key)) }
}

/// The opt-in bridge can run pure queue and lyrics parsing without platform ports.
private struct UnconfiguredCoreHost: CoreRuntimeBridge.HostServices {
    func cancelDownload(_ payload: HostCancelDownloadPayload) async throws { throw HostCancelDownloadError.hostError(kind: .other) }
    func downloadToFile(_ payload: HostDownloadRequest, emit: @escaping @Sendable ([HostDownloadEvent]) async throws -> Void) async throws { throw HostDownloadToFileError.hostError(kind: .other) }
    func secureDelete(_ payload: HostSecureDeletePayload) async throws { throw HostSecureDeleteError.hostError(kind: .other) }
    func secureGet(_ payload: HostSecureGetPayload) async throws -> String? { nil }
    func secureSet(_ payload: HostSecureSetPayload) async throws { throw HostSecureSetError.hostError(kind: .other) }
    func sqlExecute(_ payload: SqlStatement) async throws -> SqlExecuteResult { throw HostSqlExecuteError.hostError(kind: .other) }
    func sqlQuery(_ payload: SqlStatement) async throws -> SqlQueryResult { throw HostSqlQueryError.hostError(kind: .other) }
    func sqlTransaction(_ payload: HostSqlTransactionPayload) async throws -> [SqlExecuteResult] { throw HostSqlTransactionError.hostError(kind: .other) }
    func wsClose(_ payload: HostWsClosePayload) async throws { throw HostWsCloseError.hostError(kind: .other) }
    func wsConnect(_ payload: HostWebSocketRequest, emit: @escaping @Sendable ([HostWebSocketEvent]) async throws -> Void) async throws { throw HostWsConnectError.hostError(kind: .other) }
    func wsSend(_ payload: HostWsSendPayload) async throws { throw HostWsSendError.hostError(kind: .other) }

    func httpRequest(_ payload: HostHttpRequest) async throws -> HostHttpResponse {
        throw HostHttpRequestError.hostError(kind: .other)
    }

    func getCachedText(_ payload: HostLyricsGetCachedTextPayload) async throws -> HostLyricsGetCachedTextSuccess? { nil }
    func getChoice(_ payload: HostLyricsGetChoicePayload) async throws -> HostLyricsGetChoiceSuccess? { nil }
    func getStructured(_ payload: HostLyricsGetStructuredPayload) async throws -> [HostLyricsGetStructuredSuccessItem] { [] }

    func clearSongData(_ payload: HostLyricsClearSongDataPayload) async throws {
        throw HostLyricsClearSongDataError.lyricsError(message: "Core lyrics storage is not configured")
    }

    func saveCachedText(_ payload: HostLyricsSaveCachedTextPayload) async throws {
        throw HostLyricsSaveCachedTextError.lyricsError(message: "Core lyrics storage is not configured")
    }

    func saveChoice(_ payload: HostLyricsSaveChoicePayload) async throws {
        throw HostLyricsSaveChoiceError.lyricsError(message: "Core lyrics storage is not configured")
    }

    func saveStructured(_ payload: HostLyricsSaveStructuredPayload) async throws {
        throw HostLyricsSaveStructuredError.lyricsError(message: "Core lyrics storage is not configured")
    }
}
