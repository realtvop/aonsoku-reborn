import AonsokuCoreGenerated
@testable import EffectRpcSDK
import Foundation
import QuickJSHost
import XCTest

final class Phase1CoreTests: XCTestCase {
    func testQueueActionsWatchAndHandoff() async throws {
        try await withCore { core, _, _ in
            let queue = core.queue
            let first = Self.queueSong("first")
            let second = Self.queueSong("second")
            let third = Self.queueSong("third")
            let manual = Self.queueSong("manual")
            var states = queue.watchState().makeAsyncIterator()
            let initial = try await states.next()
            XCTAssertEqual(initial?.contextQueue.songs, [])

            let context = try await queue.setContextQueue(.init(
                autoplay: true, currentIndex: 1, songs: [first, second, third],
                sourceId: .album(id: "album"), sourceName: "Album", startTime: 1.25
            ))
            XCTAssertEqual(context.action, .loadSong(autoplay: true, song: second, startTime: 1.25))
            let published = try await states.next()
            XCTAssertEqual(published, context.state)

            let seek = try await queue.previous(.init(currentTime: 3.001))
            XCTAssertEqual(seek.action, .seekToStart(song: second))
            XCTAssertEqual(seek.state, context.state)
            let previous = try await queue.previous(.init(currentTime: 3))
            XCTAssertEqual(previous.action, .loadSong(song: first))
            let rewound = try await states.next()
            XCTAssertEqual(rewound, previous.state)

            let queued = try await queue.addToUserQueue(.init(position: .next, songs: [manual]))
            XCTAssertEqual(queued.state.userQueue, [manual])
            let publishedManual = try await states.next()
            XCTAssertEqual(publishedManual, queued.state)

            let shuffled = try await queue.setShuffle(.init(active: true))
            XCTAssertTrue(shuffled.state.isShuffleActive)
            XCTAssertEqual(shuffled.state.currentSongId, first.id)
            XCTAssertEqual(shuffled.state.originalContextSongs, [first, second, third])
            XCTAssertEqual(shuffled.events, [.queueContentsChanged(reason: .shuffle)])

            let advanced = try await queue.next(.init(autoplay: false))
            XCTAssertEqual(advanced.action, .loadSong(autoplay: false, song: manual))
            XCTAssertTrue(advanced.state.isInUserQueue)
            let handoff = try await queue.exportHandoffState()
            XCTAssertEqual(handoff.userQueue, [manual])
            _ = try await queue.clear()
            let restored = try await queue.restoreState(.init(state: handoff))
            XCTAssertTrue(restored.state.isRestored)
            XCTAssertEqual(restored.state.currentSongId, manual.id)
            let exportedAgain = try await queue.exportHandoffState()
            XCTAssertEqual(exportedAgain, handoff)
        }
    }

    func testLyricsParseLoadsThroughHostAndCachesMissForFiveMinutes() async throws {
        try await withCore { core, engine, host in
            let lyrics = core.lyrics
            let parsed = try await lyrics.parse(.init(
                rpcData: .init(structured: [], text: .init(
                    romaji: "[00:01.25]hoshi", value: "[00:01.25]星\n[00:01.25]Star"
                )),
                durationMs: 4_000
            ))
            XCTAssertEqual(parsed, .synced(hasRoman: true, lines: [
                .init(endMs: 4_000, roman: "hoshi", startMs: 1_250, text: "星", translation: "Star"),
            ]))

            let settings = LyricsSettingsInput(
                customServerAuth: "", customServerUrl: "", lrcLibEnabled: true,
                serverType: nil, showTranslation: true, sourcePriority: [.lrclib]
            )
            let found = Self.lyricsSong("With lyrics")
            try await lyrics.setChoice(.init(
                choice: .init(customBody: nil, customKey: nil, disabled: false, offsetMs: 125),
                song: found
            ))
            let options = LyricsLoadPayload(settings: settings, song: found)
            let loaded = try await lyrics.load(options)
            XCTAssertEqual(loaded.offsetMs, 125)
            XCTAssertEqual(loaded.result, .synced(hasRoman: false, lines: [
                .init(endMs: 4_000, roman: "", startMs: 1_250, text: "From host", translation: ""),
            ]))
            let cached = try await lyrics.load(options)
            XCTAssertEqual(cached, loaded)
            let savedTexts = await host.savedTexts
            let cachedTextHits = await host.cachedTextHits
            XCTAssertEqual(savedTexts, 1)
            XCTAssertEqual(cachedTextHits, 1)

            let missing = LyricsLoadPayload(settings: settings, song: Self.lyricsSong("Missing"))
            try engine.evalModule("Date.now = () => 1700000000000;", filename: "test-clock-start.js")
            let miss = try await lyrics.load(missing)
            XCTAssertEqual(miss.result, .none)
            try engine.evalModule("Date.now = () => 1700000299999;", filename: "test-clock-before-expiry.js")
            let cachedMiss = try await lyrics.load(missing)
            XCTAssertEqual(cachedMiss, miss)
            let beforeExpiry = await host.requestedTitles
            XCTAssertEqual(beforeExpiry, ["With lyrics", "Missing"])

            try engine.evalModule("Date.now = () => 1700000300000;", filename: "test-clock-expiry.js")
            let retried = try await lyrics.load(missing)
            XCTAssertEqual(retried, miss)
            let afterExpiry = await host.requestedTitles
            XCTAssertEqual(afterExpiry, ["With lyrics", "Missing", "Missing"])

            do {
                _ = try await lyrics.load(.init(settings: settings, song: Self.lyricsSong("Storage error")))
                XCTFail("Expected a tagged storage error")
            } catch let error as LyricsLoadError {
                XCTAssertEqual(error, .lyricsError(message: "storage unavailable"))
            }
        }
    }


