import Foundation
import Perception

// MARK: - Pinned

/// An album or playlist pinned to Home (web `pinned_home_store`).
public struct PinnedItem: Codable, Hashable, Sendable, Identifiable {
    public enum Kind: String, Codable, Hashable, Sendable {
        case album
        case playlist
    }

    public var itemId: String
    public var kind: Kind

    public init(itemId: String, kind: Kind) {
        self.itemId = itemId
        self.kind = kind
    }

    /// Unique across kinds.
    public var id: String { "\(kind.rawValue):\(itemId)" }

    private enum CodingKeys: String, CodingKey {
        case itemId = "id"
        case kind = "type"
    }
}

/// A pinned item resolved for display.
public enum PinnedContent: Identifiable, Hashable, Sendable {
    case album(Album)
    case playlist(Playlist)

    public var id: String {
        switch self {
        case let .album(album): "album:\(album.id)"
        case let .playlist(playlist): "playlist:\(playlist.id)"
        }
    }
}

/// Pins on Home, persisted under `pinned.v1` as `[PinnedItem]`, newest first.
@MainActor
@Perceptible
public final class PinnedHomeStore {
    public private(set) var items: [PinnedItem] = []
    /// Pins that still exist, sorted by last played (newest first), then
    /// name, as on the web Home page.
    public private(set) var resolved: [PinnedContent] = []

    @PerceptionIgnored public let preferences: PreferencesService
    @PerceptionIgnored public let repository: LibraryRepository
    @PerceptionIgnored private var resolveGeneration = 0
    @PerceptionIgnored private var refreshTask: Task<Void, Never>?
    @PerceptionIgnored private var refreshRevision: UInt64 = 0

    public init(preferences: PreferencesService, repository: LibraryRepository) {
        self.preferences = preferences
        self.repository = repository
    }

    /// Reads the stored pins. Call once at start.
    public func load() {
        let stored = preferences.getJSON("pinned.v1", as: [PinnedItem].self) ?? []
        var seen = Set<String>()
        items = stored.filter { seen.insert($0.id).inserted }
    }

    public func reset() {
        refreshRevision &+= 1
        refreshTask?.cancel()
        refreshTask = nil
        resolveGeneration += 1
        items = []
        resolved = []
    }

    public func isPinned(_ itemId: String, kind: PinnedItem.Kind) -> Bool {
        items.contains { $0.itemId == itemId && $0.kind == kind }
    }

    /// Adds the pin at the front. Pinning again has no effect.
    public func pin(_ itemId: String, kind: PinnedItem.Kind) {
        guard !isPinned(itemId, kind: kind) else { return }
        items.insert(PinnedItem(itemId: itemId, kind: kind), at: 0)
        persist()
        Task { [weak self] in await self?.resolve() }
    }

    public func unpin(_ itemId: String, kind: PinnedItem.Kind) {
        let id = "\(kind.rawValue):\(itemId)"
        items.removeAll { $0.id == id }
        resolved.removeAll { $0.id == id }
        persist()
    }

    public func toggle(_ itemId: String, kind: PinnedItem.Kind) {
        if isPinned(itemId, kind: kind) {
            unpin(itemId, kind: kind)
        } else {
            pin(itemId, kind: kind)
        }
    }

    /// Refreshes `resolved` from the library.
    public func refresh() async {
        if let refreshTask { await refreshTask.value; return }
        refreshRevision &+= 1
        let revision = refreshRevision
        let task = Task { [weak self] in
            guard let self else { return }
            await resolve()
            guard !Task.isCancelled else { return }
            if repository.connectivity.isOnline { await resolve(refreshFromServer: true) }
        }
        refreshTask = task
        await task.value
        if refreshRevision == revision { refreshTask = nil }
    }

