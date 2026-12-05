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
    @PerceptionIgnored private var subscription: UUID?
    @PerceptionIgnored private var started = false
    @PerceptionIgnored private var revisionPending = false
    @PerceptionIgnored private var lastForegroundSyncAt: Date?
    /// A sync was running when the connection changed (see
    /// `resumeAfterConnectionChange()`): if it fails, it is run once more.
    @PerceptionIgnored private var retriesAfterFailure = false
    @PerceptionIgnored private var syncCompleted: (@MainActor () -> Void)?
    @PerceptionIgnored private let operations: LibrarySyncOperations
    @PerceptionIgnored private let coreSync: (@Sendable () async throws -> SyncClient)?
    @PerceptionIgnored private let coreSyncDate: (@Sendable () async throws -> Date?)?
    @PerceptionIgnored private let coverArtRepository: LibraryRepository?
    @PerceptionIgnored private var coreTask: Task<Void, Never>?
    @PerceptionIgnored private var coreMode: SyncRunPayloadMode = .full
    @PerceptionIgnored private let now: @Sendable () -> Date

    public init(
        library: LibraryService, settings: SettingsStore, connectivity: any Connectivity,
        coreSync: (@Sendable () async throws -> SyncClient)? = nil,
        coreSyncDate: (@Sendable () async throws -> Date?)? = nil,
        coverArtRepository: LibraryRepository? = nil
    ) {
        self.library = library
        self.settings = settings
        self.connectivity = connectivity
        operations = LibrarySyncOperations(library: library)
        self.coreSync = coreSync
        self.coreSyncDate = coreSyncDate
        self.coverArtRepository = coverArtRepository
        now = { Date() }
    }

    init(
        library: LibraryService,
        settings: SettingsStore,
        connectivity: any Connectivity,
        operations: LibrarySyncOperations,
        now: @escaping @Sendable () -> Date
    ) {
        self.library = library
        self.settings = settings
        self.connectivity = connectivity
        self.operations = operations
        coreSync = nil
        coreSyncDate = nil
        coverArtRepository = nil
        self.now = now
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
        if coreSync != nil {
            runCoreSync(nil)
            return
        }
        subscription = operations.subscribe { [weak self] event in
            Task { @MainActor [weak self] in
                self?.handle(event)
            }
        }

        let availability = operations.availability()
        lastSyncedAt = availability.lastSyncedAt.map {
            Date(timeIntervalSince1970: TimeInterval($0) / 1_000)
        }
        guard connectivity.isOnline, !connectivity.isMetered else { return }
        runAutomaticSync(available: availability.available)
    }

    /// An incremental sync once the library has been synced, a full one
    /// before.
    private func runAutomaticSync(available: Bool) {
        if available {
            operations.syncIncremental(options())
        } else {
            operations.syncAll(options())
        }
    }

    /// Unsubscribes and cancels any sync (sign-out).
    public func stop() {
        if let subscription {
            operations.unsubscribe(subscription)
        }
        subscription = nil
        started = false
        revisionPending = false
        retriesAfterFailure = false
        if coreSync != nil {
            coreTask?.cancel()
            coreTask = nil
            lastSyncedAt = nil
            lastForegroundSyncAt = nil
        } else {
            operations.cancel()
        }
        phase = .idle
        operation = nil
    }

    /// Full sync of every song (Settings "Sync now").
    public func syncNow() { syncAll() }

    public func syncAll() {
        guard connectivity.isOnline else { return }
        if coreSync != nil { runCoreSync(.full) }
        else { operations.syncAll(options()) }
    }

    /// Incremental sync (pull to refresh, settings changes).
    public func syncIncremental() {
        guard connectivity.isOnline else { return }
        if coreSync != nil { runCoreSync(.incremental) }
        else { operations.syncIncremental(options()) }
    }

    public func cancel() {
        if coreSync != nil {
            coreTask?.cancel()
            coreTask = nil
            retriesAfterFailure = false
        } else {
            operations.cancel()
        }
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
        if coreSync != nil { runCoreSync(coreMode) }
        else { runAutomaticSync(available: operations.availability().available) }
        phase = .waitingForConnection
        operation = "connecting"
    }

    private func runCoreSync(_ requestedMode: SyncRunPayloadMode?) {
        guard let coreSync else { return }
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
                    let date = try await coreSyncDate?()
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
        guard let coverArtRepository, let options = options().coverArt else { return }
        let ids = try await coverArtRepository.coreCoverArtIDs(useAlbumCoverForSongs: options.useAlbumCoverForSongs)
        try await SyncEngine.downloadCoverArt(
            ids, options: options, cachedCoverSize: { [library] in library.coverSize(id: $0)?.coverSize },
            download: { [library] id, size in _ = try await library.downloadCover(id: id, size: size) }
        ) { processed, total in
            guard !Task.isCancelled else { return }
            operation = "coverArt"
            phase = .coverArt(processed: processed, total: total)
        }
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

    func handle(_ event: LibraryEvent) {
        switch event {
        case let .syncStateChanged(state):
            operation = state.isSyncing ? state.phase : nil
            switch state.phase {
            case "connecting":
                phase = .waitingForConnection
            case "done":
                phase = .done
                retriesAfterFailure = false
                lastSyncedAt = now()
                lastForegroundSyncAt = lastSyncedAt
                syncCompleted?()
            case "cancelled":
                phase = .cancelled
                retriesAfterFailure = false
            case "error":
                phase = .failed(state.message ?? "Library sync failed")
                retrySyncCutOffByConnectionChange()
            case "coverArt":
                phase = .coverArt(
                    processed: state.processedItems,
                    total: state.totalItems
                )
            default:
                phase = state.isSyncing
                    ? .syncing(
                        tier: state.tier,
                        processed: state.processedItems,
                        total: state.totalItems
                    )
                    : .idle
            }
        case .dataChanged:
            guard !revisionPending else { return }
            revisionPending = true
            Task { @MainActor [weak self] in
                await Task.yield()
                guard let self, revisionPending else { return }
                revisionPending = false
                revision += 1
            }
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
            includeFullSongs: true,
            coverArt: cache.syncCoverArt
                ? LibrarySyncOptions.CoverArt(
                    concurrency: cache.coverArtConcurrency,
                    useAlbumCoverForSongs: settings.settings.playback.useAlbumCoverForSongs
                )
                : nil
        )
    }
}

