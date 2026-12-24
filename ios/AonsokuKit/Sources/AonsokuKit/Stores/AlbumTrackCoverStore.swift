import AonsokuCoreGenerated
import Foundation
import Perception

/// Which cover a song shows. Every song-cover site resolves through it, so
/// the list, the player, its palette, queue items and CarPlay agree.
public struct SongCoverPolicy: Equatable, Sendable {
    /// `PlaybackSettings.useAlbumCoverForSongs`.
    public var useAlbumCover: Bool
    /// Albums whose songs keep their own covers (the album menu's
    /// "Always use track covers"); ignored while `useAlbumCover` is off.
    public var trackCoverAlbumIds: Set<String>

    public init(useAlbumCover: Bool, trackCoverAlbumIds: Set<String> = []) {
        self.useAlbumCover = useAlbumCover
        self.trackCoverAlbumIds = trackCoverAlbumIds
    }

    /// Whether a song of `albumId` shows its album's cover.
    public func usesAlbumCover(albumId: String?) -> Bool {
        // A Companion preview's album ID leads to a page and is no cover.
        guard useAlbumCover, let albumId, !albumId.isEmpty,
              !CompanionPreviewSong.isPreviewId(albumId) else { return false }
        return !trackCoverAlbumIds.contains(albumId)
    }

    /// The album's id when the song shows its album's cover, otherwise the
    /// song's own cover, like the web `getSongCoverArtId`.
    public func coverArtId(albumId: String?, coverArt: String?) -> String? {
        usesAlbumCover(albumId: albumId) ? albumId : coverArt
    }
}

extension Song {
    /// The cover this song shows under `policy`.
    public func coverArtId(_ policy: SongCoverPolicy) -> String? {
        policy.coverArtId(albumId: albumId, coverArt: coverArt)
    }
}

/// The account's albums whose songs keep their own covers while songs use
/// album covers. The core keeps the set in the account's storage (erased
/// with the account) and syncs it over coordination when the server
/// supports it; this store mirrors it for the UI and the queue.
@MainActor
@Perceptible
public final class AlbumTrackCoverStore {
    public private(set) var albumIds: Set<String> = []

    @PerceptionIgnored public let settings: SettingsStore
    @PerceptionIgnored private let toasts: ToastCenter
    @PerceptionIgnored private let coreCoordination: @Sendable () async throws -> CoordinationClient
    /// The set for readers off the main actor (CarPlay).
    @PerceptionIgnored let snapshot = AlbumTrackCoverSnapshot()
    @PerceptionIgnored private var watchTask: Task<Void, Never>?
    /// Bumped by `start()` and `reset()`, so work of an earlier account
    /// never touches the set.
    @PerceptionIgnored private var generation: UInt64 = 0

    init(
        settings: SettingsStore,
        toasts: ToastCenter,
        coreCoordination: @escaping @Sendable () async throws -> CoordinationClient
    ) {
        self.settings = settings
        self.toasts = toasts
        self.coreCoordination = coreCoordination
    }

    deinit { watchTask?.cancel() }

    /// The policy for the current settings and set. Reading it inside
    /// perception tracking follows both.
    public var policy: SongCoverPolicy {
        SongCoverPolicy(
            useAlbumCover: settings.settings.playback.useAlbumCoverForSongs,
            trackCoverAlbumIds: albumIds
        )
    }

    public func usesTrackCovers(albumId: String) -> Bool {
        albumIds.contains(albumId)
    }

    /// Follows the admitted account's set. Call when account stores start.
    func start() {
        guard watchTask == nil else { return }
        generation &+= 1
        let generation = generation
        watchTask = Task { [weak self, coreCoordination] in
            do {
                let client = try await coreCoordination()
                for try await value in client.watchAlbumTrackCovers() {
                    guard !Task.isCancelled, let self, self.generation == generation else { return }
                    apply(Set(value.albumIds))
                }
            } catch {
                guard !Task.isCancelled, !(error is CancellationError),
                      let self, self.generation == generation else { return }
                toasts.show(error: error)
            }
        }
    }

    /// Stops following and forgets the set (sign-out, account switch).
    func reset() {
        generation &+= 1
        watchTask?.cancel()
        watchTask = nil
        apply([])
    }

    /// Makes the album's songs keep their own covers, or show the album's
    /// again. The change shows at once; a failure restores it.
    public func setUsesTrackCovers(_ enabled: Bool, albumId: String) {
        guard !albumId.isEmpty, albumIds.contains(albumId) != enabled else { return }
        var next = albumIds
        if enabled { next.insert(albumId) } else { next.remove(albumId) }
        apply(next)
        let generation = generation
        Task { [weak self, coreCoordination] in
            do {
                try await coreCoordination().setAlbumTrackCover(
                    .init(albumId: albumId, enabled: enabled)
                )
            } catch {
                guard let self, self.generation == generation else { return }
                var restored = albumIds
                if enabled { restored.remove(albumId) } else { restored.insert(albumId) }
                apply(restored)
                toasts.show(error: error)
            }
        }
    }

    private func apply(_ ids: Set<String>) {
        snapshot.albumIds = ids
        if albumIds != ids { albumIds = ids }
    }
}

/// A thread-safe copy of the set, for code that reads it off the main actor.
final class AlbumTrackCoverSnapshot: @unchecked Sendable {
    private let lock = NSLock()
    private var stored: Set<String> = []

    var albumIds: Set<String> {
        get {
            lock.lock()
            defer { lock.unlock() }
            return stored
        }
        set {
            lock.lock()
            stored = newValue
            lock.unlock()
        }
    }
}