    public func resolve(refreshFromServer: Bool = false) async {
        resolveGeneration += 1
        let generation = resolveGeneration
        let requestedItems = items
        var values: [(content: PinnedContent, activity: Date)] = []

        for item in requestedItems {
            switch item.kind {
            case .album:
                var detail = await repository.cachedAlbum(id: item.itemId)
                if repository.connectivity.isOnline, refreshFromServer || detail == nil {
                    detail = (try? await repository.album(id: item.itemId)) ?? detail
                }
                if let detail {
                    let activity = ([detail.album.played] + detail.songs.map(\.played))
                        .compactMap { $0 }
                        .max() ?? .distantPast
                    values.append((.album(detail.album), activity))
                }
            case .playlist:
                var detail = await repository.cachedPlaylist(id: item.itemId)
                if repository.connectivity.isOnline, refreshFromServer || detail == nil {
                    detail = (try? await repository.playlist(id: item.itemId)) ?? detail
                }
                if let detail {
                    let activity = detail.songs.compactMap(\.played).max()
                        ?? detail.playlist.changed
                        ?? detail.playlist.created
                        ?? .distantPast
                    values.append((.playlist(detail.playlist), activity))
                }
            }
        }

        guard generation == resolveGeneration else { return }
        let currentIds = Set(items.map(\.id))
        resolved = values
            .filter { currentIds.contains($0.content.id) }
            .sorted {
                if $0.activity != $1.activity { return $0.activity > $1.activity }
                return Self.name($0.content).localizedCaseInsensitiveCompare(
                    Self.name($1.content)
                ) == .orderedAscending
            }
            .map(\.content)
    }

    private func persist() {
        try? preferences.setJSON(items, for: "pinned.v1")
    }

    private static func name(_ content: PinnedContent) -> String {
        switch content {
        case let .album(album): album.name
        case let .playlist(playlist): playlist.name
        }
    }
}

// MARK: - Favorites

/// What a favorite refers to.
public enum FavoriteKind: String, Hashable, Sendable {
    case song
    case album
    case artist
}

/// Starred songs, albums and artists. Toggles apply immediately, are sent to
/// the server, and roll back with an error toast when the server rejects
/// them. The local library is updated so offline lists stay consistent.
@MainActor
@Perceptible
public final class FavoritesStore {
    public private(set) var songIds: Set<String> = []
    public private(set) var albumIds: Set<String> = []
    public private(set) var artistIds: Set<String> = []
    /// Increments after every change, for lists that should reload.
    public private(set) var revision = 0

    @PerceptionIgnored let repository: LibraryRepository
    @PerceptionIgnored public weak var toasts: ToastCenter?
    @PerceptionIgnored private var requests: [FavoriteRequestKey: FavoriteRequest] = [:]
    @PerceptionIgnored private var requestTasks: [FavoriteRequestKey: Task<Void, Never>] = [:]
    @PerceptionIgnored private var pendingMutations: Set<FavoriteRequestKey> = []
    @PerceptionIgnored private var accountGeneration: UInt64 = 0
    @PerceptionIgnored private var loadGeneration: UInt64 = 0

    init(repository: LibraryRepository, toasts: ToastCenter? = nil) {
        self.repository = repository
        self.toasts = toasts
    }

    /// Loads starred ids from the core's library, then from the server's
    /// starred list when online.
    public func load() async {
        loadGeneration &+= 1
        let generation = loadGeneration
        let local = try? await repository.coreStarredIds()
        guard generation == loadGeneration, !Task.isCancelled else { return }
        if let local {
            replace(
                songs: local.songIds,
                albums: local.albumIds,
                artists: local.artistIds,
                authoritative: false
            )
        }
        do {
            let remote = try await repository.starred()
            guard generation == loadGeneration else { return }
            replace(
                songs: Set(remote.songs.map(\.id)),
                albums: Set(remote.albums.map(\.id)),
                artists: Set(remote.artists.map(\.id)),
                authoritative: true
            )
        } catch {
            // The local snapshot remains useful while offline.
        }
    }

    public func reset() {
        accountGeneration &+= 1
        loadGeneration &+= 1
        for task in requestTasks.values { task.cancel() }
        requestTasks.removeAll()
        requests.removeAll()
        pendingMutations.removeAll()
        songIds = []
        albumIds = []
        artistIds = []
        revision += 1
    }

    public func isFavorite(_ kind: FavoriteKind, id: String) -> Bool {
        switch kind {
        case .song: songIds.contains(id)
        case .album: albumIds.contains(id)
        case .artist: artistIds.contains(id)
        }
    }

    public func toggle(_ kind: FavoriteKind, id: String) async {
        await setFavorite(kind, id: id, isFavorite: !isFavorite(kind, id: id))
    }

