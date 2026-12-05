import AonsokuCoreGenerated
import Foundation
import GRDB

public struct NativeCoreHost: CoreRuntimeBridge.HostServices {
    private let http: HostHttpAdapter
    private let sockets: HostWebSocketAdapter
    private let secure: HostSecureStorageAdapter
    private let sql: HostSqlAdapter
    private let lyrics: any HostLyricsService

    public init(
        writer: any DatabaseWriter, secureStorage: any CoreSecureStorage,
        lyrics: any HostLyricsService, network: NetworkService = .shared
    ) {
        http = HostHttpAdapter(network: network)
        sockets = HostWebSocketAdapter()
        secure = HostSecureStorageAdapter(storage: secureStorage)
        sql = HostSqlAdapter(writer: writer)
        self.lyrics = lyrics
    }

    // The screens still use native library storage. The opt-in core runtime
    // owns a different database and its own account record.
    public static func production(lyrics: any HostLyricsService) throws -> NativeCoreHost {
        let directory = StorageLayout.current.databaseDirectory
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        let path = directory.appendingPathComponent("unified-core.sqlite").path
        return try NativeCoreHost(writer: DatabasePool(path: path), secureStorage: CoreKeychainStorage(), lyrics: lyrics)
    }

    public func httpRequest(_ payload: HostHttpRequest) async throws -> HostHttpResponse { try await http.httpRequest(payload) }
    public func downloadToFile(
        _ payload: HostDownloadRequest, emit: @escaping @Sendable ([HostDownloadEvent]) async throws -> Void
    ) async throws { try await http.downloadToFile(payload, emit: emit) }

    public func wsConnect(
        _ payload: HostWebSocketRequest, emit: @escaping @Sendable ([HostWebSocketEvent]) async throws -> Void
    ) async throws { try await sockets.wsConnect(payload, emit: emit) }
    public func wsSend(_ payload: HostWsSendPayload) async throws { try await sockets.wsSend(payload) }
    public func wsClose(_ payload: HostWsClosePayload) async throws { try await sockets.wsClose(payload) }

    public func secureGet(_ payload: HostSecureGetPayload) async throws -> String? { try await secure.secureGet(payload) }
    public func secureSet(_ payload: HostSecureSetPayload) async throws { try await secure.secureSet(payload) }
    public func secureDelete(_ payload: HostSecureDeletePayload) async throws { try await secure.secureDelete(payload) }

    public func sqlExecute(_ payload: SqlStatement) async throws -> SqlExecuteResult { try await sql.sqlExecute(payload) }
    public func sqlQuery(_ payload: SqlStatement) async throws -> SqlQueryResult { try await sql.sqlQuery(payload) }
    public func sqlTransaction(_ payload: HostSqlTransactionPayload) async throws -> [SqlExecuteResult] {
        try await sql.sqlTransaction(payload)
    }

    public func getCachedText(_ payload: HostLyricsGetCachedTextPayload) async throws -> HostLyricsGetCachedTextSuccess? {
        try await lyrics.getCachedText(payload)
    }
    public func saveCachedText(_ payload: HostLyricsSaveCachedTextPayload) async throws { try await lyrics.saveCachedText(payload) }
    public func getChoice(_ payload: HostLyricsGetChoicePayload) async throws -> HostLyricsGetChoiceSuccess? {
        try await lyrics.getChoice(payload)
    }
    public func saveChoice(_ payload: HostLyricsSaveChoicePayload) async throws { try await lyrics.saveChoice(payload) }
    public func getStructured(_ payload: HostLyricsGetStructuredPayload) async throws -> [HostLyricsGetStructuredSuccessItem] {
        try await lyrics.getStructured(payload)
    }
    public func saveStructured(_ payload: HostLyricsSaveStructuredPayload) async throws { try await lyrics.saveStructured(payload) }
    public func clearSongData(_ payload: HostLyricsClearSongDataPayload) async throws { try await lyrics.clearSongData(payload) }
}