    func testGoldenContractVectors() throws {
        let url = try XCTUnwrap(Bundle.module.url(forResource: "core-contract-vectors", withExtension: "json"))
        let vectors = try JSONDecoder().decode(ContractVectors.self, from: Data(contentsOf: url))
        XCTAssertEqual(vectors.version, 1)
        XCTAssertEqual(vectors.core.channel, 0)
        XCTAssertEqual(vectors.host.channel, 1)
        var golden = Phase1GoldenVectors(vectors: vectors)

        try golden.schema("LyricsData", LyricsData.self)
        try golden.schema("LyricsResult", LyricsResult.self)
        try golden.schema("LyricsSettingsInput", LyricsSettingsInput.self)
        try golden.schema("LyricsSongQuery", LyricsSongQuery.self)
        try golden.schema("QueueSong", QueueSong.self)
        try golden.schema("QueueSourceId", QueueSourceId.self)
        try golden.schema("SubsonicLyricsParams", SubsonicLyricsParams.self)
        try golden.schema("HostHttpRequest", HostHttpRequest.self)
        try golden.schema("HostHttpResponse", HostHttpResponse.self)

        try golden.rpc("Lyrics.clearNegativeCache", RpcVoid.self, RpcVoid.self)
        try golden.rpc("Lyrics.load", LyricsLoadPayload.self, LyricsLoadSuccess.self,
            error: LyricsLoadError.self)
        try golden.rpc("Lyrics.parse", LyricsParsePayload.self, LyricsResult.self)
        try golden.rpc("Lyrics.searchCustom", LyricsSearchCustomPayload.self, [LyricsSearchCustomSuccessItem].self,
            error: LyricsSearchCustomError.self)
        try golden.rpc("Lyrics.setChoice", LyricsSetChoicePayload.self, RpcVoid.self,
            error: LyricsSetChoiceError.self)
        try golden.mutation("Queue.addToUserQueue", QueueAddToUserQueuePayload.self, QueueAddToUserQueueError.self)
        try golden.mutation("Queue.clear", RpcVoid.self, QueueClearError.self)
        try golden.rpc("Queue.exportHandoffState", RpcVoid.self, QueueExportHandoffStateSuccess.self)
        try golden.rpc("Queue.getState", RpcVoid.self, QueueAddToUserQueueSuccessState.self)
        try golden.mutation("Queue.markAsShuffled", QueueMarkAsShuffledPayload.self, QueueMarkAsShuffledError.self)
        try golden.rpc("Queue.needsReplacementConfirmation", RpcVoid.self, Bool.self)
        try golden.mutation("Queue.next", QueueNextPayload.self, QueueNextError.self)
        try golden.mutation("Queue.onTrackEnded", RpcVoid.self, QueueOnTrackEndedError.self)
        try golden.rpc("Queue.peekNextDeterministic", RpcVoid.self, (QueueSong?).self)
        try golden.mutation("Queue.playAtIndex", QueuePlayAtIndexPayload.self, QueuePlayAtIndexError.self)
        try golden.mutation("Queue.previous", QueuePreviousPayload.self, QueuePreviousError.self)
        try golden.mutation("Queue.removeFromUserQueue", QueueRemoveFromUserQueuePayload.self, QueueRemoveFromUserQueueError.self)
        try golden.mutation("Queue.reorderContextQueue", QueueReorderContextQueuePayload.self, QueueReorderContextQueueError.self)
        try golden.mutation("Queue.reorderUserQueue", QueueReorderUserQueuePayload.self, QueueReorderUserQueueError.self)
        try golden.mutation("Queue.restoreState", QueueRestoreStatePayload.self, QueueRestoreStateError.self)
        try golden.mutation("Queue.setContextQueue", QueueSetContextQueuePayload.self, QueueSetContextQueueError.self)
        try golden.mutation("Queue.setLoopState", QueueSetLoopStatePayload.self, QueueSetLoopStateError.self)
        try golden.mutation("Queue.setShuffle", QueueSetShufflePayload.self, QueueSetShuffleError.self)
        try golden.mutation("Queue.updateContextQueue", QueueUpdateContextQueuePayload.self, QueueUpdateContextQueueError.self)
        try golden.rpc("Queue.watchState", RpcVoid.self, QueueAddToUserQueueSuccessState.self)
        try golden.rpc("Host.httpRequest", HostHttpRequest.self, HostHttpResponse.self,
            error: HostHttpRequestError.self)
        try golden.rpc("HostLyrics.clearSongData", HostLyricsClearSongDataPayload.self, RpcVoid.self,
            error: HostLyricsClearSongDataError.self)
        try golden.rpc("HostLyrics.getCachedText", HostLyricsGetCachedTextPayload.self, (HostLyricsGetCachedTextSuccess?).self,
            error: HostLyricsGetCachedTextError.self)
        try golden.rpc("HostLyrics.getChoice", HostLyricsGetChoicePayload.self, (HostLyricsGetChoiceSuccess?).self,
            error: HostLyricsGetChoiceError.self)
        try golden.rpc("HostLyrics.getStructured", HostLyricsGetStructuredPayload.self, [HostLyricsGetStructuredSuccessItem].self,
            error: HostLyricsGetStructuredError.self)
        try golden.rpc("HostLyrics.saveCachedText", HostLyricsSaveCachedTextPayload.self, RpcVoid.self,
            error: HostLyricsSaveCachedTextError.self)
        try golden.rpc("HostLyrics.saveChoice", HostLyricsSaveChoicePayload.self, RpcVoid.self,
            error: HostLyricsSaveChoiceError.self)
        try golden.rpc("HostLyrics.saveStructured", HostLyricsSaveStructuredPayload.self, RpcVoid.self,
            error: HostLyricsSaveStructuredError.self)

        golden.assertComplete()
    }

