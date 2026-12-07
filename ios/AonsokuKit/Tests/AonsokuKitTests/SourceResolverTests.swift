import XCTest
@testable import AonsokuKit

final class SourceResolverTests: XCTestCase {
    func testExplicitAndDiscoveredCachedFilesWinBeforeNetworkSource() throws {
        let directory = try makeTemporaryDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }
        let explicit = directory.appendingPathComponent("explicit.flac")
        try Data("audio".utf8).write(to: explicit)
        let resolver = NativeSourceResolver(
            cacheDirectories: [directory],
            credentialsProvider: { nil }
        )

        let explicitResult = resolver.resolveSource(for: makeSong(
            "one",
            streamURL: "aonsoku-media://stream?id=one",
            cachedFileURI: explicit.path
        ))
        XCTAssertEqual(explicitResult?.kind, "native-file")
        XCTAssertEqual(explicitResult?.url, explicit)

        let cacheID = AudioCacheUtils.cacheId(for: "two")
        let discovered = directory.appendingPathComponent("\(cacheID).mp3")
        try Data("audio".utf8).write(to: discovered)
        let discoveredResult = resolver.resolveSource(for: makeSong(
            "two",
            streamURL: "aonsoku-media://stream?id=two"
        ))
        XCTAssertEqual(discoveredResult?.url, discovered)
    }

    func testDirectHTTPAndRadioURLsPassThroughWithoutCredentials() {
        let resolver = NativeSourceResolver(
            cacheDirectories: [],
            credentialsProvider: { nil }
        )

        for url in [
            "http://radio.example.test/stream.mp3",
            "https://radio.example.test/live",
        ] {
            let result = resolver.resolveSource(for: makeSong("radio", streamURL: url))
            XCTAssertEqual(result?.kind, "stream")
            XCTAssertEqual(result?.url.absoluteString, url)
        }
    }

    func testCustomStreamRequiresCredentialsAndBuildsAuthenticatedURL() throws {
        let resolver = NativeSourceResolver(
            cacheDirectories: [],
            credentialsProvider: { self.credentials }
        )

        let result = try XCTUnwrap(resolver.resolveSource(for: makeSong(
            "fallback",
            streamURL: "aonsoku-media://stream?id=song-1"
        )))
        let components = try XCTUnwrap(
            URLComponents(url: result.url, resolvingAgainstBaseURL: false)
        )
        let query = queryDictionary(components)

        XCTAssertEqual(components.path, "/rest/stream")
        XCTAssertEqual(query["u"], "alice")
        XCTAssertEqual(query["id"], "song-1")
        XCTAssertEqual(query["estimateContentLength"], "true")
        XCTAssertNil(
            NativeSourceResolver(
                cacheDirectories: [],
                credentialsProvider: { nil }
            ).resolveSource(for: makeSong(
                "song-1",
                streamURL: "aonsoku-media://stream?id=song-1"
            ))
        )
    }

    func testCustomStreamPreservesTranscodingOptions() throws {
        let resolver = NativeSourceResolver(
            cacheDirectories: [],
            credentialsProvider: { self.credentials }
        )
        let result = try XCTUnwrap(resolver.resolveSource(for: makeSong(
            "song-1",
            streamURL: "aonsoku-media://stream?id=song-1&maxBitRate=320&format=mp3"
        )))
        let components = try XCTUnwrap(
            URLComponents(url: result.url, resolvingAgainstBaseURL: false)
        )
        let query = queryDictionary(components)

        XCTAssertEqual(query["maxBitRate"], "320")
        XCTAssertEqual(query["format"], "mp3")
    }

    func testCredentialCacheCanBeInvalidatedDeterministically() throws {
        var username = "first"
        let resolver = NativeSourceResolver(
            cacheDirectories: [],
            credentialsProvider: {
                var value = self.credentials
                value = ServerCredentials(
                    serverUrl: value.serverUrl,
                    username: username,
                    password: value.password,
                    authType: value.authType,
                    protocolVersion: value.protocolVersion,
                    serverType: value.serverType,
                    fallbackUrl: value.fallbackUrl
                )
                return value
            },
            credentialsTTL: 30
        )
        let first = try XCTUnwrap(resolver.buildStreamUrl(songId: "song"))
        username = "second"
        let cached = try XCTUnwrap(resolver.buildStreamUrl(songId: "song"))
        resolver.invalidateCredentialsCache()
        let refreshed = try XCTUnwrap(resolver.buildStreamUrl(songId: "song"))
        let firstQuery = queryDictionary(try XCTUnwrap(
            URLComponents(string: first)
        ))
        let cachedQuery = queryDictionary(try XCTUnwrap(
            URLComponents(string: cached)
        ))
        let refreshedQuery = queryDictionary(try XCTUnwrap(
            URLComponents(string: refreshed)
        ))

        XCTAssertEqual(firstQuery["u"], "first")
        XCTAssertEqual(firstQuery, cachedQuery)
        XCTAssertEqual(refreshedQuery["u"], "second")
    }

    func testDefaultResolverUsesSwitchedServerOnNextStream() throws {
        var address = "https://main.test"
        let resolver = NativeSourceResolver(cacheDirectories: [], credentialsProvider: {
            ServerCredentials(
                serverUrl: address, username: "alice", password: "secret",
                authType: "password", protocolVersion: "1.16.0",
                serverType: "navidrome", fallbackUrl: "https://backup.test"
            )
        })
        XCTAssertEqual(URL(string: try XCTUnwrap(resolver.buildStreamUrl(songId: "song")))?.host, "main.test")
        address = "https://backup.test"
        XCTAssertEqual(URL(string: try XCTUnwrap(resolver.buildStreamUrl(songId: "song")))?.host, "backup.test")
    }

    /// The player adopts the next item it buffered only when that song
    /// resolves to the very same URL again.
    func testTheSameSongAlwaysResolvesToTheSameStreamURL() throws {
        let resolver = NativeSourceResolver(
            cacheDirectories: [],
            credentialsProvider: { self.credentials },
            estimateContentLengthProvider: { true }
        )
        let song = makeSong(
            "song",
            streamURL: "aonsoku-media://stream?id=song&format=mp3&maxBitRate=320"
        )

        let first = try XCTUnwrap(resolver.resolveSource(for: song)?.url)
        for _ in 0..<20 {
            XCTAssertEqual(resolver.resolveSource(for: song)?.url, first)
        }
        let names = try XCTUnwrap(
            URLComponents(url: first, resolvingAgainstBaseURL: false)?.queryItems
        ).map(\.name)
        XCTAssertEqual(names, names.sorted())
    }

    private var credentials: ServerCredentials {
        ServerCredentials(
            serverUrl: "https://music.example/",
            username: "alice",
            password: "token-value",
            authType: "token",
            protocolVersion: "1.16.0",
            serverType: "navidrome",
            fallbackUrl: nil
        )
    }

    private func makeSong(
        _ id: String,
        streamURL: String,
        cachedFileURI: String? = nil
    ) -> QueueSong {
        QueueSong(
            id: id,
            title: id,
            artist: "Artist",
            album: "Album",
            duration: 180,
            streamUrl: streamURL,
            cachedFileUri: cachedFileURI
        )
    }

    private func makeTemporaryDirectory() throws -> URL {
        let directory = FileManager.default.temporaryDirectory
            .appendingPathComponent("aonsoku-source-tests-\(UUID().uuidString)")
        try FileManager.default.createDirectory(
            at: directory,
            withIntermediateDirectories: true
        )
        return directory
    }

    private func queryDictionary(_ components: URLComponents) -> [String: String] {
        Dictionary(uniqueKeysWithValues: (components.queryItems ?? []).compactMap {
            item in item.value.map { (item.name, $0) }
        })
    }
}