    public func setFavorite(_ kind: FavoriteKind, id: String, isFavorite: Bool) async {
        // A Companion preview is not a library song.
        guard !CompanionPreviewSong.isPreviewId(id) else { return }
        let key = FavoriteRequestKey(kind: kind, id: id)
        if var request = requests[key] {
            request.wanted = isFavorite
            requests[key] = request
            apply(kind, id: id, isFavorite: isFavorite)
            await requestTasks[key]?.value
            return
        }
        let confirmed = self.isFavorite(kind, id: id)
        guard confirmed != isFavorite else { return }

        requests[key] = FavoriteRequest(confirmed: confirmed, wanted: isFavorite)
        apply(kind, id: id, isFavorite: isFavorite)
        let task = Task { @MainActor [weak self] in
            guard let self else { return }
            await self.drainRequest(key)
        }
        requestTasks[key] = task
        await task.value
    }

    /// Stars or unstars several songs at once.
    public func setFavorite(songIds: [String], isFavorite: Bool) async {
        var seen = Set<String>()
        let ids = songIds.filter { seen.insert($0).inserted }
        guard !ids.isEmpty else { return }

        if ids.contains(where: {
            requests[FavoriteRequestKey(kind: .song, id: $0)] != nil
        }) {
            for id in ids {
                await setFavorite(.song, id: id, isFavorite: isFavorite)
            }
            return
        }

        let confirmed = Dictionary(uniqueKeysWithValues: ids.map {
            ($0, self.isFavorite(.song, id: $0))
        })
        let changedIds = ids.filter { confirmed[$0] != isFavorite }
        guard !changedIds.isEmpty else { return }
        apply(.song, ids: changedIds, isFavorite: isFavorite)
        let generation = accountGeneration
        do {
            let target = StarTarget(songIds: changedIds)
            try await sendFavorite(target, starred: isFavorite)
            guard generation == accountGeneration, !Task.isCancelled else { return }
        } catch {
            guard generation == accountGeneration, !Task.isCancelled else { return }
            let starred = Set(changedIds.filter { confirmed[$0] == true })
            let unstarred = Set(changedIds).subtracting(starred)
            apply(.song, ids: Array(starred), isFavorite: true)
            apply(.song, ids: Array(unstarred), isFavorite: false)
            toasts?.show(error: error)
            return
        }
        revision += 1
    }

    private func sendFavorite(_ target: StarTarget, starred: Bool) async throws {
        if starred { try await repository.star(target) }
        else { try await repository.unstar(target) }
    }

    private func drainRequest(_ key: FavoriteRequestKey) async {
        while let request = requests[key] {
            let wanted = request.wanted
            do {
                let target = target(for: key)
                try await sendFavorite(target, starred: wanted)
                guard !Task.isCancelled, var current = requests[key] else { return }
                current.confirmed = wanted
                requests[key] = current
                revision += 1
                if current.wanted == wanted {
                    requests[key] = nil
                    break
                }
            } catch {
                guard !Task.isCancelled, let current = requests[key] else { return }
                apply(key.kind, id: key.id, isFavorite: current.confirmed)
                toasts?.show(error: error)
                if current.wanted == wanted {
                    requests[key] = nil
                    break
                }
                apply(key.kind, id: key.id, isFavorite: current.wanted)
            }
        }
        requestTasks[key] = nil
    }

    private func target(for key: FavoriteRequestKey) -> StarTarget {
        switch key.kind {
        case .song: .song(key.id)
        case .album: .album(key.id)
        case .artist: .artist(key.id)
        }
    }

    private func replace(
        songs: Set<String>,
        albums: Set<String>,
        artists: Set<String>,
        authoritative: Bool
    ) {
        var songs = songs
        var albums = albums
        var artists = artists
        var protected = pendingMutations
        protected.formUnion(requests.keys)
        if authoritative {
            for key in pendingMutations where requests[key] == nil {
                let remote = switch key.kind {
                case .song: songs.contains(key.id)
                case .album: albums.contains(key.id)
                case .artist: artists.contains(key.id)
                }
                if remote == isFavorite(key.kind, id: key.id) {
                    pendingMutations.remove(key)
                    protected.remove(key)
                }
            }
        }
        for key in protected {
            let wanted = requests[key]?.wanted ?? isFavorite(key.kind, id: key.id)
            switch key.kind {
            case .song:
                if wanted { songs.insert(key.id) } else { songs.remove(key.id) }
            case .album:
                if wanted { albums.insert(key.id) } else { albums.remove(key.id) }
            case .artist:
                if wanted { artists.insert(key.id) } else { artists.remove(key.id) }
            }
        }
        guard songIds != songs || albumIds != albums || artistIds != artists else {
            return
        }
        songIds = songs
        albumIds = albums
        artistIds = artists
        revision += 1
    }

