import AonsokuCoreGenerated
@testable import AonsokuKit
import AVFoundation
import Foundation
import GRDB
import Network
import XCTest

final class CoreBridgeTests: XCTestCase {
    private actor CoreDownloadCapture {
        private(set) var last: HostDownloadEvent?

        func append(_ events: [HostDownloadEvent]) {
            if let event = events.last { last = event }
        }
    }

    #if os(iOS) && !targetEnvironment(simulator)
    func testCoreKeychainStorageRoundTrip() throws {
        let storage = CoreKeychainStorage()
        let key = "core-bridge-test.\(UUID().uuidString)"
        addTeardownBlock { try storage.delete(key) }

        XCTAssertNil(try storage.get(key))
        try storage.set("音楽 🎵", for: key)
        XCTAssertEqual(try storage.get(key), "音楽 🎵")
        try storage.set("updated", for: key)
        XCTAssertEqual(try storage.get(key), "updated")
        try storage.delete(key)
        XCTAssertNil(try storage.get(key))
    }
    #endif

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

    #if os(macOS)
    @MainActor
    func testAppleAppModelRestoresAndSwitchesAccountsThroughPackagedCore() async throws {
        let writer = try DatabaseQueue()
        let storage = TestCoreSecureStorage()
        let requests = LockedTestBox<[String]>([])
        let network = NetworkService(transport: { request, _ in
            let url = try XCTUnwrap(request.url)
            requests.update { $0.append(url.path) }
            let fields: String
            switch url.lastPathComponent {
            case "search3.view":
                let offset = URLComponents(url: url, resolvingAgainstBaseURL: false)?
                    .queryItems?.first(where: { $0.name == "songOffset" })?.value
                fields = offset == "0"
                    ? #""searchResult3":{"song":[{"id":"song","title":"Track"}]}"#
                    : #""searchResult3":{}"#
            default:
                fields = #""type":"navidrome","openSubsonic":true"#
            }
            return try coreSubsonicResponse(url, fields: fields)
        })
        let fixture = try AppModelFixture(libraryData: true, isolateStorage: true, makeBridge: {
            try CoreRuntimeBridge(host: NativeCoreHost(
                writer: writer, secureStorage: storage, lyrics: TestCoreHost(), network: network
            ))
        })
        let app = fixture.model
        let table = try await writer.read { try String.fetchOne($0, sql: "SELECT name FROM sqlite_master WHERE name = 'songs'") }
        XCTAssertNil(table)
        app.start()
        try await app.waitForAccountTransition()
        XCTAssertTrue(app.isActive)
        XCTAssertEqual(app.session.account?.username, "alice")
        XCTAssertTrue(requests.read { $0.isEmpty }, "Restoring saved credentials must work offline")
        let bridge = try await fixture.services.coreBridge()
        guard case .signedIn(let alice) = try await bridge.client.session.getState() else {
            return XCTFail("Expected the native account in the core")
        }
        XCTAssertEqual(alice.account.username, "alice")
        let importedSongs = try await app.repository.songs(.init(), offset: 0, limit: 10)
        XCTAssertEqual(importedSongs.items.map(\.id), ["old"])
        let stagedTable = try await writer.read {
            try String.fetchOne($0, sql: "SELECT name FROM sqlite_master WHERE name = 'song'")
        }
        XCTAssertNil(stagedTable)

        try await fixture.signInAsBob()
        XCTAssertFalse(app.isActive)
        XCTAssertEqual(fixture.storedCredentials?.password, SubsonicAuthBuilder.generateToken(password: "secret"))
        XCTAssertEqual(app.pendingAccountSwitch?.reason,
                       .differentAccount(previousServer: "https://old.test", previousUsername: "alice"))
        let pendingBridge = try await fixture.services.coreBridge()
        guard case .pendingSwitch = try await pendingBridge.client.session.getState() else {
            return XCTFail("Expected a pending core switch")
        }
        let oldRows = try await writer.read { try Int.fetchOne($0, sql: "SELECT COUNT(*) FROM songs") }
        XCTAssertEqual(oldRows, 1)
        do {
            _ = try await app.repository.songs(.init(), offset: 0, limit: 10)
            XCTFail("Pending account could read its predecessor's library")
        } catch let error as SubsonicAPIError {
            XCTAssertEqual(error, .notSignedIn)
        }
        XCTAssertThrowsError(try app.keepLibraryData())

        try await fixture.services.shutdownCoreBridge()
        let relaunched = fixture.relaunch()
        relaunched.start()
        try await relaunched.waitForAccountTransition()
        XCTAssertEqual(relaunched.pendingAccountSwitch?.username, "bob")
        try relaunched.confirmAccountSwitch()
        try await relaunched.waitForAccountTransition()
        XCTAssertTrue(relaunched.isActive)
        XCTAssertNil(relaunched.pendingAccountSwitch)
        let nextBridge = try await fixture.services.coreBridge()
        guard case .signedIn(let bob) = try await nextBridge.client.session.getState() else {
            return XCTFail("Expected the confirmed core account")
        }
        XCTAssertEqual(bob.account.username, "bob")
        let songs = try await nextBridge.client.library.querySongs(.init())
        XCTAssertTrue(songs.isEmpty)
        XCTAssertEqual(fixture.libraryOwner?.username, "bob")

        fixture.reachableServers.update { $0.insert("https://new.test") }
        try await relaunched.updateServerUrls(primaryUrl: "https://new.test", fallbackUrl: "https://fallback.test")
        XCTAssertEqual(relaunched.session.account?.fallbackUrl, "https://fallback.test")
        let updated = try await fixture.services.coreBridge().client.session.getState()
        guard case .signedIn(let updatedAccount) = updated else { return XCTFail("Expected updated core URLs") }
        XCTAssertEqual(updatedAccount.fallbackUrl, "https://fallback.test")

        fixture.reachableServers.update { $0.insert("https://moved.test") }
        try await relaunched.updateServerUrls(primaryUrl: "https://moved.test", fallbackUrl: nil)
        XCTAssertEqual(relaunched.pendingAccountSwitch?.reason, .differentServer(previousServer: "https://new.test"))
        XCTAssertFalse(relaunched.isActive)
        try relaunched.keepLibraryData()
        try await relaunched.waitForAccountTransition()
        XCTAssertTrue(relaunched.isActive)
        XCTAssertEqual(fixture.libraryOwner?.serverUrl, "https://moved.test")

        relaunched.signOut()
        try await relaunched.waitForAccountTransition()
        XCTAssertNil(fixture.storedCredentials)
        XCTAssertEqual(fixture.libraryOwner?.username, "bob")
        XCTAssertFalse(relaunched.isActive)
        let signedOut = try await fixture.services.coreBridge().client.session.getState()
        XCTAssertEqual(signedOut, .signedOut)
        try await fixture.services.shutdownCoreBridge()
    }

