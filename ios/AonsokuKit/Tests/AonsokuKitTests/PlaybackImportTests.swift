import XCTest
@testable import AonsokuKit

@MainActor
final class PlaybackImportTests: XCTestCase {
    func testDesktopQueueKeepsPlaybackAndShuffleState() throws {
        let first = makeSong("first").toDict()
        var current = makeSong("current").toDict()
        current["cachedFileUri"] = "file:///desktop-cache/current.mp3"
        current["song"] = ["replayGain": ["trackGain": -7.5]]
        let queued = makeSong("queued").toDict()
        let state = try desktopState([
            "contextQueue": ["songs": [first, current], "currentIndex": 1,
                             "sourceId": ["type": "album", "id": "album"], "sourceName": "Album"],
            "userQueue": [queued], "isInUserQueue": true, "loopState": "all", "currentTime": 23.5,
            "isShuffleActive": true, "originalContextSongs": [current, first], "originalUserSongs": [queued],
            "shuffleHistory": ["first", "current"], "shuffleStartHistory": ["first"],
        ])

        XCTAssertEqual(state.contextSongs.map(\.id), ["first", "current"])
        XCTAssertEqual(state.currentIndex, 1)
        XCTAssertEqual(state.userQueue.map(\.id), ["queued"])
        XCTAssertTrue(state.isInUserQueue)
        XCTAssertEqual(state.loopState, "all")
        XCTAssertTrue(state.isShuffleActive)
        XCTAssertEqual(state.originalContextSongs.map(\.id), ["current", "first"])
        XCTAssertEqual(state.originalUserSongs.map(\.id), ["queued"])
        XCTAssertEqual(state.shuffleHistory, ["first", "current"])
        XCTAssertEqual(state.shuffleStartHistory, ["first"])
        XCTAssertEqual(state.sourceId, QueueSourceId(type: "album", id: "album"))
        XCTAssertEqual(state.sourceName, "Album")
        XCTAssertEqual(state.currentTime, 23.5)
        XCTAssertNil(state.contextSongs.last?.cachedFileUri)
        XCTAssertEqual(state.contextSongs.last?.replayGain, AudioReplayGain(trackGain: -7.5))
    }

    func testDesktopQueueReplacesLocalURLsAndKeepsPortableOnes() throws {
        let reference = LibraryMediaReference(songID: "song", options: ["format": "mp3"]).urlString
        let local = ["file:///desktop-cache/song.mp3", "blob:https://desktop.test/123", ""]
        let portable = [reference, "http://media.test/song.mp3", "https://media.test/song.mp3"]
        let songs = (local + portable).map { ["id": "song", "streamUrl": $0] }
        let state = try desktopState(["contextQueue": ["songs": songs]])
        XCTAssertEqual(state.contextSongs.map(\.streamUrl),
                       Array(repeating: LibraryMediaReference(songID: "song").urlString, count: local.count)
                       + portable)
    }

    func testInvalidPositionAndIndexAreNormalized() throws {
        let songs = [makeSong("first", duration: 40).toDict(), makeSong("last", duration: 60).toDict()]
        for (index, position, expectedIndex) in [(-1, 40.0, 0), (99, 61.0, 1)] {
            let state = try desktopState([
                "contextQueue": ["songs": songs, "currentIndex": index],
                "currentTime": position, "isInUserQueue": true, "userQueue": [],
            ])
            XCTAssertEqual(state.currentIndex, expectedIndex)
            XCTAssertEqual(state.currentTime, 0)
            XCTAssertFalse(state.isInUserQueue)
        }
    }

    func testBadQueuesAreRejectedAndRendererQueueStartsAtZero() throws {
        for json in ["{", #"{"contextQueue":{"songs":[]}}"#, #"{"contextQueue":{"songs":["bad"]}}"#,
                     #"{"contextQueue":{"songs":[{"id":"song"},{}]}}"#] {
            XCTAssertNil(PlaybackPersistState(desktopPlayer: Data(json.utf8)))
        }
        let web = Data(#"{"contextQueue":{"songs":[{"id":"web"}]},"currentTime":42}"#.utf8)
        let state = try XCTUnwrap(PlaybackPersistState(webQueue: web))
        XCTAssertEqual(state.contextSongs.map(\.id), ["web"])
        XCTAssertEqual(state.currentTime, 0)
    }

    func testAdoptionRejectsEmptyAndActiveQueuesAndRestoresOnRelaunch() throws {
        let database = try TemporaryDatabase()
        let service = makeMigrationAudio(database: database)
        defer { service.shutdown() }
        let state = try desktopState([
            "contextQueue": ["songs": [makeSong("current").toDict()]],
            "userQueue": [makeSong("queued").toDict()], "currentTime": 42.5,
        ])
        var empty = state
        empty.contextSongs = []
        XCTAssertFalse(service.adoptPlaybackState(empty))
        XCTAssertNil(PlaybackStateRepository(db: database.manager.dbPool).load())

        XCTAssertTrue(service.adoptPlaybackState(state))
        var replacement = state
        replacement.currentTime = 99
        XCTAssertFalse(service.adoptPlaybackState(replacement))

        let relaunched = makeMigrationAudio(database: database)
        defer { relaunched.shutdown() }
        relaunched.start()
        for snapshot in [service.playbackSnapshot(), relaunched.playbackSnapshot()] {
            XCTAssertEqual(snapshot.state, .paused)
            XCTAssertEqual(snapshot.currentTime, 42.5, accuracy: 0.001)
            XCTAssertEqual(snapshot.queue?.currentSongId, "current")
            XCTAssertEqual(snapshot.queue?.userQueue.map(\.id), ["queued"])
        }
    }

    private func desktopState(_ json: [String: Any]) throws -> PlaybackPersistState {
        try XCTUnwrap(PlaybackPersistState(desktopPlayer: JSONSerialization.data(withJSONObject: json)))
    }
}

func makeMigrationAudio(database: TemporaryDatabase) -> AudioService {
    let storage = StorageLayout.macOS(root: database.directory)
    let preferences = PreferencesService(db: database.manager.dbPool)
    let downloads = NativeDownloadManager(
        sessionFactory: { URLSession(configuration: .ephemeral, delegate: $0, delegateQueue: nil) },
        credentialsProvider: { nil }, preferences: preferences, storage: storage
    )
    return AudioService(
        databaseManager: database.manager, storage: storage,
        sourceResolver: NativeSourceResolver(storage: storage, credentialsProvider: { nil }),
        downloadManager: downloads, scrobbleBuffer: makeIsolatedScrobbleBuffer(),
        scrobbleSubmitter: makeIsolatedScrobbleSubmitter(),
        artworkClient: HTTPClient { _ in throw URLError(.notConnectedToInternet) },
        systemMedia: DetachedSystemMedia()
    )
}
