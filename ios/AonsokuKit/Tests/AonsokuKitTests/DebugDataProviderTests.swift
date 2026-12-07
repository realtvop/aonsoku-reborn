import AVFoundation
import XCTest
@testable import AonsokuKit

@MainActor
final class DebugDataProviderTests: XCTestCase {
    #if os(macOS)
    func testCoreSnapshotAndTransportUseTheAdmittedPlayer() async throws {
        let fixture = try await AppleCoreStoreFixture()
        addTeardownBlock { try await fixture.shutdown() }
        let player = fixture.app.player
        let provider = DebugDataProvider(audioService: player.audio, player: player, session: fixture.app.session)
        player.start()
        player.play([Song(id: "song-one", title: "First"), Song(id: "song-two", title: "Second")])
        let playing = await waitForPlayerStoreTest(timeout: .seconds(2)) {
            provider.audioSnapshot()?.status == "playing" && provider.audioSnapshot()?.queue.count == 2
        }
        XCTAssertTrue(playing)
        player.enqueue([Song(id: "manual", title: "Manual")], position: .next)
        player.setRepeatMode(.all)
        let projectedQueue = await waitForPlayerStoreTest(timeout: .seconds(2)) {
            provider.audioSnapshot()?.repeatMode == "all" && provider.audioSnapshot()?.userQueue.first?.id == "manual"
        }
        XCTAssertTrue(projectedQueue)
        let snapshot = try XCTUnwrap(provider.audioSnapshot())
        XCTAssertEqual(snapshot.title, "First")
        XCTAssertTrue(snapshot.isPlaying)
        XCTAssertGreaterThan(snapshot.currentTime, 0)
        XCTAssertEqual(snapshot.duration, 50)
        XCTAssertEqual(snapshot.queue.map(\.id), ["song-one", "song-two"])
        XCTAssertEqual(snapshot.queue.map(\.isCurrent), [true, false])
        XCTAssertEqual(snapshot.sourceKind, "stream")
        XCTAssertEqual(provider.connectionSnapshot()?.serverUrl, "https://music.test")
        XCTAssertEqual(provider.connectionSnapshot()?.username, "fixture")

        provider.playPause()
        let paused = await waitForPlayerStoreTest(timeout: .seconds(2)) { provider.audioSnapshot()?.status == "paused" }
        XCTAssertTrue(paused)
        provider.skipNext()
        let next = await waitForPlayerStoreTest(timeout: .seconds(2)) { provider.audioSnapshot()?.title == "Manual" }
        XCTAssertTrue(next)
        provider.skipPrevious()
        let previous = await waitForPlayerStoreTest(timeout: .seconds(2)) { provider.audioSnapshot()?.title == "First" }
        XCTAssertTrue(previous)
        player.stopCoreObservation()
    }
    #endif

    func testIdleSnapshotReportsNoSourceAndEmptyBuffer() throws {
        let database = try TemporaryDatabase()
        let audio = AudioService(
            databaseManager: database.manager,
            scrobbleBuffer: makeIsolatedScrobbleBuffer(),
            scrobbleSubmitter: makeIsolatedScrobbleSubmitter()
        )
        defer { audio.shutdown() }

        let snapshot = try XCTUnwrap(DebugDataProvider(audioService: audio).audioSnapshot())
        XCTAssertNil(snapshot.sourceKind)
        XCTAssertTrue(snapshot.bufferEmpty)
        XCTAssertFalse(snapshot.likelyToKeepUp)
        XCTAssertEqual(snapshot.recoveryState, "idle")
    }

    func testCachedFileReportsNativeFileSourceAndLiveBufferFlags() throws {
        let database = try TemporaryDatabase()
        let url = database.directory.appendingPathComponent("cached.wav")
        try makeSilentWAVData(duration: 10).write(to: url)
        let item = DebugTestItem(url: url, bufferEmpty: false, likelyToKeepUp: true)
        let player = DebugTestPlayer()
        let audio = AudioService(
            databaseManager: database.manager,
            scrobbleBuffer: makeIsolatedScrobbleBuffer(),
            scrobbleSubmitter: makeIsolatedScrobbleSubmitter(),
            playerItemFactory: { _ in item },
            playerFactory: { loaded in
                player.replaceCurrentItem(with: loaded)
                return player
            }
        )
        defer { audio.shutdown() }

        audio.load(AudioLoadRequest(
            source: .nativeFile(uri: url.absoluteString, songId: "song-1"),
            metadata: AudioMetadata(title: "Cached", duration: 10)
        )) { result in
            if case .failure(let error) = result { XCTFail("\(error)") }
        }

        let snapshot = try XCTUnwrap(DebugDataProvider(audioService: audio).audioSnapshot())
        XCTAssertEqual(snapshot.sourceKind, "native-file")
        XCTAssertFalse(snapshot.bufferEmpty)
        XCTAssertTrue(snapshot.likelyToKeepUp)
        XCTAssertEqual(snapshot.recoveryState, "idle")
    }

    func testStreamRecoveryAndBufferStateAreExposed() throws {
        let database = try TemporaryDatabase()
        let url = database.directory.appendingPathComponent("stream.wav")
        try makeSilentWAVData(duration: 10).write(to: url)
        let item = DebugTestItem(url: url, bufferEmpty: true, likelyToKeepUp: false)
        let player = DebugTestPlayer()
        let recovery = PlaybackRecoveryController { _, _ in DispatchWorkItem {} }
        let audio = AudioService(
            databaseManager: database.manager,
            scrobbleBuffer: makeIsolatedScrobbleBuffer(),
            scrobbleSubmitter: makeIsolatedScrobbleSubmitter(),
            recoveryController: recovery,
            playerItemFactory: { _ in item },
            playerFactory: { loaded in
                player.replaceCurrentItem(with: loaded)
                return player
            }
        )
        defer { audio.shutdown() }

        audio.load(AudioLoadRequest(
            source: .stream(url: url.absoluteString, songId: nil),
            metadata: AudioMetadata(title: "Stream", duration: 10)
        )) { result in
            if case .failure(let error) = result { XCTFail("\(error)") }
        }
        recovery.triggerRecovery(
            currentTime: CMTime(seconds: 3, preferredTimescale: 600),
            generation: 1,
            sourceKind: .stream
        )

        let snapshot = try XCTUnwrap(DebugDataProvider(audioService: audio).audioSnapshot())
        XCTAssertEqual(snapshot.sourceKind, "stream")
        XCTAssertTrue(snapshot.bufferEmpty)
        XCTAssertFalse(snapshot.likelyToKeepUp)
        XCTAssertEqual(snapshot.recoveryState, "level1 (attempt 1)")
    }
}

private final class DebugTestPlayer: AVPlayer {
    private var testItem: AVPlayerItem?
    override var currentItem: AVPlayerItem? { testItem }
    override func replaceCurrentItem(with item: AVPlayerItem?) { testItem = item }
    override func play() {}
}

private final class DebugTestItem: AVPlayerItem {
    private let empty: Bool
    private let keepUp: Bool

    init(url: URL, bufferEmpty: Bool, likelyToKeepUp: Bool) {
        self.empty = bufferEmpty
        self.keepUp = likelyToKeepUp
        super.init(asset: AVURLAsset(url: url), automaticallyLoadedAssetKeys: nil)
    }

    override var isPlaybackBufferEmpty: Bool { empty }
    override var isPlaybackLikelyToKeepUp: Bool { keepUp }
}