    @MainActor
    func testAppleLibrarySyncRepositoryAndHomeThroughPackagedCore() async throws {
        let writer = try DatabaseQueue()
        let storage = TestCoreSecureStorage()
        let song = #"{"id":"s1","title":"Star Light","album":"Orbit","albumId":"a1","artist":"Nova","artistId":"ar1","duration":42,"genre":"Pop","starred":"2026-01-01T00:00:00Z"}"#
        let album = #"{"id":"a1","name":"Orbit","artist":"Nova","artistId":"ar1","songCount":1,"duration":42}"#
        let network = NetworkService(transport: { request, _ in
            let url = try XCTUnwrap(request.url)
            let query = URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems ?? []
            let type = query.first { $0.name == "type" }?.value
            let fields: String
            switch url.lastPathComponent {
            case "ping.view": fields = #""type":"navidrome","openSubsonic":true"#
            case "getGenres.view": fields = #""genres":{"genre":[{"value":"Pop","songCount":1,"albumCount":1}]}"#
            case "getPlaylists.view": fields = #""playlists":{"playlist":[]}"#
            case "getStarred2.view": fields = #""starred2":{"song":[\#(song)]}"#
            case "getArtists.view": fields = #""artists":{"index":[{"artist":[{"id":"ar1","name":"Nova","albumCount":1}]}]}"#
            case "getAlbumList2.view":
                fields = type == "alphabeticalByName"
                    ? #""albumList2":{"album":[\#(album)]}"#
                    : #""albumList2":{"album":[{"id":"remote-\#(type ?? "missing")","name":"Server section"}]}"#
            case "search3.view": fields = #""searchResult3":{"song":[\#(song)]}"#
            case "getAlbum.view": fields = #""album":{"id":"a1","name":"Orbit (server)","artistId":"ar1","song":[\#(song)]}"#
            case "unstar.view", "star.view": fields = ""
            default: return try XCTUnwrap(nil, "Unexpected core endpoint: \(url.path)")
            }
            return try coreSubsonicResponse(url, fields: fields)
        })
        let fixture = try AppModelFixture(account: nil, isolateStorage: true, makeBridge: {
            try CoreRuntimeBridge(host: NativeCoreHost(
                writer: writer, secureStorage: storage, lyrics: TestCoreHost(), network: network
            ))
        })
        fixture.setOnline(true)
        let app = fixture.model
        app.start()
        try await fixture.signInAsBob()
        _ = try await pollCore { app.sync.phase == .done ? true : nil }
        XCTAssertEqual(app.sync.revision, 1)
        XCTAssertNotNil(app.sync.lastSyncedAt)
        let albums = try await app.repository.albums(.alphabeticalByName, offset: 0, limit: 10)
        XCTAssertEqual(albums.items.map(\.name), ["Orbit"])
        let songs = try await app.repository.songs(.init(scope: .album(id: "a1")), offset: 0, limit: 10)
        XCTAssertEqual(songs.items.map(\.title), ["Star Light"])
        let favorite = try await app.repository.playlist(id: Playlist.favoritesID)
        XCTAssertEqual(favorite.songs.map(\.id), ["s1"])
        XCTAssertEqual(favorite.playlist.duration, 42)
        let detail = try await app.repository.album(id: "a1")
        XCTAssertEqual(detail.album.name, "Orbit (server)")
        XCTAssertEqual(detail.album.artistId, "ar1")
        let carPlayDatabase = try TemporaryDatabase()
        let carPlay = CarPlayLibraryProvider(
            db: carPlayDatabase.manager.dbPool,
            credentials: {
                ServerCredentials(serverUrl: "https://new.test", username: "bob", password: "fixture",
                                  authType: "token", protocolVersion: "1.16.1", serverType: "navidrome", fallbackUrl: nil)
            },
            cacheDirectories: [], requiresCore: true
        )
        carPlay.useCore(repository: app.repository, offline: app.downloads.coreOffline, syncDate: fixture.services.coreLibrarySyncDate)
        let carPlayFavorites = try await carPlay.page(.favorites)
        XCTAssertEqual(carPlayFavorites.items.map(\.id), ["s1"])
        let carPlayAlbum = try await carPlay.selection(.album("a1"), pageOffset: 0, index: 0, expectedId: "s1")
        XCTAssertEqual(carPlayAlbum.map(\.id), ["s1"])
        try await app.repository.unstar(.song("s1"))
        let unstarred = try await app.repository.playlistSongs(id: Playlist.favoritesID)
        XCTAssertTrue(unstarred.isEmpty)
        try await app.repository.star(.song("s1"))

        await app.home.loadIfNeeded()
        XCTAssertEqual(app.home.phase, .loaded)
        XCTAssertEqual(app.home.carousel.map(\.id), ["a1"])
        XCTAssertEqual(app.home.albums(in: .recentlyAdded).map(\.id), ["remote-newest"])
        await app.home.refreshAutomatically()
        XCTAssertEqual(app.home.albums(in: .explore).map(\.id), ["remote-random"])
        fixture.setOnline(false)
        await app.home.refresh()
        XCTAssertEqual(app.home.carousel.map(\.id), ["a1"])
        let restoredHome = HomeStore(repository: app.repository, preferences: fixture.preferences)
        restoredHome.restoreCached(accountKey: "16:https://new.testbob")
        XCTAssertEqual(restoredHome.carousel.map(\.id), ["a1"])

        app.signOut()
        try await app.waitForAccountTransition()
        XCTAssertEqual(app.sync.phase, .idle)
    }
    #endif

    @MainActor
    func testDamagedLegacyCoreDownloadFallsBackToSignedSourceAndStaysRejected() async throws {
        let database = try TemporaryDatabase()
        let root = database.directory
        let songId = "legacy"
        let badFile = root.appendingPathComponent("\(AudioCacheUtils.cacheId(for: songId)).mp3")
        let goodFile = root.appendingPathComponent("stream.wav")
        try Data("invalid audio".utf8).write(to: badFile)
        try makeSilentWAVData(duration: 2).write(to: goodFile)
        let resolver = NativeSourceResolver(cacheDirectories: [root])
        let urls = LockedTestBox<[URL]>([])
        let audio = AudioService(
            databaseManager: database.manager, storage: .macOS(root: root), sourceResolver: resolver,
            scrobbleBuffer: makeIsolatedScrobbleBuffer(), scrobbleSubmitter: makeIsolatedScrobbleSubmitter(),
            playerItemFactory: { url in
                urls.update { $0.append(url) }
                return AVPlayerItem(url: url.isFileURL ? url : goodFile)
            }
        )
        let player = audio.corePlayerBackend()
        defer { player.shutdown() }
        let signedURL = try XCTUnwrap(URL(string: "https://fixture.invalid/rest/stream.view?id=legacy&t=fixture"))
        let source = HostAudioSource(headers: [:], mimeType: nil, songId: songId, urlOrPath: signedURL.absoluteString)
        try await player.load(.init(autoplay: false, loadGeneration: 1, source: source, startTimeSec: 1))
        try await player.load(.init(autoplay: false, loadGeneration: 2, source: source, startTimeSec: 0))
        XCTAssertEqual(urls.read { $0 }, [badFile, signedURL, signedURL])
        XCTAssertNil(resolver.cachedFile(songId: songId))
    }

    @MainActor
    func testAppleAutoplayLoadAtRestoredPositionDoesNotPublishPaused() async throws {
        let file = FileManager.default.temporaryDirectory.appendingPathComponent("\(UUID().uuidString).wav")
        defer { try? FileManager.default.removeItem(at: file) }
        try makeSilentWAVData(duration: 2).write(to: file)
        let player = PlatformCoreAudioPlayer()
        defer { player.shutdown() }
        let events = player.events()
        let source = HostAudioSource(headers: [:], mimeType: nil, songId: "restored", urlOrPath: file.path)
        try await player.load(.init(autoplay: true, loadGeneration: 1, source: source, startTimeSec: 1))
        player.shutdown()

        var statuses: [HostAudioPlaybackStatus] = []
        for try await event in events {
            if case let .stateChanged(_, 1, _, status) = event { statuses.append(status) }
        }
        XCTAssertTrue(statuses.contains(.loading) || statuses.contains(.buffering), "\(statuses)")
        XCTAssertFalse(statuses.contains(.paused), "\(statuses)")
    }

