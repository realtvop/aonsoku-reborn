import AonsokuCoreGenerated
import Foundation
import Perception

/// Songs the user listened to, newest first (web `player_history`).
///
/// A song is recorded when playback moves to another song after at least
/// ten seconds of accumulated local playback. Nothing is recorded while
/// controlling another device.
///
/// The core keeps the listens in the account's storage (erased with the
/// account) and syncs them over coordination when the server supports it;
/// this store mirrors them. What the device kept before, or took over from
/// the desktop app, waits in the native play history until the account's
/// stores start, and then joins the core's.
@MainActor
@Perceptible
public final class ListeningHistoryStore {
    public private(set) var songs: [Song] = []

    /// Listens kept, on every device of the account; from
    /// `HistorySettings.maxSize`.
    @PerceptionIgnored public private(set) var limit = HistorySettings().maxSize
    /// Called when another device changed the limit.
    @PerceptionIgnored var onLimitChange: (@MainActor (Int) -> Void)?

    @PerceptionIgnored private let preferences: PreferencesService
    @PerceptionIgnored private let coreCoordination: @Sendable () async throws -> CoordinationClient
    @PerceptionIgnored private var entries: [PlayHistoryEntry] = [] {
        didSet {
            let next = entries.map(\.song)
            if songs != next { songs = next }
        }
    }
    @PerceptionIgnored private var watchTask: Task<Void, Never>?
    /// The last edit sent to the core; each waits for the one before.
    @PerceptionIgnored private var writes: Task<Void, Never>?
    @PerceptionIgnored private var pendingWrites = 0
    /// What the core reported last. It shows once no edit is on its way, so
    /// that an older state never takes back a newer edit.
    @PerceptionIgnored private var received: CoordinationHistory?
    /// Bumped by `start()` and `reset()`, so work of an earlier account
    /// never touches the history.
    @PerceptionIgnored private var generation: UInt64 = 0

    @PerceptionIgnored private var trackedSong: Song?
    @PerceptionIgnored private var startedAt: Date?
    @PerceptionIgnored private var accumulatedPlayback: TimeInterval = 0
    @PerceptionIgnored private var playingSince: Date?

    init(
        preferences: PreferencesService,
        coreCoordination: @escaping @Sendable () async throws -> CoordinationClient
    ) {
        self.preferences = preferences
        self.coreCoordination = coreCoordination
    }

    deinit { watchTask?.cancel() }

    /// Shows what the device kept outside the core.
    func load() {
        let values = (try? preferences.getPlayHistory(limit: max(0, limit))) ?? []
        entries = values.compactMap(PlayHistoryEntry.init(json:))
    }

    /// Hands the core what the device kept itself and follows the admitted
    /// account's history. Call when account stores start.
    func start() {
        guard watchTask == nil else { return }
        generation &+= 1
        let generation = generation
        load()
        let kept = CoordinationHistoryImport(
            rpcEntries: entries.map {
                .init(eventId: $0.eventId, playedAt: $0.playedAt?.historyMilliseconds, song: $0.songJSON)
            },
            limit: Int64(limit)
        )
        write { [preferences] client in
            try await client.importHistory(kept)
            try preferences.clearPlayHistory()
        }
        let imported = writes
        watchTask = Task { [weak self, coreCoordination] in
            await imported?.value
            do {
                let client = try await coreCoordination()
                for try await value in client.watchHistory() {
                    guard !Task.isCancelled, let self, self.generation == generation else { return }
                    received = value
                    showReceived()
                }
            } catch {
                guard !Task.isCancelled, !(error is CancellationError) else { return }
                Self.log("failed to follow the listening history", error)
            }
        }
    }

    /// Stops following and forgets the history (sign-out, account switch).
    func reset() {
        generation &+= 1
        watchTask?.cancel()
        watchTask = nil
        pendingWrites = 0
        received = nil
        entries = []
        resetTracking()
    }

    /// Drops what the device kept outside the core, with the account's data.
    /// The core erases its own; the account's other devices keep theirs.
    func erase() {
        try? preferences.clearPlayHistory()
        reset()
    }