struct LibrarySyncOperations: @unchecked Sendable {
    var availability: @Sendable () -> LibraryAvailability
    var subscribe: @Sendable (@escaping LibraryService.EventHandler) -> UUID
    var unsubscribe: @Sendable (UUID) -> Void
    var syncAll: @Sendable (LibrarySyncOptions) -> Void
    var syncIncremental: @Sendable (LibrarySyncOptions) -> Void
    var cancel: @Sendable () -> Void

    init(library: LibraryService) {
        availability = { library.availability() }
        subscribe = { library.subscribe($0) }
        unsubscribe = { library.unsubscribe($0) }
        syncAll = { library.syncAll(options: $0) }
        syncIncremental = { library.syncIncremental(options: $0) }
        cancel = { library.cancelSync() }
    }

    init(
        availability: @escaping @Sendable () -> LibraryAvailability,
        subscribe: @escaping @Sendable (@escaping LibraryService.EventHandler) -> UUID,
        unsubscribe: @escaping @Sendable (UUID) -> Void,
        syncAll: @escaping @Sendable (LibrarySyncOptions) -> Void,
        syncIncremental: @escaping @Sendable (LibrarySyncOptions) -> Void,
        cancel: @escaping @Sendable () -> Void
    ) {
        self.availability = availability
        self.subscribe = subscribe
        self.unsubscribe = unsubscribe
        self.syncAll = syncAll
        self.syncIncremental = syncIncremental
        self.cancel = cancel
    }
}
