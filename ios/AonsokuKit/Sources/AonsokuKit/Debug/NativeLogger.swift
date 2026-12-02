import Foundation

/// The ring buffer of native log entries the debug screens show.
public final class NativeLogger {
    public static let shared = NativeLogger()

    public struct Entry: Sendable {
        public let timestamp: Date
        public let level: Level
        public let message: String
        public let source: String

        public enum Level: String, CaseIterable, Sendable {
            case debug, info, warn, error
        }
    }

    private var buckets: [String: [Entry]] = [:]
    private let maxEntriesPerSource = 200
    private let queue = DispatchQueue(label: "com.aonsoku.NativeLogger")
    private let now: () -> Date

    init(now: @escaping () -> Date = Date.init) {
        self.now = now
    }

    func log(_ level: Entry.Level, _ message: String, source: String = "") {
        #if DEBUG
        if source == "NowPlayingArtwork" || source == "ImageCache" {
            print("[\(source)][\(level.rawValue)] \(message)")
        }
        #endif

        queue.async {
            let entry = Entry(
                timestamp: self.now(),
                level: level,
                message: message,
                source: source
            )
            let key = source.isEmpty ? "_default" : source
            var bucket = self.buckets[key] ?? []
            if bucket.count >= self.maxEntriesPerSource {
                bucket.removeFirst()
            }
            bucket.append(entry)
            self.buckets[key] = bucket
        }
    }

    public func debug(_ message: String, source: String = "") {
        log(.debug, message, source: source)
    }

    func info(_ message: String, source: String = "") {
        log(.info, message, source: source)
    }

    func warn(_ message: String, source: String = "") {
        log(.warn, message, source: source)
    }

    func error(_ message: String, source: String = "") {
        log(.error, message, source: source)
    }

    public func getEntries() -> [Entry] {
        queue.sync {
            buckets.values.flatMap { $0 }.sorted { $0.timestamp < $1.timestamp }
        }
    }

    public func clear() {
        queue.async { self.buckets.removeAll() }
    }
}