    @MainActor
    func testPausedAppleLoadWaitsForReadyItemAndInitialSeek() async throws {
        let file = FileManager.default.temporaryDirectory.appendingPathComponent("\(UUID().uuidString).wav")
        defer { try? FileManager.default.removeItem(at: file) }
        try makeSilentWAVData(duration: 2).write(to: file)
        let player = PlatformCoreAudioPlayer()
        defer { player.shutdown() }
        let source = HostAudioSource(headers: [:], mimeType: nil, songId: "handoff", urlOrPath: file.path)
        for (generation, position) in [(Int64(1), 0.0), (2, 1.0)] {
            try await player.load(.init(autoplay: false, loadGeneration: generation, source: source, startTimeSec: position))
            var events = player.events().makeAsyncIterator()
            guard case let .stateChanged(_, readyGeneration, _, .paused) = try await events.next(),
                  case let .clockAnchor(anchor, observedGeneration) = try await events.next() else {
                return XCTFail("Expected a ready, paused item with a clock anchor")
            }
            XCTAssertEqual(readyGeneration, generation)
            XCTAssertEqual(observedGeneration, generation)
            XCTAssertEqual(anchor.baseTimeSec, position, accuracy: 0.02)
        }

        let missing = HostAudioSource(headers: [:], mimeType: nil, songId: "missing", urlOrPath: file.path + ".missing.wav")
        do {
            try await player.load(.init(autoplay: false, loadGeneration: 3, source: missing, startTimeSec: 0))
            XCTFail("Acknowledged a paused load for an unreadable item")
        } catch {
            XCTAssertNotEqual(CoreHostFailure.kind(for: error), .timeout)
        }
    }

    func testPhase3FileSystemRejectsTraversalAndSymlinkEscapes() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        let fs = try makeCoreFileSystem(root)
        let paths = await fs.storagePaths()
        let staging = paths.tempDir + "/stream.partial"
        let downloaded = paths.downloadsDir + "/song.flac"
        let copy = paths.cacheDir + "/copy.flac"
        let bytes = Data([0, 17, 255])
        try bytes.write(to: URL(fileURLWithPath: staging))
        let original = try await fs.stat(.init(path: staging))
        XCTAssertEqual(original.sizeBytes, "3")
        XCTAssertNotNil(original.modifiedAtMs.flatMap(Int64.init))
        try await fs.atomicMove(.init(fromPath: staging, toPath: downloaded))
        try await fs.copyFile(.init(fromPath: downloaded, toPath: copy))
        XCTAssertEqual(try Data(contentsOf: URL(fileURLWithPath: copy)), bytes)

        let outsideDir = root.appendingPathComponent("cache2")
        try FileManager.default.createDirectory(at: outsideDir, withIntermediateDirectories: true)
        let outside = outsideDir.appendingPathComponent("file")
        try bytes.write(to: outside)
        let link = paths.cacheDir + "/link"
        let dangling = paths.cacheDir + "/dangling"
        try FileManager.default.createSymbolicLink(atPath: link, withDestinationPath: outsideDir.path)
        try FileManager.default.createSymbolicLink(atPath: dangling, withDestinationPath: outsideDir.path + "/absent")
        for path in [outside.path, paths.cacheDir + "/../cache2/file", link + "/file", link + "/new", dangling] {
            do {
                _ = try await fs.stat(.init(path: path))
                XCTFail("Accepted an outside path: \(path)")
            } catch let error as HostFileSystemStatError {
                XCTAssertEqual(error, .hostError(kind: .other))
            }
        }
        do {
            try await fs.atomicMove(.init(fromPath: copy, toPath: link + "/new"))
            XCTFail("Moved a file outside the configured roots")
        } catch let error as HostFileSystemAtomicMoveError {
            XCTAssertEqual(error, .hostError(kind: .other))
        }
        do {
            try await fs.delete(.init(path: paths.cacheDir, recursive: true))
            XCTFail("Deleted a configured root")
        } catch let error as HostFileSystemDeleteError {
            XCTAssertEqual(error, .hostError(kind: .other))
        }
        try await fs.delete(.init(path: copy))
        let missing = try await fs.stat(.init(path: copy))
        XCTAssertEqual(missing, .init(exists: false, isDirectory: false, modifiedAtMs: nil, sizeBytes: "0"))

