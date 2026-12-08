import AonsokuCoreGenerated
import Foundation
import GRDB

extension Notification.Name {
    static let aonsokuNativeLibraryChanged = Notification.Name("AonsokuNativeLibraryChanged")
}

/// Browsing and selection use the same admitted library as the phone, read
/// through the core.
public final class CarPlayLibraryProvider {
    private let db: DatabasePool
    private let credentials: () -> ServerCredentials?
    private let queryQueue = DispatchQueue(label: "com.aonsoku.carplay.library", qos: .userInitiated)
    @MainActor private var repository: LibraryRepository?
    @MainActor private var offline: (@Sendable () async throws -> OfflineClient)?
    /// The account's track-cover albums, safe to read off the main actor.
    @MainActor private var trackCoverAlbumIds: @Sendable () -> Set<String> = { [] }

    init(db: DatabasePool, credentials: @escaping () -> ServerCredentials?) {
        self.db = db
        self.credentials = credentials
    }

    @MainActor
    func useCore(
        repository: LibraryRepository, offline: @escaping @Sendable () async throws -> OfflineClient,
        trackCoverAlbumIds: @escaping @Sendable () -> Set<String>
    ) {
        self.repository = repository
        self.offline = offline
        self.trackCoverAlbumIds = trackCoverAlbumIds
    }

    @MainActor
    public func page(_ route: CarPlayLibraryRoute, offset: Int = 0, limit: Int = 40) async throws -> CarPlayLibraryPage
    {
        try Task.checkCancellation()
        guard let identity = credentials() else { throw CarPlayError.notLoggedIn }
        let offset = max(0, offset)
        let limit = max(1, min(limit, Int.max - 1))
        guard let repository else { throw CarPlayError.unavailable }
        let client = try await repository.coreLibrary()
        let items = try await coreItems(route, limit: limit + 1, offset: offset, client: client, repository: repository)
        try Task.checkCancellation()
        guard sameAccount(identity) else { throw CancellationError() }
        return CarPlayLibraryPage(items: Array(items.prefix(limit)), nextOffset: items.count > limit ? offset + limit : nil)
    }

    /// Album/playlist playback retains the complete context and duplicate entries.
    /// Other collections use the displayed page as a bounded playback context.
    @MainActor
    func selection(
        _ route: CarPlayLibraryRoute, pageOffset: Int, pageLimit: Int = 40,
        index: Int, expectedId: String
    ) async throws -> [QueueSong]
    {
        try Task.checkCancellation()
        guard let identity = credentials() else { throw CarPlayError.notLoggedIn }
        let contextOffset: Int
        let contextLimit: Int
        switch route {
        case .album, .playlist: (contextOffset, contextLimit) = (0, Int.max)
        default: (contextOffset, contextLimit) = (pageOffset, max(1, pageLimit))
        }
        guard let repository else { throw CarPlayError.unavailable }
        let client = try await repository.coreLibrary()
        let songs = try await coreSongs(route, limit: contextLimit, offset: contextOffset, client: client, repository: repository)
        let localIndex = index - contextOffset
        guard songs.indices.contains(localIndex), songs[localIndex].id == expectedId else {
            throw CarPlayError.staleSelection
        }
        if route == .downloaded {
            guard let offline else { throw CarPlayError.unavailable }
            guard try await offline().getCachedSong(.init(songId: expectedId)) != nil else {
                throw CarPlayError.unavailable
            }
        }
        let albumCover = try await read { self.useAlbumCoverForSongs() }
        try Task.checkCancellation()
        guard sameAccount(identity) else { throw CancellationError() }
        let policy = SongCoverPolicy(useAlbumCover: albumCover, trackCoverAlbumIds: trackCoverAlbumIds())
        return songs.map { QueueSong(song: $0, coverPolicy: policy) }
    }

    private func useAlbumCoverForSongs() -> Bool {
        PreferencesManager(db: db).getString(SettingsStore.storageKey)?.data(using: .utf8)
            .flatMap { try? JSONDecoder().decode(AppSettings.self, from: $0) }?
            .playback.useAlbumCoverForSongs ?? false
    }