    /// Keeps at most `value` listens, on every device of the account.
    func setLimit(_ value: Int) {
        let value = max(0, value)
        guard value != limit else { return }
        limit = value
        guard watchTask != nil else { return }
        entries = Array(entries.prefix(value))
        write { try await $0.setHistoryLimit(.init(limit: Int64(value))) }
    }

    /// Adds a listen at the front and trims to `limit`.
    private func record(_ song: Song, startedAt: Date) {
        guard entries.first?.song.id != song.id else { return }
        guard let entry = try? PlayHistoryEntry(song: song, startedAt: startedAt) else { return }
        entries = Array(([entry] + entries).prefix(limit))
        write {
            try await $0.addHistory(.init(
                eventId: entry.eventId, playedAt: startedAt.historyMilliseconds, song: entry.songJSON
            ))
        }
    }

    /// Puts the library's copies in the place of the previews of these IDs.
    func replace(with copies: [String: Song]) {
        var replaced: [CoordinationHistorySong] = []
        let next = entries.map { entry -> PlayHistoryEntry in
            guard let copy = copies[entry.song.id], let changed = try? entry.with(copy) else { return entry }
            replaced.append(.init(eventId: changed.eventId, song: changed.songJSON))
            return changed
        }
        guard !replaced.isEmpty else { return }
        entries = next
        write { [replaced] in try await $0.replaceHistorySongs(.init(songs: replaced)) }
    }

    public func remove(at index: Int) {
        guard entries.indices.contains(index) else { return }
        let id = entries.remove(at: index).eventId
        write { try await $0.removeHistory(.init(eventIds: [id])) }
    }

    /// Clears the history on every device of the account.
    public func clear() {
        entries = []
        resetTracking()
        write { try await $0.clearHistory() }
    }

    /// Feeds playback changes. Call on every song, play state or target
    /// change.
    func trackPlayback(song: Song?, isPlaying: Bool, isRemote: Bool) {
        let now = Date()
        if trackedSong?.id != song?.id {
            finishInterval(at: now)
            if let trackedSong, accumulatedPlayback >= 10 {
                record(trackedSong, startedAt: startedAt ?? now)
            }
            resetTracking()
        }

        guard let song, isPlaying, !isRemote else {
            finishInterval(at: now)
            return
        }
        if trackedSong == nil {
            trackedSong = song
            startedAt = now
        }
        if playingSince == nil { playingSince = now }
    }

    private func finishInterval(at now: Date) {
        guard let playingSince else { return }
        accumulatedPlayback += max(0, now.timeIntervalSince(playingSince))
        self.playingSince = nil
    }

    private func resetTracking() {
        trackedSong = nil
        startedAt = nil
        accumulatedPlayback = 0
        playingSince = nil
    }

    /// Sends an edit that already shows; the core's state replaces it if it
    /// fails.
    private func write(_ operation: @escaping @Sendable (CoordinationClient) async throws -> Void) {
        let generation = generation
        let previous = writes
        pendingWrites += 1
        writes = Task { [weak self, coreCoordination] in
            await previous?.value
            guard self?.generation == generation else { return }
            do {
                try await operation(coreCoordination())
            } catch {
                Self.log("failed to save the listening history", error)
            }
            guard let self, self.generation == generation else { return }
            pendingWrites -= 1
            showReceived()
        }
    }

    private func showReceived() {
        guard pendingWrites == 0, let received else { return }
        let known = Dictionary(entries.map { ($0.eventId, $0) }, uniquingKeysWith: { first, _ in first })
        entries = received.rpcEntries.compactMap { value in
            if let entry = known[value.eventId], entry.songJSON == value.song { return entry }
            return PlayHistoryEntry(value)
        }
        let limit = Int(received.limit)
        guard limit != self.limit else { return }
        self.limit = limit
        onLimitChange?(limit)
    }

    private nonisolated static func log(_ message: String, _ error: any Error) {
        NativeLogger.shared.error("\(message): \(error)", source: "ListeningHistory")
    }
}

private extension Date {
    var historyMilliseconds: Int64 { Int64((timeIntervalSince1970 * 1000).rounded()) }
}
