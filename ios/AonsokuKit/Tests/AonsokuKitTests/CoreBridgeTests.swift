import AonsokuCoreGenerated
import AonsokuKit
import Foundation
import XCTest

final class CoreBridgeTests: XCTestCase {
    func testPackagedCoreServesQueueAndLyricsWithInjectedHost() async throws {
        let host = TestCoreHost()
        let bridge = try AppServices.makeCoreBridge(host: host)
        defer { withExtendedLifetime(bridge) {} }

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
    }
}

private actor TestCoreHost: CoreRuntimeBridge.HostServices {
    private(set) var requests: [HostHttpRequest] = []
    private(set) var writes: [HostLyricsSaveCachedTextPayload] = []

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
