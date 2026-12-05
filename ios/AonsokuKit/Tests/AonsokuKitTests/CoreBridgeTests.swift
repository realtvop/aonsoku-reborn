import AonsokuCoreGenerated
@testable import AonsokuKit
import Foundation
import GRDB
import XCTest

final class CoreBridgeTests: XCTestCase {
    func testBundledSessionAndLibraryUseNativePorts() async throws {
        let writer = try DatabaseQueue()
        let storage = TestCoreSecureStorage()
        let network = NetworkService(transport: { request, profile in
            XCTAssertEqual(profile, .core)
            XCTAssertEqual(request.httpMethod, "GET")
            XCTAssertEqual(request.value(forHTTPHeaderField: "Accept"), "application/json")
            XCTAssertEqual(request.timeoutInterval, 30)
            let url = try XCTUnwrap(request.url)
            XCTAssertEqual(url.host, "music.example.test")
            XCTAssertEqual(url.path, "/rest/ping.view")
            let params = URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems
            XCTAssertEqual(params?.first { $0.name == "u" }?.value, "alice")
            XCTAssertNotNil(params?.first { $0.name == "t" })
            return (
                Data(#"{"subsonic-response":{"status":"ok","version":"1.16.1","type":"navidrome","openSubsonic":true}}"#.utf8),
                try XCTUnwrap(HTTPURLResponse(url: url, statusCode: 200, httpVersion: nil, headerFields: nil))
            )
        })
        let host = NativeCoreHost(writer: writer, secureStorage: storage, lyrics: TestCoreHost(), network: network)
        let bridge = try CoreRuntimeBridge(host: host)
        defer { withExtendedLifetime(bridge) {} }

        let signedOut = try await bridge.client.session.getState()
        XCTAssertEqual(signedOut, .signedOut)
        let signedIn = try await bridge.client.session.signIn(.init(
            password: "test-password", primaryServerUrl: "https://music.example.test", username: "alice"
        ))
        guard case .signedIn(let session) = signedIn else { return XCTFail("Expected a signed-in account") }
        XCTAssertEqual(session.account.username, "alice")
        XCTAssertEqual(session.server.serverType, "navidrome")

        let saved = try await host.secureGet(.init(key: "session.state.v1"))
        XCTAssertNotNil(saved)
        XCTAssertThrowsError(try CoreRuntimeBridge(host: host)) { error in
            guard case CoreRuntimeBridgeError.runtimeAlreadyActive = error else {
                return XCTFail("Expected a duplicate runtime error")
            }
        }
        let isolated = try CoreRuntimeBridge(host: NativeCoreHost(
            writer: DatabaseQueue(), secureStorage: TestCoreSecureStorage(), lyrics: TestCoreHost()
        ))
        let isolatedState = try await isolated.client.session.getState()
        XCTAssertEqual(isolatedState, .signedOut)

        let initial = try await bridge.client.library.querySongs(.init())
        XCTAssertEqual(initial, [])
        _ = try await host.sqlExecute(.init(
            params: [.text(value: "track"), .text(value: "Stars 🌟"), .int(value: "42")],
            sql: "INSERT INTO songs(id, title, duration) VALUES (?, ?, ?)"
        ))
        let songs = try await bridge.client.library.querySongs(.init(search: "Stars"))
        XCTAssertEqual(songs.map(\.id), ["track"])
        XCTAssertEqual(songs.map(\.duration), [42])
        _ = try await bridge.client.library.getHome(.init(offline: true))
        let snapshot = try await host.sqlQuery(.init(
            params: [.text(value: "home.snapshot.v1")], sql: "SELECT username FROM kv_snapshots WHERE key = ?"
        ))
        XCTAssertEqual(snapshot.rows, [[.text(value: "alice")]])
        try await bridge.client.session.signOut()
        let afterSignOut = try await bridge.client.session.getState()
        XCTAssertEqual(afterSignOut, .signedOut)
    }

    func testSqlBindingsAndTransactionRollback() async throws {
        let adapter = HostSqlAdapter(writer: try DatabaseQueue())
        let create = try await adapter.sqlExecute(.init(
            params: [], sql: "CREATE TABLE typed (id INTEGER PRIMARY KEY, n, i, r, t, b)"
        ))
        XCTAssertEqual(create, .init(lastInsertRowId: nil, rowsAffected: 0))
        let values: [SqlValue] = [
            .rpcNull, .int(value: "4294967297"), .real(value: 1.25),
            .text(value: "a\u{0000}b"), .blobBase64(value: "AAH+/w=="),
        ]
        let insert = SqlStatement(params: values, sql: "INSERT INTO typed(n,i,r,t,b) VALUES (?, ?, ?, ?, ?)")
        let inserted = try await adapter.sqlExecute(insert)
        XCTAssertEqual(inserted, .init(lastInsertRowId: "1", rowsAffected: 1))
        let update = try await adapter.sqlExecute(.init(params: [.int(value: "1")], sql: "UPDATE typed SET n = NULL WHERE id = ?"))
        XCTAssertEqual(update, .init(lastInsertRowId: nil, rowsAffected: 1))

        do {
            _ = try await adapter.sqlTransaction(.init(statements: [
                insert, .init(params: [], sql: "INSERT INTO typed(id) VALUES (1)"),
            ]))
            XCTFail("Expected a transaction error")
        } catch let error as HostSqlTransactionError {
            XCTAssertEqual(error, .hostError(kind: .other))
        }
        for control in ["; /* statement */ COMMIT", "-- comment\nEND", "SAVEPOINT x", "ROLLBACK"] {
            do {
                _ = try await adapter.sqlTransaction(.init(statements: [insert, .init(params: [], sql: control)]))
                XCTFail("Expected a transaction control error")
            } catch let error as HostSqlTransactionError {
                XCTAssertEqual(error, .hostError(kind: .other))
            }
        }
        let result = try await adapter.sqlQuery(.init(
            params: [.blobBase64(value: "AAH+/w==")], sql: "SELECT n,i,r,t,b FROM typed WHERE b = ?"
        ))
        XCTAssertEqual(result.columns, ["n", "i", "r", "t", "b"])
        XCTAssertEqual(result.rows, [values])
        let empty = try await adapter.sqlQuery(.init(params: [], sql: "SELECT t,b FROM typed WHERE 0"))
        XCTAssertEqual(empty, .init(columns: ["t", "b"], rows: []))
        for integer in [String(Int64.min), String(Int64.max)] {
            let values: [SqlValue] = [.int(value: integer)]
            let result = try await adapter.sqlExecute(.init(params: values, sql: "INSERT INTO typed(id) VALUES (?)"))
            XCTAssertEqual(result.lastInsertRowId, integer)
            let selected = try await adapter.sqlQuery(.init(params: values, sql: "SELECT id FROM typed WHERE id = ?"))
            XCTAssertEqual(selected.rows, [values])
        }
    }

    func testSecureStorageAndHttpWireEncoding() async throws {
        let storage = HostSecureStorageAdapter(storage: TestCoreSecureStorage())
        let key = HostSecureGetPayload(key: "test")
        try await storage.secureSet(.init(key: key.key, value: "星"))
        let stored = try await storage.secureGet(key)
        XCTAssertEqual(stored, "星")
        try await storage.secureDelete(.init(key: key.key))
        let deleted = try await storage.secureGet(key)
        XCTAssertNil(deleted)

        let adapter = HostHttpAdapter(network: NetworkService(transport: { request, _ in
            XCTAssertEqual(request.httpMethod, "POST")
            XCTAssertEqual(request.timeoutInterval, 1.25)
            XCTAssertEqual(request.httpBody, Data([0, 1, 254, 255]))
            XCTAssertEqual(request.value(forHTTPHeaderField: "Content-Type"), "application/octet-stream")
            XCTAssertNil(request.value(forHTTPHeaderField: "Content-Transfer-Encoding"))
            let response = try XCTUnwrap(HTTPURLResponse(
                url: try XCTUnwrap(request.url), statusCode: 429, httpVersion: nil, headerFields: ["Retry-After": "10"]
            ))
            return (Data([0, 254, 255]), response)
        }))
        let response = try await adapter.httpRequest(.init(
            body: "AAH+/w==", headers: ["Content-Type": "application/octet-stream", "Content-Transfer-Encoding": "base64"],
            method: "POST", timeoutMs: 1_250, url: "https://example.test/data"
        ))
        XCTAssertEqual(response, .init(
            body: "AP7/", headers: ["content-transfer-encoding": "base64", "retry-after": "10"], status: 429
        ))
    }

    func testCoreTailscaleRouteErrorsOnlyAllowSafeFallback() async throws {
        let cases: [(TailscaleReadinessError, HostErrorKind)] = [
            (.missingSubnetRoute("music.test"), .connection),
            (.peerUnavailable("music.test"), .connection),
            (.loginRequired, .loginRequired),
            (.approvalRequired, .approvalRequired),
        ]
        for (readiness, expected) in cases {
            let network = NetworkService(prepareRoute: { _ in throw readiness }, direct: { _, _ in
                XCTFail("The request must not dispatch on a readiness error")
                throw CoreHostFailure(.network)
            }, tailnet: { _, _ in
                XCTFail("The request must not dispatch on a readiness error")
                throw CoreHostFailure(.network)
            })
            do {
                _ = try await HostHttpAdapter(network: network).httpRequest(.init(
                    body: nil, headers: [:], idempotent: false, method: "GET",
                    timeoutMs: 1_000, url: "https://music.test/rest/star.view"
                ))
                XCTFail("Expected the readiness error")
            } catch let error as HostHttpRequestError {
                XCTAssertEqual(error, .hostError(kind: expected))
            }
        }
    }

    func testPackagedCoreServesQueueAndLyricsWhileSecureStorageIsUnavailable() async throws {
        let host = TestCoreHost()
        let bridge = try AppServices.makeCoreBridge(host: host)
        defer { withExtendedLifetime(bridge) {} }

        await host.setSecureReadFailure(true)
        do {
            _ = try await bridge.client.session.getState()
            XCTFail("Expected a typed secure storage error")
        } catch let error as SessionGetStateError {
            XCTAssertEqual(error, .sessionError(kind: .storage))
        }

        let track = QueueSong(
            album: "Album", artist: "Artist", duration: 4, id: "track",
            streamUrl: "https://audio.example.test/track", title: "Track"
        )
        let queued = try await bridge.client.queue.setContextQueue(
            .init(autoplay: false, currentIndex: 0, songs: [track])
        )
        XCTAssertEqual(queued.action, .loadSong(autoplay: false, song: track))
        let queue = try await bridge.client.queue.getState()
        XCTAssertEqual(queue.currentSongId, track.id)

        let payload = LyricsLoadPayload(
            settings: .init(
                customServerAuth: "", customServerUrl: "", lrcLibEnabled: true,
                serverType: nil, showTranslation: false, sourcePriority: [.lrclib]
            ),
            song: .init(
                album: track.album, artist: track.artist, durationSeconds: 4,
                id: track.id, path: "track.flac", title: track.title
            )
        )
        let loaded = try await bridge.client.lyrics.load(payload)
        XCTAssertEqual(loaded.result, .synced(hasRoman: false, lines: [
            .init(endMs: 4_000, roman: "", startMs: 1_000, text: "From host", translation: ""),
        ]))
        let cached = try await bridge.client.lyrics.load(payload)
        XCTAssertEqual(cached, loaded)

        let requests = await host.requests
        XCTAssertEqual(requests.count, 1)
        let request = try XCTUnwrap(requests.first)
        XCTAssertEqual(request.method, "GET")
        let url = try XCTUnwrap(URLComponents(string: request.url))
        XCTAssertEqual(url.host, "lrclib.net")
        XCTAssertEqual(url.path, "/api/get")
        let writes = await host.writes
        XCTAssertEqual(writes.count, 1)
        XCTAssertEqual(writes.first?.text.value, "[00:01.00]From host")
        await host.setSecureReadFailure(false)
        let recovered = try await bridge.client.session.getState()
        XCTAssertEqual(recovered, .signedOut)
    }
}

private actor TestCoreHost: CoreRuntimeBridge.HostServices {
    private(set) var requests: [HostHttpRequest] = []
    private(set) var writes: [HostLyricsSaveCachedTextPayload] = []

    func downloadToFile(_ payload: HostDownloadRequest, emit: @escaping @Sendable ([HostDownloadEvent]) async throws -> Void) async throws { throw HostDownloadToFileError.hostError(kind: .other) }
    func secureDelete(_ payload: HostSecureDeletePayload) async throws { throw HostSecureDeleteError.hostError(kind: .other) }
    private var secureReadFailure = false
    func setSecureReadFailure(_ enabled: Bool) { secureReadFailure = enabled }
    func secureGet(_ payload: HostSecureGetPayload) async throws -> String? {
        if secureReadFailure { throw HostSecureGetError.hostError(kind: .other) }
        return nil
    }
    func secureSet(_ payload: HostSecureSetPayload) async throws { throw HostSecureSetError.hostError(kind: .other) }
    func sqlExecute(_ payload: SqlStatement) async throws -> SqlExecuteResult { throw HostSqlExecuteError.hostError(kind: .other) }
    func sqlQuery(_ payload: SqlStatement) async throws -> SqlQueryResult { throw HostSqlQueryError.hostError(kind: .other) }
    func sqlTransaction(_ payload: HostSqlTransactionPayload) async throws -> [SqlExecuteResult] { throw HostSqlTransactionError.hostError(kind: .other) }
    func wsClose(_ payload: HostWsClosePayload) async throws { throw HostWsCloseError.hostError(kind: .other) }
    func wsConnect(_ payload: HostWebSocketRequest, emit: @escaping @Sendable ([HostWebSocketEvent]) async throws -> Void) async throws { throw HostWsConnectError.hostError(kind: .other) }
    func wsSend(_ payload: HostWsSendPayload) async throws { throw HostWsSendError.hostError(kind: .other) }

    func httpRequest(_ payload: HostHttpRequest) async throws -> HostHttpResponse {
        requests.append(payload)
        return .init(body: #"{"syncedLyrics":"[00:01.00]From host"}"#, headers: [:], status: 200)
    }

    func getCachedText(_ payload: HostLyricsGetCachedTextPayload) async throws -> HostLyricsGetCachedTextSuccess? {
        writes.last { $0.songKey == payload.songKey && $0.cacheKey == payload.cacheKey }?.text
    }

    func saveCachedText(_ payload: HostLyricsSaveCachedTextPayload) async throws {
        writes.append(payload)
    }

    func getChoice(_ payload: HostLyricsGetChoicePayload) async throws -> HostLyricsGetChoiceSuccess? { nil }
    func getStructured(_ payload: HostLyricsGetStructuredPayload) async throws -> [HostLyricsGetStructuredSuccessItem] { [] }
    func clearSongData(_ payload: HostLyricsClearSongDataPayload) async throws {}
    func saveChoice(_ payload: HostLyricsSaveChoicePayload) async throws {}
    func saveStructured(_ payload: HostLyricsSaveStructuredPayload) async throws {}
}

private actor TestCoreSecureStorage: CoreSecureStorage {
    private var values: [String: String] = [:]

    func get(_ key: String) -> String? { values[key] }
    func set(_ value: String, for key: String) { values[key] = value }
    func delete(_ key: String) { values.removeValue(forKey: key) }
}