    private func apply(_ kind: FavoriteKind, id: String, isFavorite: Bool) {
        apply(kind, ids: [id], isFavorite: isFavorite)
    }

    private func apply(_ kind: FavoriteKind, ids: [String], isFavorite: Bool) {
        guard !ids.isEmpty else { return }
        let before: Set<String>
        switch kind {
        case .song: before = songIds
        case .album: before = albumIds
        case .artist: before = artistIds
        }
        var after = before
        if isFavorite {
            after.formUnion(ids)
        } else {
            after.subtract(ids)
        }
        guard before != after else { return }
        for id in ids {
            pendingMutations.insert(FavoriteRequestKey(kind: kind, id: id))
        }
        switch kind {
        case .song: songIds = after
        case .album: albumIds = after
        case .artist: artistIds = after
        }
        revision += 1
    }
}

private struct FavoriteRequestKey: Hashable {
    var kind: FavoriteKind
    var id: String
}

private struct FavoriteRequest {
    var confirmed: Bool
    var wanted: Bool
}

// MARK: - Playlists

/// A position in a playlist and the song the user saw there.
public struct PlaylistEntry: Hashable, Sendable {
    public let index: Int
    public let songId: String

    public init(index: Int, songId: String) {
        self.index = index
        self.songId = songId
    }
}

/// The playlist changed on the server since the user saw it (songs moved,
/// added or removed), so nothing was changed.
public struct PlaylistChangedError: Error, Sendable {
    public init() {}
}

/// The playlist was created, but its description or visibility was not
/// saved.
public struct PlaylistSettingsNotSavedError: Error, Sendable {
    public let playlist: Playlist
}

/// The user's playlists and playlist editing.
@MainActor
@Perceptible
public final class PlaylistsStore {
    public private(set) var playlists: [Playlist] = []
    public private(set) var phase: LoadPhase = .idle
    /// Increments after an edit so open playlist screens reload.
    public private(set) var revision = 0

    @PerceptionIgnored public let repository: LibraryRepository
    /// Follows edits to downloaded playlists.
    @PerceptionIgnored public weak var downloads: DownloadsStore?
    @PerceptionIgnored private var loadGeneration: UInt64 = 0

    public init(repository: LibraryRepository) {
        self.repository = repository
    }

    public func loadIfNeeded() async {
        guard phase == .idle else { return }
        await reload()
    }

    public func reload() async {
        loadGeneration &+= 1
        let generation = loadGeneration
        if playlists.isEmpty { phase = .loading }
        do {
            let values = try await repository.playlists()
            guard generation == loadGeneration else { return }
            playlists = values
            phase = .loaded
        } catch {
            guard generation == loadGeneration else { return }
            phase = .failed(error.localizedDescription)
        }
    }

    public func reset() {
        loadGeneration &+= 1
        playlists = []
        phase = .idle
        revision += 1
    }

    /// Creates a playlist, optionally with songs, and returns it. Throws
    /// `PlaylistSettingsNotSavedError` when the playlist was created but
    /// its description or visibility could not be set.
    @discardableResult
    public func create(
        name: String,
        comment: String? = nil,
        isPublic: Bool = false,
        songIds: [String] = []
    ) async throws -> Playlist? {
        guard var created = try await repository.createPlaylist(name: name, songIds: songIds) else {
            await reload()
            revision += 1
            return nil
        }

        if !(comment ?? "").isEmpty || isPublic {
            do {
                try await repository.updatePlaylist(
                    id: created.id,
                    changes: PlaylistChanges(comment: comment, isPublic: isPublic)
                )
            } catch {
                await reload()
                revision += 1
                throw PlaylistSettingsNotSavedError(playlist: created)
            }
            created.comment = comment
            created.isPublic = isPublic
        }
        await reload()
        revision += 1
        return created
    }