    @MainActor
    private func coreItems(
        _ route: CarPlayLibraryRoute, limit: Int, offset: Int, client: LibraryClient, repository: LibraryRepository
    ) async throws -> [CarPlayLibraryItem] {
        switch route {
        case .albums, .artist:
            let artistId: String? = if case .artist(let id) = route { id } else { nil }
            return try await client.queryAlbums(.init(artistId: artistId, limit: Int64(limit), offset: Int64(offset))).map {
                CarPlayLibraryItem(id: $0.id, title: $0.rpcName, detail: $0.artist, coverArtId: $0.coverArt,
                                   destination: .album($0.id), songIndex: nil)
            }
        case .artists:
            return try await client.queryArtists(.init(limit: Int64(limit), offset: Int64(offset))).map {
                CarPlayLibraryItem(id: $0.id, title: $0.rpcName, detail: "\($0.albumCount)", coverArtId: $0.coverArt,
                                   destination: .artist($0.id), songIndex: nil)
            }
        case .playlists:
            return try await client.queryPlaylists(.init(limit: Int64(limit), offset: Int64(offset))).map {
                CarPlayLibraryItem(id: $0.id, title: $0.rpcName, detail: "\($0.songCount)", coverArtId: $0.coverArt,
                                   destination: .playlist($0.id), songIndex: nil)
            }
        default:
            return try await coreSongs(route, limit: limit, offset: offset, client: client, repository: repository)
                .enumerated().map { index, song in
                    CarPlayLibraryItem(id: song.id, title: song.title, detail: song.artist,
                                       coverArtId: song.coverArt ?? song.albumId, destination: nil, songIndex: offset + index)
                }
        }
    }

    @MainActor
    private func coreSongs(
        _ route: CarPlayLibraryRoute, limit: Int, offset: Int, client: LibraryClient, repository: LibraryRepository
    ) async throws -> [Song] {
        let songs: [Song]
        switch route {
        case .album(let id):
            if limit == Int.max {
                return try await repository.songs(.init(scope: .album(id: id)), offset: 0, limit: limit).items
            }
            return try await client.querySongs(.init(albumId: id, limit: Int64(limit), offset: Int64(offset), sort: .albumOrder))
                .map(\.mediaValue)
        case .favorites:
            return try await client.querySongs(.init(favoritesOnly: true, limit: Int64(limit), offset: Int64(offset)))
                .map(\.mediaValue)
        case .playlist(let id):
            if limit == Int.max { return try await repository.playlistSongs(id: id) }
            return try await client.queryPlaylistSongs(.init(id: id, limit: Int64(limit), offset: Int64(offset))).map(\.mediaValue)
        case .recent:
            songs = try await repository.coreCarPlayRecentSongs()
        case .downloaded:
            guard let offline else { throw CarPlayError.unavailable }
            let state = try await offline().getState()
            let ids = state.cachedSongs?.map(\.songId) ?? state.downloads.filter { $0.status == .completed }.map(\.songId)
            let core = try await repository.songs(ids: ids)
            let byId = Dictionary(core.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
            songs = byId.values.sorted {
                let order = $0.title.localizedCaseInsensitiveCompare($1.title)
                return order == .orderedSame ? $0.id < $1.id : order == .orderedAscending
            }
        default: return []
        }
        return Array(songs.dropFirst(offset).prefix(limit))
    }

    public func coverData(_ id: String) async throws -> Data? {
        try Task.checkCancellation()
        guard let identity = credentials() else { return nil }
        let manager = ImageCacheManager(db: db)
        if let cached = try await read({ manager.resolveCoverImage(coverArtId: id).flatMap { try? Data(contentsOf: $0) } }) { return cached }
        _ = try await manager.downloadCoverImage(coverArtId: id, size: "128")
        try Task.checkCancellation()
        guard sameAccount(identity) else { throw CancellationError() }
        return try await read { manager.resolveCoverImage(coverArtId: id).flatMap { try? Data(contentsOf: $0) } }
    }

    private func read<T>(_ operation: @escaping () throws -> T) async throws -> T {
        try await withCheckedThrowingContinuation { continuation in
            queryQueue.async { continuation.resume(with: Result { try operation() }) }
        }
    }

    private func sameAccount(_ identity: ServerCredentials) -> Bool {
        guard let current = credentials() else { return false }
        return current.serverUrl == identity.serverUrl && current.username == identity.username
    }
}