        let retained = root.appendingPathComponent("retained-cache").path
        try FileManager.default.moveItem(atPath: paths.cacheDir, toPath: retained)
        try FileManager.default.createSymbolicLink(atPath: paths.cacheDir, withDestinationPath: outsideDir.path)
        try await fs.copyFile(.init(fromPath: downloaded, toPath: copy))
        XCTAssertEqual(try Data(contentsOf: URL(fileURLWithPath: retained + "/copy.flac")), bytes)
        XCTAssertFalse(FileManager.default.fileExists(atPath: outsideDir.path + "/copy.flac"))
        XCTAssertEqual(try Data(contentsOf: outside), bytes)
    }

    func testDownloadRejectsSubsonicErrorDocumentsBeforePublishing() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        let fs = try makeCoreFileSystem(root)
        let paths = await fs.storagePaths()
        let path = paths.tempDir + "/track.partial"
        let http = HostHttpAdapter()
        for (body, contentType) in [
            ("<?xml version=\"1.0\"?><subsonic-response status=\"failed\"/>", "text/xml"),
            (#"{"subsonic-response":{"status":"failed"}}"#, "audio/flac"),
            ("<html><body>Authentication required</body></html>", "text/html"),
            ("Authentication required", "application/octet-stream"),
        ] {
            let server = try CoreDownloadFixture(body: Data(body.utf8), contentType: contentType)
            defer { server.stop() }
            do {
                try await http.downloadToFile(server.request(path), fileSystem: fs) { _ in }
                XCTFail("Published an HTTP 200 error body")
            } catch let error as HostDownloadToFileError {
                XCTAssertEqual(error, .hostError(kind: .network))
            }
            XCTAssertEqual(try FileManager.default.contentsOfDirectory(atPath: paths.tempDir), [])
        }
    }

    func testMp4DownloadRequiresAnAudioTrackBeforePublishing() async throws {
        func box(_ type: String, _ contents: Data) -> Data {
            var size = UInt32(contents.count + 8).bigEndian
            return Data(bytes: &size, count: 4) + Data(type.utf8) + contents
        }

        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        let fs = try makeCoreFileSystem(root)
        let paths = await fs.storagePaths()
        let path = paths.tempDir + "/track.partial"
        let http = HostHttpAdapter()
        for handler in ["vide", "soun"] {
            let hdlr = Data(repeating: 0, count: 8) + Data(handler.utf8) + Data(repeating: 0, count: 12)
            let body = box("ftyp", Data("isom\0\0\0\0".utf8))
                + box("free", Data(repeating: 0, count: 512))
                + box("moov", box("trak", box("mdia", box("hdlr", hdlr))))
            let server = try CoreDownloadFixture(body: body, contentType: "video/mp4")
            defer { server.stop() }
            if handler == "soun" {
                let events = CoreDownloadCapture()
                try await http.downloadToFile(server.request(path), fileSystem: fs) { await events.append($0) }
                let last = await events.last
                XCTAssertEqual(last, .completed(mimeType: "audio/mp4", path: path))
                XCTAssertEqual(try Data(contentsOf: URL(fileURLWithPath: path)), body)
            } else {
                do {
                    try await http.downloadToFile(server.request(path), fileSystem: fs) { _ in }
                    XCTFail("Published an MP4 without an audio track")
                } catch let error as HostDownloadToFileError {
                    XCTAssertEqual(error, .hostError(kind: .network))
                }
                XCTAssertEqual(try FileManager.default.contentsOfDirectory(atPath: paths.tempDir), [])
            }
        }
    }

    func testCancelDownloadAcknowledgesBeforeAnyMoreWrites() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        let fs = try makeCoreFileSystem(root)
        let paths = await fs.storagePaths()
        let path = paths.tempDir + "/track.partial"
        let gate = CoreDownloadGate()
        let server = try CoreDownloadFixture(body: Data([0, 1, 255]), gate: gate)
        defer { server.stop() }
        let http = HostHttpAdapter()
        let transfer = Task { try await http.downloadToFile(server.request(path), fileSystem: fs) { _ in } }
        _ = try await pollCore { gate.hasRequest ? true : nil }
        try await http.cancelDownload(.init(destPath: path), fileSystem: fs)
        XCTAssertEqual(try FileManager.default.contentsOfDirectory(atPath: paths.tempDir), [])
        gate.release()
        do {
            try await transfer.value
            XCTFail("The cancelled download completed")
        } catch let error as HostDownloadToFileError {
            XCTAssertEqual(error, .hostError(kind: .cancelled))
        }
        XCTAssertEqual(try FileManager.default.contentsOfDirectory(atPath: paths.tempDir), [])
    }

    func testDownloadRejectsDirectoryReplacedDuringTransfer() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        let fs = try makeCoreFileSystem(root)
        let paths = await fs.storagePaths()
        let original = paths.tempDir + "/nested"
        let retained = paths.tempDir + "/renamed"
        let outside = root.appendingPathComponent("outside")
        try FileManager.default.createDirectory(at: outside, withIntermediateDirectories: true)
        let gate = CoreDownloadGate()
        let server = try CoreDownloadFixture(body: Data([0, 1, 255]), gate: gate)
        defer { server.stop() }
        let http = HostHttpAdapter()
        let transfer = Task {
            try await http.downloadToFile(server.request(original + "/track.partial"), fileSystem: fs) { _ in }
        }
        _ = try await pollCore { gate.hasRequest ? true : nil }
        try FileManager.default.moveItem(atPath: original, toPath: retained)
        try FileManager.default.createSymbolicLink(atPath: original, withDestinationPath: outside.path)
        gate.release()
        do {
            try await transfer.value
            XCTFail("Published after the original destination directory was replaced")
        } catch let error as HostDownloadToFileError {
            XCTAssertEqual(error, .hostError(kind: .other))
        }
        XCTAssertEqual(try FileManager.default.contentsOfDirectory(atPath: retained), [])
        XCTAssertEqual(try FileManager.default.contentsOfDirectory(atPath: outside.path), [])
    }

    @MainActor
    func testCoreRemoteItemRetainsTailscaleResourceLoader() throws {
        let player = PlatformCoreAudioPlayer(requiresTailscale: { _ in true })
        let source = HostAudioSource(headers: [:], mimeType: nil, songId: "fixture", urlOrPath: "https://music.example.test/rest/stream.view?id=fixture")
        let item = try player.makeItem(source)
        let asset = try XCTUnwrap(item.asset as? AVURLAsset)
        XCTAssertEqual(asset.url.scheme, StreamingResourceLoader.scheme)
        XCTAssertEqual(StreamingResourceLoader.originalURL(from: asset.url)?.absoluteString, source.urlOrPath)
        XCTAssertTrue(asset.resourceLoader.delegate is StreamingResourceLoader)
    }

    @MainActor
    func testPhase3OfflineAndPlaybackRoundTripThroughPackagedQuickJS() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        let bytes = Data([0, 1, 2, 3, 254, 255])
        let server = try CoreDownloadFixture(body: bytes)
        defer { server.stop() }
        let fs = try makeCoreFileSystem(root)
        let paths = await fs.storagePaths()
        let databasePath = paths.databaseDir + "/unified-core.sqlite"
        var configuration = Configuration()
        configuration.maximumReaderCount = 1
        let writer = try DatabasePool(path: databasePath, configuration: configuration)
        let player = RecordingCorePlayer()
        let systemMedia = RecordingCoreMedia()
        let network = NetworkService(transport: { request, _ in
            let url = try XCTUnwrap(request.url)
            let body = #"{"subsonic-response":{"status":"ok","version":"1.16.1","type":"navidrome","openSubsonic":true}}"#
            return (Data(body.utf8), try XCTUnwrap(HTTPURLResponse(
                url: url, statusCode: 200, httpVersion: nil, headerFields: nil
            )))
        })
        let lifecycle = HostLifecycleAdapter { continuation in
            continuation.yield(.networkChanged(metered: false, online: true))
            return ObservationToken { continuation.finish() }
        }
        let host = NativeCoreHost(
            writer: writer, secureStorage: TestCoreSecureStorage(), lyrics: TestCoreHost(),
            network: network, fileSystem: fs, audioPlayer: HostAudioPlayerAdapter(backend: player),
            systemMedia: HostSystemMediaAdapter(session: systemMedia), lifecycle: lifecycle
        )
        let bridge = try CoreRuntimeBridge(host: host)
        defer { withExtendedLifetime(bridge) {} }
        let client = bridge.client
        let signedIn = try await client.session.signIn(.init(
            password: "fixture", primaryServerUrl: server.url, username: "listener"
        ))
        guard case .signedIn(let session) = signedIn else { return XCTFail("Expected a signed-in account") }
        XCTAssertEqual(session.account.username, "listener")

        let songID = "phase3-fixture"
        _ = try await client.library.querySongs(.init())
        _ = try await host.sqlExecute(.init(
            params: [.text(value: songID), .text(value: "Cached fixture"), .int(value: "50")],
            sql: "INSERT INTO songs(id, title, duration) VALUES (?, ?, ?)"
        ))
        let songs = try await client.library.querySongs(.init(search: "Cached fixture"))
        XCTAssertEqual(songs.map(\.id), [songID])
        XCTAssertEqual(songs.map(\.duration), [50])

        _ = try await client.offline.enqueue(.init(
            format: "flac", maxBitRate: nil, mimeType: "audio/flac", priority: .rpcExplicit, songId: songID
        ))
        let download = try await pollCore {
            let state = try await client.offline.getState()
            guard let entry = state.downloads.first(where: { $0.songId == songID }) else { return nil as OfflineDownloadEntry? }
            return entry.status == .completed || entry.status == .failed ? entry : nil
        }
        XCTAssertEqual(download.status, .completed, "Download error: \(String(describing: download.errorKind))")
        let result = try await client.offline.getCachedSong(.init(songId: songID))
        let cached = try XCTUnwrap(result)
        XCTAssertTrue(cached.localPath.hasPrefix(paths.downloadsDir + "/"))
        XCTAssertEqual(cached.sizeBytes, String(bytes.count))
        XCTAssertEqual(try Data(contentsOf: URL(fileURLWithPath: cached.localPath)), bytes)
        XCTAssertEqual(try FileManager.default.contentsOfDirectory(atPath: paths.tempDir), [])

        // Leave a pending row in the old outbox schema and warm the pool reader before playback migrates it.
        _ = try await host.sqlTransaction(.init(statements: [
            .init(params: [], sql: """
                CREATE TABLE playback_scrobble_queue (
                    primaryServerUrl TEXT NOT NULL, username TEXT NOT NULL, episodeId TEXT NOT NULL,
                    songId TEXT NOT NULL, startedAtMs INTEGER NOT NULL,
                    PRIMARY KEY (primaryServerUrl, username, episodeId)
                )
                """),
            .init(params: [.text(value: server.url), .text(value: songID)], sql: """
                INSERT INTO playback_scrobble_queue VALUES (?, 'listener', 'legacy-episode', ?, 1700000000000)
                """),
        ]))
        let legacy = try await host.sqlQuery(.init(params: [], sql: "SELECT episodeId FROM playback_scrobble_queue"))
        XCTAssertEqual(legacy.rows, [[.text(value: "legacy-episode")]])

        let song = QueueSong(
            album: "Fixture album", artist: "Fixture artist", duration: 50, id: songID,
            replayGain: .init(trackGain: -6, trackPeak: 0.9), streamUrl: "https://unused.example/track",
            title: "Cached fixture"
        )
        _ = try await client.queue.setContextQueue(.init(autoplay: false, currentIndex: 0, songs: [song]))
        try await client.playback.setReplayGainConfig(.init(defaultGainDb: -9, mode: .track, preAmpDb: 0))
        _ = try await pollCore {
            let streaming = await player.isObserving
            return streaming && systemMedia.handler != nil ? true : nil
        }
        try await client.playback.play(.init(songId: songID))
        let playing = try await pollCore {
            let state = try await client.playback.getState()
            return state.status == .playing && state.clockAnchor != nil ? state : nil
        }
        let loaded = await player.loaded
        let gain = await player.gain
        XCTAssertEqual(loaded?.source.urlOrPath, cached.localPath)
        XCTAssertEqual(gain, pow(10, -6.0 / 20), accuracy: 0.000_001)
        XCTAssertEqual(playing.effectiveGain, gain)
        XCTAssertEqual(playing.sourceMode, .localFile)
        XCTAssertEqual(playing.clockAnchor?.baseTimeSec, 2.5)
        XCTAssertEqual(playing.clockAnchor?.anchorMonotonicMs, "2000")
        let generation = try XCTUnwrap(loaded?.loadGeneration)
        await player.emit(.ended(loadGeneration: generation - 1))
        await player.emit(.error(kind: .network, loadGeneration: generation - 1))
        await player.emit(.clockAnchor(anchor: .init(
            anchorMonotonicMs: "3000", baseTimeSec: 3, isPlaying: true, outputLatencyMs: 0, rate: 1
        ), loadGeneration: generation))
        let afterStaleEvents = try await pollCore {
            let state = try await client.playback.getState()
            return state.clockAnchor?.anchorMonotonicMs == "3000" ? state : nil
        }
        XCTAssertEqual(afterStaleEvents.status, .playing)
        XCTAssertEqual(afterStaleEvents.currentSong?.id, songID)

        XCTAssertEqual(systemMedia.info?.title, song.title)
        XCTAssertEqual(systemMedia.state, .playing)
        XCTAssertEqual(systemMedia.handler?(.pause), .success)
        _ = try await pollCore {
            let state = try await client.playback.getState()
            return state.status == .paused && systemMedia.state == .paused ? state : nil
        }
        let pauses = await player.pauses
        XCTAssertEqual(pauses, 1)

        // The core still holds the cache index entry when its on-disk file is replaced.
        // This exercises containment through Offline.getCachedSong and the reverse exists RPC.
        let outside = root.appendingPathComponent("outside.flac")
        try bytes.write(to: outside)
        try FileManager.default.removeItem(atPath: cached.localPath)
        try FileManager.default.createSymbolicLink(atPath: cached.localPath, withDestinationPath: outside.path)
        do {
            _ = try await client.offline.getCachedSong(.init(songId: songID))
            XCTFail("QuickJS read an outside file through the native cache port")
        } catch let error as OfflineGetCachedSongError {
            XCTAssertEqual(error, .offlineError(kind: .storage))
        }
        try await bridge.shutdown()
        let outbox = try await host.sqlQuery(.init(params: [], sql: """
            SELECT outcome, attempts FROM playback_scrobble_queue WHERE episodeId = 'legacy-episode'
            """))
        XCTAssertEqual(outbox.rows, [[.text(value: "acknowledged"), .int(value: "1")]])
        XCTAssertNil(systemMedia.handler)
        XCTAssertNil(systemMedia.info)
        let stops = await player.stops
        XCTAssertGreaterThan(stops, 0)
        let reader = try DatabaseQueue(path: databasePath)
        let recordCount = try await reader.read { db in
            try Int.fetchOne(db, sql: "SELECT COUNT(*) FROM playback_persisted_state")
        }
        XCTAssertEqual(recordCount, 1)
        let savedSession = try await host.secureGet(.init(key: "session.state.v1"))
        XCTAssertNotNil(savedSession)
        try await bridge.shutdown()
        let reopened = try CoreRuntimeBridge(host: host)
        guard case .signedIn = try await reopened.client.session.getState() else {
            return XCTFail("Shutdown did not preserve the sign-in record")
        }
        try await reopened.shutdown()
        XCTAssertEqual(try Data(contentsOf: outside), bytes)
    }

    #if os(macOS)
    @MainActor
    func testApplePlayerStoreThroughPackagedCore() async throws {
        let fixture = try await AppleCoreStoreFixture()
        let player = fixture.app.player
        player.start()
        _ = try await pollCore { await fixture.backend.isObserving ? true : nil }
        fixture.app.settings.update {
            $0.replayGain.enabled = true
        }
        player.setCoreReplayGain(fixture.app.settings.settings.replayGain)
        let song = Song(id: "song-one", title: "First", duration: 50, replayGain: .init(trackGain: -6))
        player.play([song, Song(id: "song-two", title: "Second")])
        _ = try await pollCore {
            player.localSong?.id == song.id && player.localIsPlaying && abs(player.localClock.position - 2.49) < 0.001 ? true : nil
        }
        XCTAssertEqual(player.queue.upNext.map(\.song.id), ["song-two"])
        let gain = await fixture.backend.gain
        XCTAssertEqual(gain, pow(10, -6.0 / 20), accuracy: 0.000_001)
        player.enqueue([Song(id: "manual", title: "Manual")], position: .next)
        let entry = try await pollCore { player.queue.userQueue.first }
        XCTAssertEqual(entry.song.id, "manual")
        player.remove(entries: [entry])
        player.setRepeatMode(.all)
        player.setVolume(0.5)
        player.pause()
        player.seek(to: 12)
        player.setSleepTimer(minutes: 2)
        _ = try await pollCore {
            let timer: Bool
            if case .countdown = player.sleepTimer { timer = true } else { timer = false }
            return !player.localIsPlaying && player.localClock.position == 12 && player.localVolume == 0.5 &&
                player.repeatMode == .all && player.queue.userQueue.isEmpty && timer ? true : nil
        }
        player.cancelSleepTimer()
        _ = try await pollCore { player.sleepTimer == .off ? true : nil }
        player.clearAll()
        _ = try await pollCore {
            let queue = try await fixture.client.queue.getState()
            let playback = try await fixture.client.playback.getState()
            return queue.contextQueue.songs.isEmpty && playback.status == .idle ? true : nil
        }
        let restored = try await fixture.client.playback.restorePersistedState()
        XCTAssertNil(restored.currentSong)
        player.stopCoreObservation()
        try await fixture.shutdown()
    }

    @MainActor
    func testPlaybackMirrorYieldsToLiveIdleAfterRelaunch() async throws {
        let fixture = try await AppleCoreStoreFixture()
        let preferences = fixture.fixture.preferences
        let player = fixture.app.player
        player.play([Song(id: "song-one", title: "First"), Song(id: "song-two", title: "Second")])
        let snapshot = try await pollCore {
            preferences.getJSON(PlayerStore.displayCacheKey, as: PlaybackDisplaySnapshot.self)
        }
        XCTAssertEqual(snapshot.song.id, "song-one")
        XCTAssertEqual(snapshot.contextSongs.map(\.id), ["song-one", "song-two"])
        XCTAssertEqual(snapshot.song.streamUrl, "aonsoku-media://stream?id=song-one")

        try await fixture.client.playback.stop()
        _ = try await pollCore {
            player.localSong == nil && preferences.getString(PlayerStore.displayCacheKey) == nil ? true : nil
        }
        try await fixture.client.playback.clear()
        player.stopCoreObservation()
        try preferences.setJSON(snapshot, for: PlayerStore.displayCacheKey)

        let relaunched = fixture.fixture.relaunch()
        relaunched.start()
        XCTAssertEqual(relaunched.player.localSong?.id, "song-one")
        XCTAssertEqual(relaunched.player.localQueue.upNext.map(\.song.id), ["song-two"])
        XCTAssertFalse(relaunched.player.localIsPlaying)

        try await relaunched.waitForAccountTransition()
        _ = try await pollCore {
            relaunched.player.localSong == nil && relaunched.player.localQueue == .empty &&
                preferences.getString(PlayerStore.displayCacheKey) == nil ? true : nil
        }
        XCTAssertEqual(relaunched.player.localClock.position(), 0)
        XCTAssertFalse(relaunched.player.localIsPlaying)
        relaunched.player.stopCoreObservation()
        try await fixture.shutdown()
    }

    @MainActor
    func testAppleDownloadsStoreThroughPackagedCore() async throws {
        let gate = CoreDownloadGate()
        let bytes = Data([0, 1, 2, 3, 254, 255])
        let server = try CoreDownloadFixture(body: bytes, gate: gate)
        defer { server.stop() }
        let fixture = try await AppleCoreStoreFixture(serverURL: server.url)
        let downloads = fixture.app.downloads
        fixture.app.settings.update { $0.cache.lruQuota = 1024 }
        downloads.start()
        await downloads.download(songs: [Song(id: "song-one", title: "First")])
        _ = try await pollCore { gate.hasRequest && downloads.activeDownloads.songIds == ["song-one"] ? true : nil }
        gate.release()
        _ = try await pollCore { downloads.state(ofSong: "song-one").isCached ? true : nil }
        XCTAssertEqual(downloads.usage.explicit.sizeBytes, Int64(bytes.count))
        let downloaded = await downloads.downloadedSongs()
        XCTAssertEqual(downloaded.map(\.id), ["song-one"])
        await downloads.download(songs: [Song(id: "song-two", title: "Second")])
        _ = try await pollCore { gate.hasRequest && downloads.activeDownloads.activeCount == 1 ? true : nil }
        downloads.cancelAll()
        _ = try await pollCore {
            let state = try await fixture.client.offline.getState()
            return state.downloads.contains { $0.songId == "song-two" && $0.status == .cancelled } &&
                downloads.activeDownloads.activeCount == 0 ? true : nil
        }
        gate.release()
        await downloads.clear(source: .explicit)
        _ = try await pollCore { downloads.usage.explicit.count == 0 ? true : nil }
        downloads.stop()
        try await fixture.shutdown()
    }

    @MainActor
    func testAppleCoordinationStoreThroughPackagedCore() async throws {
        let socket = ScriptedCoreSocket()
        let fixture = try await AppleCoreStoreFixture(socket: socket)
        let coordination = fixture.app.coordination
        let player = fixture.app.player
        player.start()
        coordination.start()
        try await coordination.connect(serverUrl: "https://coordination.test", identityUrl: "https://music.test",
                                       deviceName: "Apple fixture")
        _ = try await pollCore {
            let ready = await socket.sent("request_snapshots")
            return coordination.state.isConnected && ready ? true : nil
        }
        player.play(song: Song(id: "song-one", title: "First"))
        _ = try await pollCore { await socket.sent("snapshot") ? true : nil }
        let bridge = try await fixture.fixture.services.coreBridge()
        fixture.unreachableHosts.update { $0.insert("music.test") }
        try await fixture.app.updateServerUrls(primaryUrl: "https://music.test", fallbackUrl: "https://fallback.test")
        XCTAssertEqual(fixture.app.session.account?.activeUrl, "https://fallback.test")
        let updatedBridge = try await fixture.fixture.services.coreBridge()
        XCTAssertTrue(bridge === updatedBridge)
        XCTAssertTrue(coordination.state.isConnected)
        try await socket.push("command", fields: [
            "expectedGeneration": 1, "sourceDeviceId": "peer", "command": ["type": "pause"],
        ])
        _ = try await pollCore {
            let acknowledged = await socket.sent("command_ack")
            return acknowledged && !player.localIsPlaying ? true : nil
        }

        let snapshot: [String: Any] = [
            "sessionId": "remote-session", "logicalPlaybackSessionId": "remote-episode", "mediaKind": "song",
            "songId": "song-two", "progressSeconds": 7, "durationSeconds": 50, "isPlaying": false,
            "sampledAt": Date().timeIntervalSince1970, "contextQueue": ["song-two"], "contextIndex": 0,
            "sourceId": NSNull(), "sourceName": NSNull(), "userQueue": [], "inUserQueue": false, "restorePrevious": [],
            "shuffle": false, "repeat": "off", "volume": NSNull(), "accumulatedPlaySeconds": 2,
            "historyWritten": false, "nowPlayingSent": false, "scrobbleSent": false,
        ]
        let seconds = Int(Date().timeIntervalSince1970)
        try await socket.push("devices_changed", fields: ["devices": [[
            "id": "peer", "name": "Other device", "platform": "test", "clientVersion": NSNull(),
            "capabilities": 15, "createdAt": "", "lastOnlineAt": NSNull(), "revokedAt": NSNull(),
            "historySyncCursor": 0, "legacyHistoryImported": false,
        ]]])
        try await socket.push("snapshot_projection", fields: [
            "deviceId": "peer", "sessionId": "remote-session", "generation": 3, "snapshotRevision": 4,
            "isOnline": true, "lastConfirmedAt": seconds, "snapshot": snapshot,
        ])
        _ = try await pollCore { coordination.groups.live.first?.song?.id == "song-two" ? true : nil }
        coordination.control(deviceId: "peer")
        XCTAssertEqual(coordination.remoteNowPlaying?.song?.id, "song-two")
        let waitingSnapshot: [String: Any] = [
            "sessionId": "remote-session", "logicalPlaybackSessionId": "remote-episode", "mediaKind": "song",
            "songId": "song-two", "progressSeconds": 7, "durationSeconds": 50, "isPlaying": true, "isWaiting": true,
            "sampledAt": Date().timeIntervalSince1970, "contextQueue": ["song-two"], "contextIndex": 0,
            "sourceId": NSNull(), "sourceName": NSNull(), "userQueue": [], "inUserQueue": false, "restorePrevious": [],
            "shuffle": false, "repeat": "off", "volume": NSNull(), "accumulatedPlaySeconds": 2,
            "historyWritten": false, "nowPlayingSent": false, "scrobbleSent": false,
        ]
        try await socket.push("snapshot_projection", fields: [
            "deviceId": "peer", "sessionId": "remote-session", "generation": 3, "snapshotRevision": 5,
            "isOnline": true, "lastConfirmedAt": seconds, "snapshot": waitingSnapshot,
        ])
        _ = try await pollCore { coordination.remoteNowPlaying?.clock.rate == 0 ? true : nil }
        XCTAssertEqual(coordination.remoteNowPlaying?.clock.rate, 0)
        try await coordination.send(.pause)
        await coordination.continueHere(from: "peer")
        _ = try await pollCore { await socket.sent("handoff_candidate_request") ? true : nil }
        try await socket.push("handoff_candidate", fields: [
            "sourceDeviceId": "peer", "sessionId": "remote-session", "transactionId": "handoff-fixture",
            "generation": 3, "snapshotRevision": 4, "deadline": seconds + 15, "serverTime": seconds, "snapshot": snapshot,
        ])
        _ = try await pollCore { await socket.sent("target_ready") ? true : nil }
        try await socket.push("handoff_committed", fields: [
            "transactionId": "handoff-fixture", "newGeneration": 4, "snapshot": snapshot,
        ])
        let exported = try await pollCore {
            guard coordination.handoffStatus == .idle, player.localSong?.id == "song-two",
                  let snapshot = try await fixture.client.playback.exportHandoffSnapshot(),
                  snapshot.generation == 4 else { return nil as PlaybackSnapshot? }
            return snapshot
        }
        XCTAssertNil(coordination.remoteNowPlaying)
        XCTAssertEqual(exported.logicalPlaybackSessionId, "remote-episode")
        coordination.stop()
        player.stopCoreObservation()
        try await fixture.shutdown()
    }

    @MainActor
    func testCoreSignOutClearsPlaybackAndSignInRetriesTransientFailure() async throws {
        let fixture = try await AppleCoreStoreFixture()
        let app = fixture.app
        app.player.play(song: Song(id: "song-one", title: "First"))
        _ = try await pollCore { app.player.localSong?.id == "song-one" ? true : nil }
        try await fixture.client.playback.pause()

        await fixture.storage.failNextSignOut()
        app.signOut()
        XCTAssertFalse(app.session.isSignedIn)
        try await app.signIn(serverUrl: "https://music.test", fallbackUrl: nil, username: "fixture", password: "secret")
        let failures = await fixture.storage.failedSignOuts
        XCTAssertEqual(failures, 1)
        XCTAssertTrue(app.isActive)
        let bridge = try await fixture.fixture.services.coreBridge()
        let restored = try await bridge.client.playback.restorePersistedState()
        let queue = try await bridge.client.queue.getState()
        XCTAssertNil(restored.currentSong)
        XCTAssertTrue(queue.contextQueue.songs.isEmpty)
        try await fixture.shutdown()
    }
    #endif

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

    func testPlatformCoreAudioPlayerStalledTailPolicy() {
        var tracker = QueueEndOfStreamTracker()
        XCTAssertTrue(PlatformCoreAudioPlayer.shouldFinishStalledTail(
            tracker: &tracker,
            isWaiting: true,
            bufferIsEmpty: true,
            position: 179.2,
            duration: 180,
            bufferedEnd: 179.4
        ))
        XCTAssertFalse(PlatformCoreAudioPlayer.shouldFinishStalledTail(
            tracker: &tracker,
            isWaiting: true,
            bufferIsEmpty: true,
            position: 45,
            duration: 180,
            bufferedEnd: 50
        ))
        let start = Date()
        XCTAssertFalse(PlatformCoreAudioPlayer.shouldFinishStalledTail(
            tracker: &tracker,
            now: start,
            isWaiting: true,
            bufferIsEmpty: true,
            position: 179.2,
            duration: 180,
            bufferedEnd: 0
        ))
        XCTAssertTrue(PlatformCoreAudioPlayer.shouldFinishStalledTail(
            tracker: &tracker,
            now: start.addingTimeInterval(3),
            isWaiting: true,
            bufferIsEmpty: true,
            position: 179.2,
            duration: 180,
            bufferedEnd: 0
        ))
    }
}