    private func withCore(
        _ operation: @escaping @Sendable (CoreRpcClient, QuickJSHost, Phase1Host) async throws -> Void
    ) async throws {
        try await withDeadline(seconds: 10) {
            let url = AonsokuCoreBundle.url
            let bundle = try String(contentsOf: url, encoding: .utf8)
            let engine = try QuickJSHost()
            let host = Phase1Host()
            let server = HostRpcServer(transport: engine)
            HostRpcDispatcher.register(on: server, host: host, hostLyrics: host)
            defer { withExtendedLifetime(server) {} }
            try engine.evalModule(bundle, filename: url.lastPathComponent)
            let core = CoreRpcClient(client: EffectRpcClient(transport: engine))
            try await operation(core, engine, host)
        }
    }

    private static func queueSong(_ title: String) -> QueueSong {
        .init(album: "Album", artist: "Artist", duration: 4, id: title,
              streamUrl: "https://audio.example.test/\(title)", title: title)
    }

    private static func lyricsSong(_ title: String) -> LyricsSongQuery {
        .init(album: "Album", artist: "Artist", durationSeconds: 4,
              id: title, path: "Album/\(title).flac", title: title)
    }
}

private actor Phase1Host: HostService, HostLyricsService {
    private struct TextKey: Hashable {
        let song: String
        let cache: String
    }

    private var choices: [String: HostLyricsGetChoiceSuccess] = [:]
    private var structured: [String: [HostLyricsGetStructuredSuccessItem]] = [:]
    private var texts: [TextKey: HostLyricsGetCachedTextSuccess] = [:]
    private(set) var savedTexts = 0
    private(set) var cachedTextHits = 0
    private(set) var requestedTitles: [String] = []

    func httpRequest(_ payload: HostHttpRequest) async throws -> HostHttpResponse {
        XCTAssertEqual(payload.method, "GET")
        XCTAssertEqual(payload.timeoutMs, 10_000)
        XCTAssertNil(payload.body)
        let url = try XCTUnwrap(URLComponents(string: payload.url))
        XCTAssertEqual(url.host, "lrclib.net")
        XCTAssertEqual(url.path, "/api/get")
        let title = try XCTUnwrap(url.queryItems?.first { $0.name == "track_name" }?.value)
        requestedTitles.append(title)
        if title == "With lyrics" {
            return .init(body: #"{"syncedLyrics":"[00:01.25]From host"}"#, headers: [:], status: 200)
        }
        XCTAssertEqual(title, "Missing")
        return .init(body: "", headers: [:], status: 404)
    }

    func getChoice(_ payload: HostLyricsGetChoicePayload) async throws -> HostLyricsGetChoiceSuccess? {
        if payload.songKey.contains("Storage error") {
            throw HostLyricsGetChoiceError.lyricsError(message: "storage unavailable")
        }
        return choices[payload.songKey]
    }

    func saveChoice(_ payload: HostLyricsSaveChoicePayload) async throws {
        XCTAssertEqual(payload.maxChoices, 50)
        choices[payload.songKey] = payload.choice
    }

    func getStructured(_ payload: HostLyricsGetStructuredPayload) async throws -> [HostLyricsGetStructuredSuccessItem] {
        structured[payload.songId] ?? []
    }

    func saveStructured(_ payload: HostLyricsSaveStructuredPayload) async throws {
        structured[payload.songId] = payload.tracks
    }

    func getCachedText(_ payload: HostLyricsGetCachedTextPayload) async throws -> HostLyricsGetCachedTextSuccess? {
        let text = texts[TextKey(song: payload.songKey, cache: payload.cacheKey)]
        if text != nil { cachedTextHits += 1 }
        return text
    }

    func saveCachedText(_ payload: HostLyricsSaveCachedTextPayload) async throws {
        texts[TextKey(song: payload.songKey, cache: payload.cacheKey)] = payload.text
        savedTexts += 1
    }

    func clearSongData(_ payload: HostLyricsClearSongDataPayload) async throws {
        structured.removeValue(forKey: payload.songId)
        texts = texts.filter { $0.key.song != payload.songKey }
    }
}

private struct Phase1GoldenVectors {
    let vectors: ContractVectors
    private var checkedRpcs: Set<String> = []
    private var checkedSchemas: Set<String> = []

    init(vectors: ContractVectors) {
        self.vectors = vectors
    }

    mutating func schema<T: Codable>(_ name: String, _ type: T.Type) throws {
        let channel = name.hasPrefix("Host") ? vectors.host : vectors.core
        try check(XCTUnwrap(channel.schemas[name]), as: type, label: name)
        checkedSchemas.insert(name)
    }

    mutating func mutation<P: Codable, E: Codable>(_ tag: String, _ payload: P.Type, _ error: E.Type) throws {
        try rpc(tag, payload, QueueAddToUserQueueSuccess.self, error: error)
    }

    mutating func rpc<P: Codable, S: Codable>(
        _ tag: String, _ payload: P.Type, _ success: S.Type, error: (any Codable.Type)? = nil
    ) throws {
        let channel = tag.hasPrefix("Host") ? vectors.host : vectors.core
        let rpc = try XCTUnwrap(channel.rpcs[tag])
        XCTAssertEqual(rpc.stream, tag == "Queue.watchState")
        let optionalPayloadKeys: Set<String>
        switch tag {
        case "Queue.setContextQueue": optionalPayloadKeys = ["sourceId", "sourceName"]
        case "Lyrics.load": optionalPayloadKeys = ["subsonic"]
        default: optionalPayloadKeys = []
        }
        try check(rpc.payload, as: payload, label: "\(tag) payload", optionalKeys: optionalPayloadKeys)
        try check(rpc.success, as: success, label: "\(tag) success")
        if let error {
            try check(XCTUnwrap(rpc.error), as: error, label: "\(tag) error")
        } else {
            XCTAssertNil(rpc.error, tag)
        }
        checkedRpcs.insert(tag)
    }

    func assertComplete() {
        XCTAssertEqual(checkedRpcs, Set(vectors.core.rpcs.keys).union(vectors.host.rpcs.keys))
        XCTAssertEqual(checkedSchemas, Set(vectors.core.schemas.keys).union(vectors.host.schemas.keys))
    }

    private func check<T: Codable>(
        _ samples: [RpcJSON], as type: T.Type, label: String, optionalKeys: Set<String> = []
    ) throws {
        XCTAssertFalse(samples.isEmpty, label)
        let encoder = JSONEncoder()
        encoder.outputFormatting = .sortedKeys
        for sample in samples {
            let decoded = try sample.decode(type)
            XCTAssertEqual(
                try encoder.encode(decoded),
                try encoder.encode(omitOptionalNulls(sample, optionalKeys: optionalKeys)),
                label
            )
        }
    }

    // The generated optionals encode nil as a missing key. Required nullable fields keep null.
    private func omitOptionalNulls(_ value: RpcJSON, optionalKeys: Set<String> = []) -> RpcJSON {
        switch value {
        case .object(let object):
            let keys = object["streamUrl"] == nil ? optionalKeys : optionalKeys.union([
                "albumId", "artistId", "cachedFileUri", "coverArtId", "extraJson", "replayGain",
            ])
            var result: [String: RpcJSON] = [:]
            for (key, child) in object {
                if case .null = child, keys.contains(key) { continue }
                result[key] = omitOptionalNulls(
                    child, optionalKeys: key == "replayGain" ? ["albumGain", "albumPeak", "trackGain", "trackPeak"] : []
                )
            }
            return .object(result)
        case .array(let values):
            return .array(values.map { omitOptionalNulls($0) })
        default:
            return value
        }
    }
}
