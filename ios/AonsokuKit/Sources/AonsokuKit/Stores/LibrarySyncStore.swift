import AonsokuCoreGenerated
import Foundation
import Perception

/// Library sync progress as shown in Settings and Library.
public enum LibrarySyncPhase: Hashable, Sendable {
    case idle
    case waitingForConnection
    /// Metadata tier `t1`, `t2` or `t3`.
    case syncing(tier: String?, processed: Int, total: Int)
    case coverArt(processed: Int, total: Int)
    case done
    case cancelled
    case failed(String)

    public var isActive: Bool {
        switch self {
        case .waitingForConnection, .syncing, .coverArt: true
        default: false
        }
    }

    /// 0...1 when the total is known.
    public var fraction: Double? {
        switch self {
        case let .syncing(_, processed, total), let .coverArt(processed, total):
            total > 0 ? min(Double(processed) / Double(total), 1) : nil
        default:
            nil
        }
    }
}

/// Runs library sync at the moments the web app does: a full sync once per
/// session at start, an incremental sync on foreground (at most every five
/// minutes), and on demand. Skips automatic syncs offline or on metered
/// networks.
@MainActor
@Perceptible
public final class LibrarySyncStore {
    public private(set) var phase = LibrarySyncPhase.idle
    public private(set) var operation: String?
    public private(set) var lastSyncedAt: Date?
    /// Increments when synced data changes, so lists can reload.
    public private(set) var revision = 0

    @PerceptionIgnored public let library: LibraryService
    @PerceptionIgnored public let settings: SettingsStore
    @PerceptionIgnored public let connectivity: any Connectivity
    @PerceptionIgnored private var started = false
    @PerceptionIgnored private var lastForegroundSyncAt: Date?
    /// A sync was running when the connection changed (see
    /// `resumeAfterConnectionChange()`): if it fails, it is run once more.
    @PerceptionIgnored private var retriesAfterFailure = false
    /// Songs arrived on the server while a sync was under way.
    @PerceptionIgnored private var syncsArrivals = false
    @PerceptionIgnored private var syncCompleted: (@MainActor () -> Void)?
    @PerceptionIgnored private let coreSync: @Sendable () async throws -> SyncClient
    @PerceptionIgnored private let coreSyncDate: @Sendable () async throws -> Date?
    @PerceptionIgnored private let coverArtRepository: LibraryRepository
    /// The account's track-cover albums, whose song covers are cached too.
    /// Set by the app model.
    @PerceptionIgnored weak var trackCovers: AlbumTrackCoverStore?
    @PerceptionIgnored private var coreTask: Task<Void, Never>?
    @PerceptionIgnored private var coreMode: SyncRunPayloadMode = .full
    @PerceptionIgnored private let now: @Sendable () -> Date

    public init(
        library: LibraryService, settings: SettingsStore, connectivity: any Connectivity,
        coreSync: @escaping @Sendable () async throws -> SyncClient,
        coreSyncDate: @escaping @Sendable () async throws -> Date?,
        coverArtRepository: LibraryRepository
    ) {
        self.library = library
        self.settings = settings
        self.connectivity = connectivity
        self.coreSync = coreSync
        self.coreSyncDate = coreSyncDate
        self.coverArtRepository = coverArtRepository
        now = { Date() }
    }

    deinit { coreTask?.cancel() }

    public var isSyncing: Bool { phase.isActive }

    func onSyncCompleted(_ handler: @escaping @MainActor () -> Void) {
        syncCompleted = handler
    }

    /// Subscribes to sync events and runs the startup sync. Call after
    /// sign-in.
    public func start() {
        guard !started else { return }
        started = true
        runCoreSync(nil)
    }

    /// Unsubscribes and cancels any sync (sign-out).
    public func stop() {
        started = false
        retriesAfterFailure = false
        syncsArrivals = false
        coreTask?.cancel()
        coreTask = nil
        lastSyncedAt = nil
        lastForegroundSyncAt = nil
        phase = .idle
        operation = nil
    }