    public func update(
        _ playlistId: String,
        name: String,
        comment: String?,
        isPublic: Bool
    ) async throws {
        guard playlistId != Playlist.favoritesID else { throw SubsonicAPIError.unsupported }
        try await repository.updatePlaylist(
            id: playlistId,
            changes: PlaylistChanges(name: name, comment: comment, isPublic: isPublic)
        )
        await reload()
        revision += 1
    }

    /// Saves a new order of the playlist's songs (`LibraryRepository.reorderPlaylist`).
    /// The playlists reload either way, before `PlaylistChangedError` is
    /// thrown.
    public func reorder(id playlistId: String, songIds: [String]) async throws {
        do {
            try await repository.reorderPlaylist(id: playlistId, songIds: songIds)
        } catch let error as PlaylistChangedError {
            await reload()
            revision += 1
            throw error
        }
        await reload()
        revision += 1
        followDownload(of: playlistId)
    }

    /// Saves an order dragged on the playlist's page, and only that:
    /// `revision` stays, so the page keeps its rows while more drags follow.
    /// The page calls `finishDraggedOrder` after its last save, or the first
    /// that fails (`PlaylistChangedError` when the server's songs changed).
    public func saveDraggedOrder(id playlistId: String, songIds: [String]) async throws {
        try await repository.reorderPlaylist(id: playlistId, songIds: songIds)
    }

    /// Ends a run of dragged orders: the playlists reload and open playlist
    /// pages read the playlist again.
    public func finishDraggedOrder(id playlistId: String, saved: Bool) async {
        await reload()
        revision += 1
        if saved {
            followDownload(of: playlistId)
        }
    }

    public func delete(_ playlistId: String) async throws {
        guard playlistId != Playlist.favoritesID else { throw SubsonicAPIError.unsupported }
        try await repository.deletePlaylist(id: playlistId)
        playlists.removeAll { $0.id == playlistId }
        revision += 1
        if let downloads {
            Task { await downloads.playlistDeleted(playlistId) }
        }
    }

    /// Appends songs. Returns the ids that were already in the playlist and
    /// were skipped.
    @discardableResult
    public func add(songIds: [String], to playlistId: String) async throws -> [String] {
        guard playlistId != Playlist.favoritesID else { throw SubsonicAPIError.unsupported }
        let detail = try await repository.playlist(id: playlistId)
        var seen = Set(detail.songs.map(\.id))
        var newIds: [String] = []
        var skipped: [String] = []
        for id in songIds {
            if seen.insert(id).inserted {
                newIds.append(id)
            } else {
                skipped.append(id)
            }
        }
        guard !newIds.isEmpty else { return skipped }
        try await repository.updatePlaylist(
            id: playlistId,
            changes: PlaylistChanges(songIdsToAdd: newIds)
        )
        await reload()
        revision += 1
        followDownload(of: playlistId)
        return skipped
    }

    /// Removes `entries`. The server's playlist is read first: unless each
    /// position still holds the song the user saw there, nothing is removed,
    /// the playlists reload and `PlaylistChangedError` is thrown.
    public func remove(_ entries: [PlaylistEntry], from playlistId: String) async throws {
        guard playlistId != Playlist.favoritesID else { throw SubsonicAPIError.unsupported }
        var expected: [Int: String] = [:]
        for entry in entries { expected[entry.index] = entry.songId }
        guard !expected.isEmpty else { return }
        let songs = try await repository.refreshedPlaylist(id: playlistId).songs
        let isUnchanged = expected.allSatisfy { index, songId in
            songs.indices.contains(index) && songs[index].id == songId
        }
        guard isUnchanged else {
            await reload()
            revision += 1
            throw PlaylistChangedError()
        }
        try await repository.updatePlaylist(
            id: playlistId,
            changes: PlaylistChanges(songIndexesToRemove: expected.keys.sorted())
        )
        await reload()
        revision += 1
        followDownload(of: playlistId)
    }

    /// Brings a downloaded playlist's download in step with an edit, without
    /// holding up the edit.
    private func followDownload(of playlistId: String) {
        guard let downloads else { return }
        Task { await downloads.playlistEdited(playlistId) }
    }
}

// MARK: - Radio

/// Internet radio stations stored on the server.
@MainActor
@Perceptible
public final class RadioStore {
    public private(set) var stations: [RadioStation] = []
    public private(set) var phase: LoadPhase = .idle

    @PerceptionIgnored public let repository: LibraryRepository
    @PerceptionIgnored private var loadGeneration: UInt64 = 0

