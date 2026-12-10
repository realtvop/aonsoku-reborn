import AonsokuCoreGenerated
import Foundation
import Perception

/// What a "Skip when shuffling" mark applies to.
public enum ShuffleExclusionKind: Sendable {
    case song
    case album

    var core: CoordinationShuffleExclusionKind {
        switch self {
        case .song: .song
        case .album: .album
        }
    }
}

/// Which songs a shuffle leaves out, like the core's `ShuffleSkip`.
public struct ShuffleSkip: Equatable, Sendable {
    public var songIds: Set<String>
    public var albumIds: Set<String>
    /// `PlaybackSettings.shuffleSkipInPlaylists`.
    public var skipInPlaylists: Bool

    public init(songIds: Set<String> = [], albumIds: Set<String> = [], skipInPlaylists: Bool = false) {
        self.songIds = songIds
        self.albumIds = albumIds
        self.skipInPlaylists = skipInPlaylists
    }

    /// Whether a shuffle of `source` skips marked songs, like the core's
    /// `shuffleSkipApplies`: albums and radio never do, playlists only with
    /// `skipInPlaylists` (Favorites, played with no source, always do), and
    /// everything else always does.
    public func applies(to source: QueueSource?) -> Bool {
        guard let source else { return true }
        switch source.kind {
        case .album, .radio: return false
        case .playlist: return skipInPlaylists || source.id == Playlist.favoritesID
        case .artist, .genre: return true
        }
    }

    /// Whether the song or its album is marked.
    public func skips(songId: String, albumId: String?) -> Bool {
        if songIds.contains(songId) { return true }
        guard let albumId, !albumId.isEmpty else { return false }
        return albumIds.contains(albumId)
    }

    var core: QueueShuffleSkip {
        QueueShuffleSkip(albumIds: albumIds.sorted(), skipInPlaylists: skipInPlaylists, songIds: songIds.sorted())
    }
}

/// The account's songs and albums marked "Skip when shuffling". The core
/// keeps the marks in the account's storage (erased with the account) and
/// syncs them over coordination when the server supports it; this store
/// mirrors them for the menus and the player.
@MainActor
@Perceptible
public final class ShuffleExclusionStore {
    public private(set) var songIds: Set<String> = []
    public private(set) var albumIds: Set<String> = []

    @PerceptionIgnored private let toasts: ToastCenter
    @PerceptionIgnored private let coreCoordination: @Sendable () async throws -> CoordinationClient
    /// Called after each change of the marks.
    @PerceptionIgnored var onChange: (@MainActor () -> Void)?
    @PerceptionIgnored private var watchTask: Task<Void, Never>?
    /// Bumped by `start()` and `reset()`, so work of an earlier account
    /// never touches the marks.
    @PerceptionIgnored private var generation: UInt64 = 0

    init(
        toasts: ToastCenter,
        coreCoordination: @escaping @Sendable () async throws -> CoordinationClient
    ) {
        self.toasts = toasts
        self.coreCoordination = coreCoordination
    }

    deinit { watchTask?.cancel() }

    public func isMarked(_ kind: ShuffleExclusionKind, id: String) -> Bool {
        switch kind {
        case .song: songIds.contains(id)
        case .album: albumIds.contains(id)
        }
    }

    /// Follows the admitted account's marks. Call when account stores start.
    func start() {
        guard watchTask == nil else { return }
        generation &+= 1
        let generation = generation
        watchTask = Task { [weak self, coreCoordination] in
            do {
                let client = try await coreCoordination()
                for try await value in client.watchShuffleExclusions() {
                    guard !Task.isCancelled, let self, self.generation == generation else { return }
                    apply(songIds: Set(value.songIds), albumIds: Set(value.albumIds))
                }
            } catch {
                guard !Task.isCancelled, !(error is CancellationError),
                      let self, self.generation == generation else { return }
                toasts.show(error: error)
            }
        }
    }

    /// Stops following and forgets the marks (sign-out, account switch).
    func reset() {
        generation &+= 1
        watchTask?.cancel()
        watchTask = nil
        apply(songIds: [], albumIds: [])
    }

    /// Marks or unmarks `ids` in one call. The change shows at once; a
    /// failure restores it. Companion previews are never marked.
    public func set(_ kind: ShuffleExclusionKind, ids: [String], enabled: Bool) {
        var seen = Set<String>()
        let changed = ids.filter {
            !$0.isEmpty && !CompanionPreviewSong.isPreviewId($0)
                && isMarked(kind, id: $0) != enabled && seen.insert($0).inserted
        }
        guard !changed.isEmpty else { return }
        update(kind, ids: changed, enabled: enabled)
        let generation = generation
        Task { [weak self, coreCoordination] in
            do {
                try await coreCoordination().setShuffleExclusions(
                    .init(enabled: enabled, ids: changed, kind: kind.core)
                )
            } catch {
                guard let self, self.generation == generation else { return }
                update(kind, ids: changed, enabled: !enabled)
                toasts.show(error: error)
            }
        }
    }

    private func update(_ kind: ShuffleExclusionKind, ids: [String], enabled: Bool) {
        var songs = songIds
        var albums = albumIds
        switch kind {
        case .song:
            if enabled { songs.formUnion(ids) } else { songs.subtract(ids) }
        case .album:
            if enabled { albums.formUnion(ids) } else { albums.subtract(ids) }
        }
        apply(songIds: songs, albumIds: albums)
    }

    private func apply(songIds: Set<String>, albumIds: Set<String>) {
        guard self.songIds != songIds || self.albumIds != albumIds else { return }
        if self.songIds != songIds { self.songIds = songIds }
        if self.albumIds != albumIds { self.albumIds = albumIds }
        onChange?()
    }
}