    /// Full sync of every song (Settings "Sync now").
    public func syncNow() { syncAll() }

    public func syncAll() {
        guard connectivity.isOnline else { return }
        runCoreSync(.full)
    }

    /// Incremental sync (pull to refresh, settings changes).
    public func syncIncremental() {
        guard connectivity.isOnline else { return }
        runCoreSync(.incremental)
    }

    /// Incremental sync for songs the server just got. A sync under way may
    /// have passed them already, so another one follows it.
    func syncArrivals() {
        if isSyncing { syncsArrivals = true } else { syncIncremental() }
    }

    public func cancel() {
        syncsArrivals = false
        coreTask?.cancel()
        coreTask = nil
        retriesAfterFailure = false
        phase = .cancelled
        operation = nil
    }

    /// Incremental sync when the app returns to the foreground, throttled.
    public func handleForeground() {
        guard connectivity.isOnline, !connectivity.isMetered, !isSyncing else { return }
        let reference = lastForegroundSyncAt ?? lastSyncedAt
        if let reference, now().timeIntervalSince(reference) <= 5 * 60 { return }
        lastForegroundSyncAt = now()
        syncIncremental()
    }

    /// The machine woke or the network moved to another interface (a Mac
    /// keeps running through both), so a sync cut off by it, or one that
    /// failed before it, may succeed now. A sync still running is left alone,
    /// but run again once if it then fails; one that failed is run again at
    /// once; otherwise this is a return to the foreground (an incremental
    /// sync, at most every five minutes). Nothing runs offline, on a metered
    /// network or before `start()`, like every automatic sync, and calling
    /// this repeatedly starts at most one sync.
    func resumeAfterConnectionChange() {
        guard started, connectivity.isOnline, !connectivity.isMetered else { return }
        if isSyncing {
            retriesAfterFailure = true
        } else if case .failed = phase {
            runAgainAfterConnectionChange()
        } else {
            handleForeground()
        }
    }

    /// Runs the sync that failed again and shows it as started right away,
    /// not when the engine's first event arrives: a second change before then
    /// has to find a sync under way instead of the failure it replaces, or it
    /// would start another. The engine reports "connecting" first for the
    /// same reason, and ends every sync with done, cancelled or an error.
    private func runAgainAfterConnectionChange() {
        lastForegroundSyncAt = now()
        runCoreSync(coreMode)
        phase = .waitingForConnection
        operation = "connecting"
    }

    private func runCoreSync(_ requestedMode: SyncRunPayloadMode?) {
        coreTask?.cancel()
        let canSync = requestedMode != nil || (connectivity.isOnline && !connectivity.isMetered)
        if canSync {
            phase = .waitingForConnection
            operation = "connecting"
        }
        coreTask = Task { [weak self, coreSyncDate] in
            do {
                let mode: SyncRunPayloadMode
                if let requestedMode {
                    mode = requestedMode
                } else {
                    let date = try await coreSyncDate()
                    try Task.checkCancellation()
                    self?.lastSyncedAt = date
                    guard canSync else { return }
                    mode = date == nil ? .full : .incremental
                }
                self?.coreMode = mode
                let client = try await coreSync()
                try Task.checkCancellation()
                for try await progress in client.run(.init(mode: mode)) {
                    try Task.checkCancellation()
                    guard let self else { return }
                    if progress.phase == .done { try await syncCoreCoverArt() }
                    try Task.checkCancellation()
                    handleCoreProgress(progress)
                }
                if !Task.isCancelled, self?.isSyncing == true {
                    self?.operation = nil
                    self?.phase = .cancelled
                }
            } catch {
                guard let self, !Task.isCancelled else { return }
                operation = nil
                phase = error is CancellationError ? .cancelled : .failed(coreStoreError(error).localizedDescription)
                retrySyncCutOffByConnectionChange()
            }
        }
    }