    public init(repository: LibraryRepository) {
        self.repository = repository
    }

    public func load() async {
        loadGeneration &+= 1
        let generation = loadGeneration
        if stations.isEmpty { phase = .loading }
        do {
            let values = try await repository.radioStations()
            guard generation == loadGeneration else { return }
            stations = values
            phase = .loaded
        } catch {
            guard generation == loadGeneration else { return }
            phase = .failed(error.localizedDescription)
        }
    }

    public func reset() {
        loadGeneration &+= 1
        stations = []
        phase = .idle
    }

    public func create(name: String, streamUrl: String, homePageUrl: String?) async throws {
        try await repository.createRadioStation(
            name: name,
            streamUrl: streamUrl,
            homePageUrl: homePageUrl
        )
        await load()
    }

    public func update(_ station: RadioStation) async throws {
        try await repository.updateRadioStation(station)
        await load()
    }

    public func delete(_ stationId: String) async throws {
        try await repository.deleteRadioStation(id: stationId)
        await load()
    }
}

// MARK: - Listening history

/// Songs the user listened to, newest first (web `player_history`), stored
/// in the native play history so it survives reinstalls of the WebView.
///
/// A song is recorded when playback moves to another song after at least
/// ten seconds of accumulated local playback. Nothing is recorded while
/// controlling another device.
@MainActor
@Perceptible
public final class ListeningHistoryStore {
    public private(set) var songs: [Song] = []

    @PerceptionIgnored public let preferences: PreferencesService
    /// Entries kept; from `HistorySettings.maxSize`.
    @PerceptionIgnored public var maxSize = HistorySettings().maxSize
    @PerceptionIgnored private var entries: [PlayHistoryEntry] = [] {
        didSet { songs = entries.map(\.song) }
    }
    @PerceptionIgnored private var trackedSong: Song?
    @PerceptionIgnored private var startedAt: Date?
    @PerceptionIgnored private var accumulatedPlayback: TimeInterval = 0
    @PerceptionIgnored private var playingSince: Date?

    public init(preferences: PreferencesService) {
        self.preferences = preferences
    }

    public func load() {
        let values = (try? preferences.getPlayHistory(limit: max(0, maxSize))) ?? []
        entries = values.compactMap(PlayHistoryEntry.init(json:))
    }

    /// Adds a listen at the front and trims to `maxSize`.
    public func record(_ song: Song, startedAt: Date = Date()) {
        var next = entries
        if next.first?.song.id != song.id {
            next.insert(PlayHistoryEntry(song: song, startedAt: startedAt), at: 0)
        }
        entries = Array(next.prefix(max(0, maxSize)))
        save()
    }

    /// Puts the library's copies in the place of the previews of these IDs.
    public func replace(with copies: [String: Song]) {
        guard songs.contains(where: { copies[$0.id] != nil }) else { return }
        entries = entries.map { entry in
            var entry = entry
            entry.song = copies[entry.song.id] ?? entry.song
            return entry
        }
        save()
    }

    public func remove(at index: Int) {
        guard entries.indices.contains(index) else { return }
        entries.remove(at: index)
        save()
    }

    public func clear() {
        entries = []
        try? preferences.clearPlayHistory()
        resetTracking()
    }

    public func reset() {
        entries = []
        resetTracking()
    }

    /// Feeds playback changes. Call on every song, play state or target
    /// change; `now` is injectable for tests.
    public func trackPlayback(
        song: Song?,
        isPlaying: Bool,
        isRemote: Bool,
        now: Date = Date()
    ) {
        if trackedSong?.id != song?.id {
            finishInterval(at: now)
            if let trackedSong, accumulatedPlayback >= 10 {
                record(trackedSong, startedAt: startedAt ?? now)
            }
            trackedSong = nil
            accumulatedPlayback = 0
            playingSince = nil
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
        accumulatedPlayback = 0
        playingSince = nil
    }

    private func save() {
        do {
            try preferences.clearPlayHistory()
            for entry in entries.reversed() {
                try preferences.addToPlayHistory(
                    songJSON: try entry.json(),
                    maxSize: max(0, maxSize)
                )
            }
        } catch {
            NativeLogger.shared.error(
                "failed to save listening history: \(error)",
                source: "ListeningHistory"
            )
        }
    }
}
