import Foundation
@testable import AonsokuKit

func makeSong(_ id: String, duration: Double = 180) -> QueueSong {
    QueueSong(
        id: id,
        title: "Song \(id)",
        artist: "Artist",
        album: "Album",
        duration: duration,
        streamUrl: "https://example.test/stream/\(id)"
    )
}

final class TemporaryDatabase {
    let directory: URL
    let manager: DatabaseManager

    init() throws {
        directory = FileManager.default.temporaryDirectory
            .appendingPathComponent("aonsoku-ios-tests-\(UUID().uuidString)")
        try FileManager.default.createDirectory(
            at: directory,
            withIntermediateDirectories: true
        )
        manager = try DatabaseManager(
            path: directory.appendingPathComponent("library.sqlite").path
        )
    }

    deinit {
        try? manager.dbPool.close()
        try? FileManager.default.removeItem(at: directory)
    }
}

final class LockedTestBox<Value>: @unchecked Sendable {
    private let lock = NSLock()
    private var value: Value

    init(_ value: Value) {
        self.value = value
    }

    func read<T>(_ body: (Value) -> T) -> T {
        lock.lock()
        defer { lock.unlock() }
        return body(value)
    }

    func update(_ body: (inout Value) -> Void) {
        lock.lock()
        body(&value)
        lock.unlock()
    }
}

func makeIsolatedScrobbleBuffer() -> NativeScrobbleBuffer {
    NativeScrobbleBuffer(store: IsolatedScrobbleEntryStore())
}

func makeIsolatedScrobbleSubmitter() -> NativeScrobbleSubmitter {
    NativeScrobbleSubmitter(
        credentialsProvider: { nil },
        request: { _, _, _, _ in false }
    )
}

private final class IsolatedScrobbleEntryStore: ScrobbleEntryStore {
    func load() -> [ScrobbleEntry] { [] }
    func save(_: [ScrobbleEntry]) {}
}