    private func syncCoreCoverArt() async throws {
        guard let options = options().coverArt else { return }
        let ids = try await coverArtRepository.coreCoverArtIDs(
            useAlbumCoverForSongs: options.useAlbumCoverForSongs,
            trackCoverAlbumIds: options.trackCoverAlbumIds
        )
        try await Self.downloadCoverArt(
            ids, options: options, cachedCoverSize: { [library] in library.coverSize(id: $0)?.coverSize },
            download: { [library] id, size in _ = try await library.downloadCover(id: id, size: size) }
        ) { processed, total in
            guard !Task.isCancelled else { return }
            operation = "coverArt"
            phase = .coverArt(processed: processed, total: total)
        }
    }

    // MARK: - Cover art

    private static func downloadCoverArt(
        _ identifiers: [String], options: LibrarySyncOptions.CoverArt,
        cachedCoverSize: @Sendable (String) -> String?,
        download: @escaping @Sendable (String, String) async throws -> Void,
        progress: (Int, Int) async -> Void
    ) async throws {
        let total = identifiers.count
        var processed = 0
        var pending: [String] = []
        pending.reserveCapacity(total)

        for id in identifiers {
            if coverSize(cachedCoverSize(id), satisfies: options.size) {
                processed += 1
            } else {
                pending.append(id)
            }
        }
        await progress(processed, total)

        let concurrency = min(max(options.concurrency, 1), 8)
        for offset in stride(from: 0, to: pending.count, by: concurrency) {
            try Task.checkCancellation()
            let batch = Array(pending[offset..<min(offset + concurrency, pending.count)])
            let size = options.size
            let failures = await withTaskGroup(of: (String, String?).self) { group in
                for id in batch {
                    group.addTask {
                        do {
                            try Task.checkCancellation()
                            try await download(id, size)
                            return (id, nil)
                        } catch is CancellationError {
                            return (id, "cancelled")
                        } catch {
                            return (id, error.localizedDescription)
                        }
                    }
                }
                var values: [(String, String?)] = []
                for await value in group { values.append(value) }
                return values
            }
            try Task.checkCancellation()
            for (id, failure) in failures {
                if let failure, failure != "cancelled" {
                    NativeLogger.shared.error(
                        "cover download failed for \(id): \(failure)",
                        source: "Sync"
                    )
                }
                processed += 1
                await progress(processed, total)
            }
        }
    }

    private static func coverSize(_ cached: String?, satisfies requested: String) -> Bool {
        guard let cached else { return false }
        if let cachedPixels = Int(cached), let requestedPixels = Int(requested) {
            return cachedPixels >= requestedPixels
        }
        return cached == requested
    }

    private func handleCoreProgress(_ progress: SyncProgress) {
        operation = progress.isSyncing ? progress.phase.rawValue : nil
        switch progress.phase {
        case .done:
            phase = .done
            retriesAfterFailure = false
            lastSyncedAt = now()
            lastForegroundSyncAt = lastSyncedAt
            revision += 1
            syncCompleted?()
            if syncsArrivals {
                syncsArrivals = false
                // The finished run's stream is still being read.
                Task { [weak self] in self?.syncIncremental() }
            }
        case .cancelled:
            phase = .cancelled
            retriesAfterFailure = false
        case .idle:
            break
        default:
            phase = .syncing(tier: progress.tier?.rawValue,
                             processed: Int(progress.processedItems), total: Int(progress.totalItems))
        }
    }

    /// Runs the sync once more when the one that just failed was running as
    /// the connection changed, if the connection allows automatic syncs.
    private func retrySyncCutOffByConnectionChange() {
        guard retriesAfterFailure else { return }
        retriesAfterFailure = false
        guard started, connectivity.isOnline, !connectivity.isMetered else { return }
        runAgainAfterConnectionChange()
    }

    private func options() -> LibrarySyncOptions {
        let cache = settings.settings.cache
        return LibrarySyncOptions(
            coverArt: cache.syncCoverArt
                ? LibrarySyncOptions.CoverArt(
                    concurrency: cache.coverArtConcurrency,
                    useAlbumCoverForSongs: settings.settings.playback.useAlbumCoverForSongs,
                    trackCoverAlbumIds: trackCovers?.albumIds ?? []
                )
                : nil
        )
    }
}