private actor TestCoreHost: CoreRuntimeBridge.HostServices {
    private(set) var requests: [HostHttpRequest] = []
    private(set) var writes: [HostLyricsSaveCachedTextPayload] = []

    func cancelDownload(_ payload: HostCancelDownloadPayload) async throws { throw HostCancelDownloadError.hostError(kind: .other) }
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

#if os(macOS)
private func coreSubsonicResponse(_ url: URL, fields: String) throws -> (Data, URLResponse) {
    let extraFields = fields.isEmpty ? "" : "," + fields
    return (
        Data(#"{"subsonic-response":{"status":"ok","version":"1.16.1"\#(extraFields)}}"#.utf8),
        try XCTUnwrap(HTTPURLResponse(url: url, statusCode: 200, httpVersion: nil, headerFields: nil))
    )
}
#endif

actor TestCoreSecureStorage: CoreSecureStorage {
    private var values: [String: String] = [:]
    private var shouldFailSignOut = false
    private(set) var failedSignOuts = 0

    func get(_ key: String) -> String? { values[key] }
    func set(_ value: String, for key: String) throws {
        if shouldFailSignOut, key == CoreSessionRecord.key, value.contains(#""_tag":"signedOut""#) {
            shouldFailSignOut = false
            failedSignOuts += 1
            throw CoreHostFailure(.other)
        }
        values[key] = value
    }
    func delete(_ key: String) { values.removeValue(forKey: key) }
    func failNextSignOut() { shouldFailSignOut = true }
}


private func makeCoreFileSystem(_ root: URL) throws -> HostFileSystemAdapter {
    try HostFileSystemAdapter(
        cacheDir: root.appendingPathComponent("cache"), downloadsDir: root.appendingPathComponent("downloads"),
        tempDir: root.appendingPathComponent("temp"), databaseDir: root.appendingPathComponent("db")
    )
}

@MainActor
private func pollCore<T>(_ read: () async throws -> T?) async throws -> T {
    let clock = ContinuousClock()
    let deadline = clock.now.advanced(by: .seconds(5))
    while clock.now < deadline {
        if let value = try await read() { return value }
        try await Task.sleep(for: .milliseconds(10))
    }
    throw URLError(.timedOut)
}

private actor RecordingCorePlayer: CoreAudioPlayerBackend {
    private var stream: AsyncThrowingStream<HostAudioPlayerEvent, Error>.Continuation?
    var isObserving: Bool { stream != nil }
    private(set) var loaded: HostAudioLoadRequest?
    private(set) var gain = 1.0
    private(set) var pauses = 0
    private(set) var stops = 0

    func load(_ request: HostAudioLoadRequest) {
        loaded = request
        stream?.yield(.stateChanged(durationSec: 50, loadGeneration: request.loadGeneration, status: request.autoplay ? .playing : .paused))
        stream?.yield(.clockAnchor(anchor: .init(
            anchorMonotonicMs: "2000", baseTimeSec: 2.5, isPlaying: request.autoplay,
            outputLatencyMs: 10, rate: request.autoplay ? 1 : 0
        ), loadGeneration: request.loadGeneration))
    }

    func preloadNext(_ request: HostAudioPreloadRequest) {}
    func play() {}

    func pause() {
        pauses += 1
        if let loaded { emit(.stateChanged(durationSec: 50, loadGeneration: loaded.loadGeneration, status: .paused)) }
    }

    func seek(_ request: HostAudioSeekRequest) {}
    func stop() { stops += 1 }
    func emit(_ event: HostAudioPlayerEvent) { stream?.yield(event) }
    func setGain(_ request: HostAudioGainRequest) { gain = request.linearGain }

    func events() -> AsyncThrowingStream<HostAudioPlayerEvent, Error> {
        let (events, continuation) = AsyncThrowingStream<HostAudioPlayerEvent, Error>.makeStream()
        stream = continuation
        return events
    }
}

private final class RecordingCoreMedia: SystemMediaSession, @unchecked Sendable {
    private let lock = NSLock()
    private var currentHandler: SystemMediaCommandHandler?
    var handler: SystemMediaCommandHandler? { lock.withLock { currentHandler } }
    private(set) var info: SystemNowPlayingInfo?
    private(set) var state: SystemPlaybackState = .stopped

    func publish(_ info: SystemNowPlayingInfo?, state: SystemPlaybackState) {
        self.info = info
        self.state = state
    }

    func startReceivingCommands(_ handler: @escaping SystemMediaCommandHandler) -> ObservationToken {
        lock.withLock { currentHandler = handler }
        return ObservationToken { self.lock.withLock { self.currentHandler = nil } }
    }

    func setLikeActive(_ active: Bool) {}
}

private final class CoreDownloadGate: @unchecked Sendable {
    private let lock = NSLock()
    private var action: (@Sendable () -> Void)?
    var hasRequest: Bool { lock.withLock { action != nil } }

    func hold(_ response: @escaping @Sendable () -> Void) {
        lock.withLock { action = response }
    }

    func release() {
        let send = lock.withLock {
            let send = action
            action = nil
            return send
        }
        send?()
    }
}

private final class CoreDownloadFixture: Sendable {
    private let listener: NWListener
    let url: String

    init(body: Data, contentType: String = "audio/flac", gate: CoreDownloadGate? = nil) throws {
        let queue = DispatchQueue(label: "aonsoku.tests.core-download")
        let parameters = NWParameters.tcp
        parameters.requiredLocalEndpoint = .hostPort(host: .ipv4(.loopback), port: .any)
        listener = try NWListener(using: parameters)
        let ready = DispatchSemaphore(value: 0)
        listener.stateUpdateHandler = { state in
            if case .ready = state { ready.signal() }
            if case .failed = state { ready.signal() }
        }
        listener.newConnectionHandler = { connection in
            connection.start(queue: queue)
            connection.receive(minimumIncompleteLength: 1, maximumLength: 32_768) { request, _, _, _ in
                guard let request, String(decoding: request, as: UTF8.self).hasPrefix("GET /rest/stream.view?") else {
                    connection.cancel()
                    return
                }
                let send: @Sendable () -> Void = {
                    var response = Data("HTTP/1.1 200 OK\r\nContent-Type: \(contentType)\r\nContent-Length: \(body.count)\r\nConnection: close\r\n\r\n".utf8)
                    response.append(body)
                    connection.send(content: response, completion: .contentProcessed { _ in connection.cancel() })
                }
                if let gate { gate.hold(send) } else { send() }
            }
        }
        listener.start(queue: queue)
        guard ready.wait(timeout: .now() + 3) == .success, let port = listener.port else {
            listener.cancel()
            throw URLError(.cannotConnectToHost)
        }
        url = "http://127.0.0.1:\(port.rawValue)"
    }

    func request(_ path: String) -> HostDownloadRequest {
        .init(destPath: path, request: .init(
            body: nil, headers: [:], idempotent: true, method: "GET", timeoutMs: 10_000,
            url: url + "/rest/stream.view?id=fixture"
        ))
    }

    func stop() { listener.cancel() }
}


#if os(macOS)
@MainActor
final class AppleCoreStoreFixture {
    let fixture: AppModelFixture
    let client: CoreRpcClient
    fileprivate let backend = RecordingCorePlayer()
    fileprivate let storage = TestCoreSecureStorage()
    fileprivate let unreachableHosts = LockedTestBox<Set<String>>([])
    private let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    var app: AppModel { fixture.model }

    init(serverURL: String = "https://music.test", socket: ScriptedCoreSocket = ScriptedCoreSocket()) async throws {
        let fileSystem = try makeCoreFileSystem(root)
        let network = NetworkService(transport: { [unreachableHosts] request, _ in
            let url = try XCTUnwrap(request.url)
            if unreachableHosts.read({ $0.contains(url.host ?? "") }) {
                throw URLError(.cannotConnectToHost)
            }
            let body: String
            switch url.path {
            case "/v1/auth/challenge": body = #"{"challengeId":"challenge"}"#
            case "/v1/auth/register":
                body = #"{"accessToken":"access","refreshToken":"refresh","expiresIn":3600,"deviceId":"apple","accountId":"account"}"#
            case "/v1/auth/ws-ticket": body = #"{"ticket":"fixture-ticket"}"#
            default:
                return try coreSubsonicResponse(url, fields: #""type":"navidrome","openSubsonic":true"#)
            }
            return (Data(body.utf8), try XCTUnwrap(HTTPURLResponse(url: url, statusCode: 200, httpVersion: nil, headerFields: nil)))
        })
        let host = NativeCoreHost(writer: try DatabaseQueue(), secureStorage: storage,
            lyrics: TestCoreHost(), network: network, fileSystem: fileSystem,
            audioPlayer: HostAudioPlayerAdapter(backend: backend),
            systemMedia: HostSystemMediaAdapter(session: RecordingCoreMedia()),
            lifecycle: HostLifecycleAdapter { continuation in
                continuation.yield(.networkChanged(metered: false, online: true))
                return ObservationToken { continuation.finish() }
            }, sockets: socket)
        fixture = try AppModelFixture(account: nil, isolateStorage: true, makeBridge: { try CoreRuntimeBridge(host: host) })
        client = try await fixture.services.coreBridge().client
        _ = try await client.session.signIn(.init(password: "secret", primaryServerUrl: serverURL, username: "fixture"))
        _ = try await client.library.querySongs(.init(limit: 0))
        _ = try await host.sqlExecute(.init(params: [], sql: """
            INSERT INTO songs (id, title, duration) VALUES ('song-one', 'First', 50), ('song-two', 'Second', 50)
            """))
        app.start()
        try await app.waitForAccountTransition()
    }

    func shutdown() async throws {
        try await fixture.services.shutdownCoreBridge()
        try FileManager.default.removeItem(at: root)
    }
}

actor ScriptedCoreSocket: CoreWebSocketBackend {
    private var continuation: AsyncStream<HostWebSocketEvent>.Continuation?
    private var frames: [String] = []

    func wsConnect(_ payload: HostWebSocketRequest,
                   emit: @escaping @Sendable ([HostWebSocketEvent]) async throws -> Void) async throws {
        let (stream, continuation) = AsyncStream<HostWebSocketEvent>.makeStream()
        self.continuation = continuation
        defer { self.continuation = nil }
        try await emit([.rpcOpen(connectionId: "test-socket")])
        for await event in stream { try await emit([event]) }
    }

    func wsSend(_ payload: HostWsSendPayload) throws {
        let object = try XCTUnwrap(JSONSerialization.jsonObject(with: Data(payload.payload.utf8)) as? [String: Any])
        let type = try XCTUnwrap(object["type"] as? String)
        frames.append(type)
        if type == "hello" {
            try push("welcome", fields: ["deviceId": "apple", "serverProtocolVersion": 1])
        } else if type == "command" {
            try push("command_ack", fields: ["messageId": try XCTUnwrap(object["messageId"]), "result": ["status": "ok"]])
        }
    }

    func wsClose(_ payload: HostWsClosePayload) { continuation?.finish() }
    func sent(_ type: String) -> Bool { frames.contains(type) }

    func push(_ type: String, fields: sending [String: Any]) throws {
        var object = fields
        object["type"] = type
        object["version"] = 1
        if object["messageId"] == nil { object["messageId"] = UUID().uuidString }
        let data = try JSONSerialization.data(withJSONObject: object)
        continuation?.yield(.message(payload: String(decoding: data, as: UTF8.self)))
    }
}
#endif
