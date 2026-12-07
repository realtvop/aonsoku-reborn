import AonsokuCoreGenerated
import Foundation

/// Album sections on Home, in display order after the carousel and pins.
public enum HomeSection: String, CaseIterable, Identifiable, Hashable, Sendable {
    case recentlyPlayed
    case mostPlayed
    case recentlyAdded
    case explore

    public var id: String { rawValue }

    public var titleKey: String { "home.\(rawValue)" }

    /// The full list that "See All" opens.
    public var listFilter: AlbumListFilter {
        switch self {
        case .recentlyPlayed: .recentlyPlayed
        case .mostPlayed: .mostPlayed
        case .recentlyAdded: .recentlyAdded
        case .explore: .random
        }
    }

    /// Albums per section (web `HOME_SECTION_SIZE`).
    public static let size = 16
    /// Albums in the Home carousel.
    public static let carouselSize = 10
}

/// Library reads for the native UI.
///
/// Lists read the synced local library (`LibraryService`), so they work
/// offline and page instantly. Before the first sync has finished they fall
/// back to the server. Details are read from the server when online, for
/// fields the local library does not keep, and fall back to the local copy
/// when offline or on a connectivity failure. `cached*` variants return the
/// local copy immediately so screens can render before the server replies.
///
/// Mirrors the web native list paths (`src/service/*`, `src/native/data/*`,
/// `src/lib/offlineQueryClient.ts`).
public final class LibraryRepository: @unchecked Sendable {
    public let api: any SubsonicAPI
    public let library: LibraryService
    public let connectivity: any Connectivity
    /// The signed-in server type (`navidrome`, `lms`, ...), read from any
    /// thread. Navidrome needs `""` to list everything through `search3`.
    public let serverType: @Sendable () -> String?
    public let favoritesPlaylistName: @Sendable () -> String
    let coreLibrary: (@Sendable () async throws -> LibraryClient)?
    let coreSubsonic: (@Sendable () async throws -> SubsonicClient)?
    private let coreSyncDate: (@Sendable () async throws -> Date?)?

    public init(
        api: any SubsonicAPI,
        library: LibraryService = AppServices.shared.library,
        connectivity: any Connectivity,
        serverType: @escaping @Sendable () -> String? = { nil },
        favoritesPlaylistName: @escaping @Sendable () -> String = { "Favorite Songs" },
        coreLibrary: (@Sendable () async throws -> LibraryClient)? = nil,
        coreSubsonic: (@Sendable () async throws -> SubsonicClient)? = nil,
        coreSyncDate: (@Sendable () async throws -> Date?)? = nil
    ) {
        self.api = api
        self.library = library
        self.connectivity = connectivity
        self.serverType = serverType
        self.favoritesPlaylistName = favoritesPlaylistName
        self.coreLibrary = coreLibrary
        self.coreSubsonic = coreSubsonic
        self.coreSyncDate = coreSyncDate
    }

    // MARK: - Lists

    /// The longest page to ask for. A list that needs all of its items at
    /// once, such as one grouped by letter, loads pages of this size.
    public static let wholeList = Int(Int32.max)

    /// Albums for a list screen. Sort and direction follow the web
    /// `sortMap`: newest and recent descending, byYear newest first unless
    /// `newestFirst` is false, random shuffled. `.search` matches every word.
    public func albums(
        _ filter: AlbumListFilter,
        offset: Int,
        limit: Int
    ) async throws -> LibraryPage<Album> {
        try await albums(AlbumListQuery(filter: filter), offset: offset, limit: limit)
    }

    /// Albums for a list screen that can be searched and reversed. Before
    /// the first sync the server searches by relevance and only reverses
    /// release years.
    public func albums(
        _ query: AlbumListQuery,
        offset: Int,
        limit: Int
    ) async throws -> LibraryPage<Album> {
        if let coreLibrary {
            let page = try await coreRequest {
                try await localAlbums(query, offset: offset, limit: limit, client: coreLibrary())
            }
            if try await useCoreResult(hasRows: page.total > 0) { return page }
        } else if isLocalReady {
            return try await localAlbums(query, offset: offset, limit: limit)
        }
        return try await serverAlbums(query, offset: offset, limit: limit)
    }

    /// The songs of `albums`, album by album, until there are `limit`.
    public func songs(ofAlbums albums: [Album], limit: Int) async throws -> [Song] {
        let isLocalReady = isLocalReady
        var songs: [Song] = []
        for album in albums where songs.count < limit {
            try Task.checkCancellation()
            if isLocalReady || coreLibrary != nil, let cached = await cachedAlbum(id: album.id) {
                songs += cached.songs
            } else {
                songs += try await self.album(id: album.id).songs
            }
        }
        return Array(songs.prefix(limit))
    }

    /// Artists by name. `starredOnly` lists favorite artists.
    public func artists(
        search: String = "",
        starredOnly: Bool = false,
        offset: Int,
        limit: Int
    ) async throws -> LibraryPage<Artist> {
        if let coreLibrary {
            let client = try await coreLibrary()
            let values = try await corePages { offset, limit in
                try await client.queryArtists(.init(favoritesOnly: starredOnly, limit: limit, offset: offset, search: search))
            }.map(\.mediaValue)
            if try await useCoreResult(hasRows: !values.isEmpty) {
                return LibraryOrder.artists(values).page(offset: offset, limit: limit)
            }
        } else if isLocalReady {
            let all = try library.artists(
                limit: Int.max,
                filter: LibraryArtistFilter(
                    search: search,
                    starredOnly: starredOnly
                )
            ).items.map(\.mediaValue)
            return LibraryOrder.artists(all).page(offset: offset, limit: limit)
        }

        let all = try await (starredOnly ? api.starred().artists : api.artists())
        let filtered = all.filter { search.matchesEveryWord(in: [$0.name]) }
        return LibraryOrder.artists(filtered).page(offset: offset, limit: limit)
    }

    public func songs(
        _ query: SongListQuery,
        offset: Int,
        limit: Int
    ) async throws -> LibraryPage<Song> {
        if let coreLibrary {
            let page = try await coreRequest {
                try await coreSongs(query, client: coreLibrary(), offset: offset, limit: limit)
            }
            if try await useCoreResult(hasRows: page.total > 0) { return page }
        } else if isLocalReady {
            return try localSongs(query, offset: offset, limit: limit)
        }
        return try await serverSongs(query, offset: offset, limit: limit)
    }

    /// Genres by name, with song and album counts.
    public func genres() async throws -> [Genre] {
        if let coreLibrary {
            let values = try await coreRequest { try await coreLibrary().queryGenres(.init()).map(\.mediaValue) }
            if try await useCoreResult(hasRows: !values.isEmpty) {
                return values.sorted { $0.name.localizedAscending($1.name) }
            }
        }
        let genres = if coreLibrary == nil, isLocalReady {
            try library.genres().map(\.mediaValue)
        } else {
            try await api.genres()
        }
        return genres.sorted { $0.name.localizedAscending($1.name) }
    }

    /// The user's playlists, most recently changed first.
    public func playlists() async throws -> [Playlist] {
        if let coreLibrary {
            let client = try await coreLibrary()
            // The views already present Favorite Songs separately.
            let rows = try await corePages { offset, limit in
                try await client.queryPlaylists(.init(limit: limit, offset: offset))
            }.filter { $0.id != Playlist.favoritesID }
            if try await useCoreResult(hasRows: !rows.isEmpty) {
                return rows.map(\.mediaValue).sorted(by: Self.playlistOrder)
            }
        }
        let values = if coreLibrary == nil, isLocalReady {
            try library.playlists(limit: Int.max).items.map(\.mediaValue)
        } else {
            try await api.playlists()
        }
        return values.sorted(by: Self.playlistOrder)
    }

    // MARK: - Details

    public func album(id: String) async throws -> AlbumDetail {
        try await detail(server: {
            if let coreSubsonic {
                return try await coreRequest { try await coreSubsonic().getAlbum(.init(id: id)).mediaValue }
            }
            return try await api.album(id: id)
        }, cached: {
            await cachedAlbum(id: id)
        })
    }

    public func cachedAlbum(id: String) async -> AlbumDetail? {
        if let coreLibrary {
            guard let client = try? await coreLibrary(),
                  let songs = try? await corePages({ offset, limit in
                      try await client.querySongs(.init(albumId: id, limit: limit, offset: offset, sort: .albumOrder))
                  }),
                  let album = try? await findCoreAlbum(id: id, title: songs.first?.album, client: client) else { return nil }
            return AlbumDetail(album: album, songs: songs.map(\.mediaValue))
        }
        return try? library.album(id: id).map {
            AlbumDetail(
                album: $0.album.mediaValue,
                songs: $0.songs.map(\.mediaValue)
            )
        }
    }

    /// The artist and their albums, newest first (discography).
    public func artist(id: String) async throws -> ArtistDetail {
        try await detail(server: {
            let result: ArtistDetail
            if let coreSubsonic {
                result = try await coreRequest { try await coreSubsonic().getArtist(.init(id: id)).mediaValue }
            } else {
                result = try await api.artist(id: id)
            }
            return ArtistDetail(
                artist: result.artist,
                albums: result.albums.sorted(by: Self.albumYearOrder)
            )
        }, cached: {
            await cachedArtist(id: id)
        })
    }

    public func cachedArtist(id: String) async -> ArtistDetail? {
        if let coreLibrary {
            guard let client = try? await coreLibrary(),
                  let albums = try? await corePages({ offset, limit in
                      try await client.queryAlbums(.init(artistId: id, limit: limit, offset: offset, sort: .yearNewest))
                  }),
                  let artist = try? await findCoreRow(id: id, idOf: \.id, load: { offset, limit in
                      try await client.queryArtists(.init(limit: limit, offset: offset, search: albums.first?.artist))
                  }) else { return nil }
            return ArtistDetail(artist: artist.mediaValue, albums: albums.map(\.mediaValue).sorted(by: Self.albumYearOrder))
        }
        guard let artist = try? library.artist(id: id)?.mediaValue else { return nil }
        let page = try? library.albums(
            limit: Int.max,
            filter: LibraryAlbumFilter(
                artistId: id,
                sortBy: "year",
                sortOrder: "desc"
            )
        )
        return ArtistDetail(
            artist: artist,
            albums: page?.items.map(\.mediaValue).sorted(by: Self.albumYearOrder) ?? []
        )
    }

    public func playlist(id: String) async throws -> PlaylistDetail {
        if id == Playlist.favoritesID {
            if let coreLibrary {
                let songs = try await corePlaylistSongs(id: id, client: coreLibrary())
                if try await useCoreResult(hasRows: !songs.isEmpty) {
                    return Self.favoritesPlaylistDetail(name: favoritesPlaylistName(), songs: songs)
                }
            } else if isLocalReady {
                return try localFavoritesPlaylistDetail()
            }
            return try await detail(server: {
                let songs = try await api.starred().songs.sorted {
                    ($0.starred ?? .distantPast) > ($1.starred ?? .distantPast)
                }
                return Self.favoritesPlaylistDetail(name: favoritesPlaylistName(), songs: songs)
            }, cached: {
                await cachedPlaylist(id: id)
            })
        }
        return try await detail(server: {
            if let coreSubsonic {
                return try await coreRequest { try await coreSubsonic().getPlaylist(.init(id: id)).mediaValue }
            }
            return try await api.playlist(id: id)
        }, cached: {
            await cachedPlaylist(id: id)
        })
    }

    public func cachedPlaylist(id: String) async -> PlaylistDetail? {
        if let coreLibrary {
            guard let client = try? await coreLibrary(),
                  let songs = try? await corePlaylistSongs(id: id, client: client) else { return nil }
            if id == Playlist.favoritesID {
                return Self.favoritesPlaylistDetail(name: favoritesPlaylistName(), songs: songs)
            }
            guard let playlist = try? await findCoreRow(id: id, idOf: \.id, load: { offset, limit in
                try await client.queryPlaylists(.init(limit: limit, offset: offset))
            }) else { return nil }
            return PlaylistDetail(playlist: playlist.mediaValue, songs: songs)
        }
        if id == Playlist.favoritesID {
            return isLocalReady ? (try? localFavoritesPlaylistDetail()) : nil
        }
        return try? library.playlist(id: id)?.mediaValue
    }

    public func song(id: String) async throws -> Song {
        try await detail(server: { try await api.song(id: id) }, cached: {
            if coreLibrary != nil { return try? await coreSongsByID([id]).first }
            return try? library.songs(ids: [id]).first?.mediaValue
        })
    }

    /// Songs for `ids` in the same order, from the local library first and
    /// the server for misses. Unknown ids are skipped.
    public func songs(ids: [String]) async throws -> [Song] {
        guard !ids.isEmpty else { return [] }
        let local = if coreLibrary != nil {
            try await coreSongsByID(Set(ids))
        } else {
            (try? library.songs(ids: ids))?.map(\.mediaValue) ?? []
        }
        var byId = Dictionary(local.map { ($0.id, $0) }, uniquingKeysWith: { _, latest in latest })
        if connectivity.isOnline {
            for id in ids where byId[id] == nil {
                do {
                    byId[id] = try await api.song(id: id)
                } catch let error as SubsonicAPIError {
                    if case .notFound = error { continue }
                    throw error
                }
            }
        }
        return ids.compactMap { byId[$0] }
    }

    /// Album notes and links; nil offline or when the server has none.
    public func albumInfo(id: String) async -> AlbumInfo? {
        guard connectivity.isOnline else { return nil }
        return try? await api.albumInfo(id: id)
    }

    /// Biography, image and similar artists; nil offline or when the server
    /// has none.
    public func artistInfo(id: String) async -> ArtistInfo? {
        guard connectivity.isOnline else { return nil }
        return try? await api.artistInfo(id: id)
    }

    /// Most popular songs by the artist; empty offline.
    public func topSongs(artistName: String, count: Int = 10) async -> [Song] {
        guard connectivity.isOnline else { return [] }
        return (try? await api.topSongs(artistName: artistName, count: count)) ?? []
    }

    // MARK: - Home and search

    /// Local-only results for seeding Home before its online refresh.
    func cachedHomeAlbums(_ section: HomeSection, size: Int) throws -> [Album] {
        try localHomeAlbums(section, size: size)
    }

    /// Albums for a Home section (web `useHomeData`): the server lists when
    /// online, else the local library (newest by created, frequent by summed
    /// play count, recent by last played, random shuffled).
    public func homeAlbums(_ section: HomeSection, size: Int, fallbackToLocal: Bool = true) async throws -> [Album] {
        if connectivity.isOnline {
            do {
                let type: AlbumListType = switch section {
                case .recentlyPlayed: .recent
                case .mostPlayed: .frequent
                case .recentlyAdded: .newest
                case .explore: .random
                }
                return try await api.albumList(
                    type,
                    size: size,
                    offset: 0,
                    fromYear: nil,
                    toYear: nil,
                    genre: nil
                )
            } catch let error as SubsonicAPIError where error.isConnectivityFailure {
                guard fallbackToLocal else { throw error }
                return try localHomeAlbums(section, size: size)
            }
        }
        guard fallbackToLocal else { throw SubsonicAPIError.offline }
        return try localHomeAlbums(section, size: size)
    }

    /// Prefer the account's local library for the Home carousel; the server
    /// is needed only before local album metadata is available.
    public func carouselAlbums(size: Int = HomeSection.carouselSize, fallbackToLocal: Bool = true) async throws -> [Album] {
        if let albums = try? cachedHomeAlbums(.explore, size: size), !albums.isEmpty {
            return albums
        }
        if connectivity.isOnline {
            do {
                return try await api.albumList(
                    .random,
                    size: size,
                    offset: 0,
                    fromYear: nil,
                    toYear: nil,
                    genre: nil
                )
            } catch let error as SubsonicAPIError where error.isConnectivityFailure {
                guard fallbackToLocal else { throw error }
            }
        }
        guard fallbackToLocal else { throw SubsonicAPIError.offline }
        return try localHomeAlbums(.explore, size: size)
    }

    /// `search3` when online; otherwise a local search where every word must
    /// match. Returns up to `limit` of each kind.
    public func search(_ text: String, limit: Int = 20) async throws -> SearchResults {
        let query = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !query.isEmpty else { return SearchResults() }
        if connectivity.isOnline {
            return try await searchServer(
                query,
                page: SearchPage(
                    artistCount: limit,
                    albumCount: limit,
                    songCount: limit
                )
            )
        }
        if let coreLibrary {
            return try await coreRequest {
                let result = try await coreLibrary().search(.init(limit: Int64(limit), query: query))
                return SearchResults(
                    artists: result.artists.map(\.mediaValue),
                    albums: result.albums.map(\.mediaValue), songs: result.songs.map(\.mediaValue)
                )
            }
        }
        let result = try library.search(
            query: query,
            artistCount: limit,
            albumCount: limit,
            songCount: limit
        )
        return SearchResults(
            artists: result.artists.map(\.mediaValue),
            albums: result.albums.map(\.mediaValue),
            songs: result.songs.map(\.mediaValue)
        )
    }

    public func randomSongs(size: Int, genre: String? = nil) async throws -> [Song] {
        if connectivity.isOnline {
            return try await api.randomSongs(
                size: size,
                genre: genre,
                fromYear: nil,
                toYear: nil
            )
        }
        if let coreLibrary {
            let client = try await coreLibrary()
            let songs = try await corePages { offset, limit in
                try await client.querySongs(.init(genre: genre, limit: limit, offset: offset))
            }
            return songs.shuffled().prefix(max(0, size)).map(\.mediaValue)
        }
        let page = try library.songs(
            limit: Int.max,
            filter: LibrarySongFilter(genre: genre)
        )
        return Array(page.items.map(\.mediaValue).shuffled().prefix(size))
    }

    public func playlistSongs(id: String) async throws -> [Song] {
        if let coreLibrary { return try await corePlaylistSongs(id: id, client: coreLibrary()) }
        return try await playlist(id: id).songs
    }

    func coreStarredPlaylistSongIDs() async throws -> Set<String> {
        guard let coreLibrary else { return [] }
        let client = try await coreLibrary()
        let playlists = try await corePages { offset, limit in
            try await client.queryPlaylists(.init(favoritesOnly: true, limit: limit, offset: offset))
        }
        var ids: Set<String> = []
        for playlist in playlists where playlist.id != Playlist.favoritesID {
            try Task.checkCancellation()
            let songs = try await corePlaylistSongs(id: playlist.id, client: client)
            // Sync may have saved the playlist summary before its entries.
            guard songs.count >= playlist.songCount else { throw CoreHostFailure(.other) }
            ids.formUnion(songs.map(\.id))
        }
        return ids
    }

    func coreCarPlayRecentSongs() async throws -> [Song] {
        guard let coreLibrary else { return [] }
        let client = try await coreLibrary()
        return try await corePages { offset, limit in
            try await client.querySongs(.init(limit: limit, offset: offset))
        }.map(\.mediaValue).filter { $0.played != nil }.sorted {
            let left = $0.played ?? .distantPast
            let right = $1.played ?? .distantPast
            return left == right ? $0.id < $1.id : left > right
        }
    }

    public func createPlaylist(name: String, songIds: [String]) async throws -> Playlist? {
        if let coreLibrary {
            let id = try await coreRequest {
                try await coreLibrary().createPlaylist(.init(rpcName: name, songIds: songIds))
            }
            if let id {
                if let detail = await cachedPlaylist(id: id) { return detail.playlist }
                return try await playlist(id: id).playlist
            }
        } else if let created = try await api.createPlaylist(name: name, songIds: songIds) {
            return created.playlist
        }
        return try await api.playlists()
            .filter { $0.name == name }
            .max { ($0.created ?? .distantPast) < ($1.created ?? .distantPast) }
    }

    public func updatePlaylist(id: String, changes: PlaylistChanges) async throws {
        guard id != Playlist.favoritesID else { throw SubsonicAPIError.unsupported }
        if let coreLibrary {
            try await coreRequest {
                try await coreLibrary().updatePlaylist(.init(
                    comment: changes.comment, id: id, isPublic: changes.isPublic, rpcName: changes.name,
                    songIdsToAdd: changes.songIdsToAdd, songIndexesToRemove: changes.songIndexesToRemove.map(Int64.init)
                ))
            }
        } else {
            try await api.updatePlaylist(id: id, changes: changes)
        }
    }

    public func deletePlaylist(id: String) async throws {
        guard id != Playlist.favoritesID else { throw SubsonicAPIError.unsupported }
        if let coreLibrary {
            try await coreRequest { try await coreLibrary().deletePlaylist(.init(id: id)) }
        } else {
            try await api.deletePlaylist(id: id)
        }
    }

    public func star(_ target: StarTarget) async throws {
        if let coreSubsonic {
            try await coreRequest { try await coreSubsonic().star(target.coreValue) }
        } else {
            try await api.star(target)
        }
    }

    public func unstar(_ target: StarTarget) async throws {
        if let coreSubsonic {
            try await coreRequest { try await coreSubsonic().unstar(target.coreValue) }
        } else {
            try await api.unstar(target)
        }
    }

    func coreStarredIds() async throws -> LibraryStarredIds? {
        guard let coreLibrary else { return nil }
        let client = try await coreLibrary()
        async let songs = corePlaylistSongs(id: Playlist.favoritesID, client: client)
        async let albums = corePages { offset, limit in
            try await client.queryAlbums(.init(favoritesOnly: true, limit: limit, offset: offset))
        }
        async let artists = corePages { offset, limit in
            try await client.queryArtists(.init(favoritesOnly: true, limit: limit, offset: offset))
        }
        return try await LibraryStarredIds(
            songIds: Set(songs.map(\.id)), albumIds: Set(albums.map(\.id)), artistIds: Set(artists.map(\.id))
        )
    }

    func coreCoverArtIDs(useAlbumCoverForSongs: Bool) async throws -> [String] {
        guard let coreLibrary else { return [] }
        let client = try await coreLibrary()
        let artists = try await corePages { offset, limit in
            try await client.queryArtists(.init(limit: limit, offset: offset))
        }
        let albums = try await corePages { offset, limit in
            try await client.queryAlbums(.init(limit: limit, offset: offset))
        }
        let playlists = try await corePages { offset, limit in
            try await client.queryPlaylists(.init(limit: limit, offset: offset))
        }
        var ids = artists.compactMap(\.coverArt) + albums.compactMap(\.coverArt) + playlists.compactMap(\.coverArt)
        if serverType()?.lowercased() != "lms" { ids += artists.map(\.id) }
        if useAlbumCoverForSongs {
            ids += albums.map(\.id)
        } else {
            let songs = try await corePages { offset, limit in
                try await client.querySongs(.init(limit: limit, offset: offset))
            }
            ids += songs.compactMap(\.coverArt)
        }
        var seen = Set<String>()
        return ids.filter { !$0.isEmpty && seen.insert($0).inserted }
    }

    // MARK: - Server

    public func scanStatus() async throws -> ScanStatus {
        try await api.scanStatus()
    }

    public func startScan() async throws -> ScanStatus {
        try await api.startScan()
    }
}

private extension LibraryRepository {
    /// The most items a server is asked for at a time (Subsonic's own limit).
    static let serverPageLimit = 500

    var isLocalReady: Bool { library.availability().available }

    func useCoreResult(hasRows: Bool) async throws -> Bool {
        if hasRows || !connectivity.isOnline || coreSyncDate == nil { return true }
        return try await coreSyncDate?() != nil
    }

    func searchServer(_ query: String, page: SearchPage) async throws -> SearchResults {
        guard let coreSubsonic else { return try await api.search(query, page: page) }
        return try await coreRequest {
            try await coreSubsonic().search3(.init(
                albumCount: Int64(page.albumCount), albumOffset: Int64(page.albumOffset),
                artistCount: Int64(page.artistCount), artistOffset: Int64(page.artistOffset),
                query: query, songCount: Int64(page.songCount), songOffset: Int64(page.songOffset)
            )).mediaValue
        }
    }

    func serverAlbumList(
        _ type: AlbumListType, size: Int, offset: Int, fromYear: Int?, toYear: Int?, genre: String?
    ) async throws -> [Album] {
        guard let coreSubsonic, let coreType = AlbumListOptionsType(rawValue: type.rawValue) else {
            return try await api.albumList(type, size: size, offset: offset, fromYear: fromYear, toYear: toYear, genre: genre)
        }
        return try await coreRequest {
            try await coreSubsonic().getAlbumList(.init(
                fromYear: fromYear.map(Int64.init), genre: genre, offset: Int64(offset),
                size: Int64(size), toYear: toYear.map(Int64.init), type: coreType
            )).map(\.mediaValue)
        }
    }

    func coreSongs(_ query: SongListQuery, client: LibraryClient, offset: Int, limit: Int) async throws -> LibraryPage<Song> {
        let favorites = query.favoritesOnly || query.scope == .favorites
        if case let .album(id) = query.scope {
            let songs = try await corePages { offset, limit in
                try await client.querySongs(.init(
                    albumId: id, favoritesOnly: favorites, limit: limit, offset: offset,
                    search: query.search, sort: .albumOrder
                ))
            }
            return songs.map(\.mediaValue).page(offset: offset, limit: limit)
        }
        let genre: String? = if case let .genre(name) = query.scope { name } else { nil }
        let songs = try await corePages { offset, limit in
            try await client.querySongs(.init(
                favoritesOnly: favorites, genre: genre, limit: limit, offset: offset, search: query.search
            ))
        }.map(\.mediaValue)
        let filtered: [Song]
        if case let .artist(id, _) = query.scope {
            let albums = try await corePages { offset, limit in
                try await client.queryAlbums(.init(artistId: id, limit: limit, offset: offset))
            }
            let albumIds = Set(albums.map(\.id))
            filtered = songs.filter { $0.artistId == id || $0.albumId.map(albumIds.contains) == true }
        } else {
            filtered = songs
        }
        return LibraryOrder.songs(filtered, by: query.sort, ascending: query.ascending)
            .page(offset: offset, limit: limit)
    }

    func corePlaylistSongs(id: String, client: LibraryClient) async throws -> [Song] {
        try await corePages { offset, limit in
            try await client.queryPlaylistSongs(.init(id: id, limit: limit, offset: offset))
        }.map(\.mediaValue)
    }

    func coreSongsByID(_ ids: Set<String>) async throws -> [Song] {
        guard let coreLibrary else { return [] }
        let client = try await coreLibrary()
        var songs: [Song] = []
        var offset: Int64 = 0
        while songs.count < ids.count {
            let page = try await coreRequest { try await client.querySongs(.init(limit: 500, offset: offset)) }
            songs += page.filter { ids.contains($0.id) }.map(\.mediaValue)
            if page.count < 500 { break }
            offset += Int64(page.count)
        }
        return songs
    }

    func findCoreAlbum(id: String, title: String?, client: LibraryClient) async throws -> Album? {
        try await findCoreRow(id: id, idOf: \.id, load: { offset, limit in
            try await client.queryAlbums(.init(limit: limit, offset: offset, search: title))
        })?.mediaValue
    }

    func findCoreRow<Row>(
        id: String, idOf: KeyPath<Row, String>, load: (Int64, Int64) async throws -> [Row]
    ) async throws -> Row? {
        var offset: Int64 = 0
        while true {
            let page = try await coreRequest { try await load(offset, 500) }
            if let row = page.first(where: { $0[keyPath: idOf] == id }) { return row }
            if page.count < 500 { return nil }
            offset += Int64(page.count)
        }
    }

    func corePages<Row>(_ load: (Int64, Int64) async throws -> [Row]) async throws -> [Row] {
        var values: [Row] = []
        while true {
            try Task.checkCancellation()
            let page = try await coreRequest { try await load(Int64(values.count), 500) }
            values += page
            if page.count < 500 { return values }
        }
    }

    func localAlbums(
        _ query: AlbumListQuery,
        offset: Int,
        limit: Int,
        client: LibraryClient? = nil
    ) async throws -> LibraryPage<Album> {
        if case let .search(text) = query.filter, SearchHelper.tokenize(text).isEmpty {
            return LibraryPage(items: [], total: 0, hasMore: false)
        }
        var localFilter = LibraryAlbumFilter(
            search: query.search,
            starredOnly: query.favoritesOnly ? true : nil
        )
        // Lists by name are ordered here: the database compares bytes, which
        // would split a letter's group.
        var isByName = false
        var isByArtist = false
        var isDescending = false
        var sort = AlbumQuerySort.rpcName
        switch query.filter {
        case .alphabeticalByName:
            isByName = true
        case .alphabeticalByArtist:
            isByName = true
            isByArtist = true
        case .recentlyAdded:
            localFilter.sortBy = "created"
            sort = .recentlyAdded
            isDescending = true
        case .recentlyPlayed:
            localFilter.sortBy = "played"
            sort = .recentlyPlayed
            isDescending = true
        case .mostPlayed:
            localFilter.sortBy = "playCount"
            sort = .mostPlayed
            isDescending = true
        case .random:
            localFilter.sortBy = "random"
            sort = .random
        case .favorites:
            localFilter.starredOnly = true
            localFilter.sortBy = "starredAt"
            sort = .starred
            isDescending = true
        case let .byYear(newestFirst):
            localFilter.sortBy = "year"
            isDescending = newestFirst
        case let .byGenre(name):
            localFilter.genre = name
            isByName = true
        case let .discography(artistId):
            localFilter.artistId = artistId
            localFilter.sortBy = "year"
            isDescending = true
        case let .search(text):
            localFilter.search = text
            isByName = true
        }
        isDescending = isDescending != query.isReversed
        if let client {
            if localFilter.sortBy == "year" { sort = isDescending ? .yearNewest : .yearOldest }
            // SQL's random order cannot be paged repeatedly without repeats.
            if sort == .random {
                let limit = min(max(0, limit), Self.wholeList)
                let values = try await client.queryAlbums(.init(
                    favoritesOnly: localFilter.starredOnly, limit: Int64(limit) + 1,
                    offset: Int64(max(0, offset)), search: localFilter.search, sort: sort
                )).map(\.mediaValue)
                return values.lookaheadPage(offset: offset, limit: limit)
            }
            let values = try await corePages { offset, limit in
                try await client.queryAlbums(.init(
                    artistId: localFilter.artistId, ascending: !isDescending,
                    favoritesOnly: localFilter.starredOnly, genre: localFilter.genre,
                    limit: limit, offset: offset, search: localFilter.search, sort: sort
                ))
            }.map(\.mediaValue)
            let albums = isByName ? LibraryOrder.albums(values, byArtist: isByArtist, ascending: !isDescending) : values
            return albums.page(offset: offset, limit: limit)
        }
        if isByName {
            let all = try library.albums(limit: Int.max, filter: localFilter)
                .items.map(\.mediaValue)
            return LibraryOrder.albums(all, byArtist: isByArtist, ascending: !isDescending)
                .page(offset: offset, limit: limit)
        }
        localFilter.sortOrder = isDescending ? "desc" : "asc"
        return try library.albums(
            limit: limit,
            offset: offset,
            filter: localFilter
        ).map(\.mediaValue)
    }

    func serverAlbums(
        _ query: AlbumListQuery,
        offset: Int,
        limit: Int
    ) async throws -> LibraryPage<Album> {
        if query.favoritesOnly, query.filter != .favorites {
            return try await serverFavoriteAlbums(query, offset: offset, limit: limit)
        }
        var filter = query.filter
        if !SearchHelper.tokenize(query.search).isEmpty {
            filter = .search(query.search)
        } else if case let .byYear(newestFirst) = filter {
            filter = .byYear(newestFirst: newestFirst != query.isReversed)
        }
        let pageLimit = min(limit, Self.serverPageLimit)
        switch filter {
        case let .discography(artistId):
            let detail = try await artist(id: artistId)
            let albums = detail.albums.sorted(by: Self.albumYearOrder)
            return (query.isReversed ? albums.reversed() : albums).page(
                offset: offset,
                limit: limit
            )
        case let .search(text):
            guard !SearchHelper.tokenize(text).isEmpty else {
                return LibraryPage(items: [], total: 0, hasMore: false)
            }
            let result = try await searchServer(text, page: .albums(count: pageLimit, offset: offset))
            return result.albums.serverPage(offset: offset, limit: pageLimit)
        default:
            let request: (AlbumListType, Int?, Int?, String?)
            switch filter {
            case .alphabeticalByName:
                request = (.alphabeticalByName, nil, nil, nil)
            case .alphabeticalByArtist:
                request = (.alphabeticalByArtist, nil, nil, nil)
            case .recentlyAdded:
                request = (.newest, nil, nil, nil)
            case .recentlyPlayed:
                request = (.recent, nil, nil, nil)
            case .mostPlayed:
                request = (.frequent, nil, nil, nil)
            case .random:
                request = (.random, nil, nil, nil)
            case .favorites:
                request = (.starred, nil, nil, nil)
            case let .byYear(newestFirst):
                request = newestFirst
                    ? (.byYear, Calendar.current.component(.year, from: Date()), 0, nil)
                    : (.byYear, 0, Calendar.current.component(.year, from: Date()), nil)
            case let .byGenre(name):
                request = (.byGenre, nil, nil, name)
            case .discography, .search:
                throw SubsonicAPIError.unsupported
            }
            let items = try await serverAlbumList(
                request.0,
                size: pageLimit,
                offset: offset,
                fromYear: request.1,
                toYear: request.2,
                genre: request.3
            )
            return items.serverPage(offset: offset, limit: pageLimit)
        }
    }

    func localSongs(
        _ query: SongListQuery,
        offset: Int,
        limit: Int
    ) throws -> LibraryPage<Song> {
        if case let .album(id) = query.scope {
            let songs = try library.album(id: id)?.songs.map(\.mediaValue) ?? []
            let filtered = songs
                .filter { !query.favoritesOnly || $0.starred != nil }
                .filter { query.search.matchesEveryWord(in: [$0.title, $0.artist, $0.album]) }
            return filtered.page(offset: offset, limit: limit)
        }

        if case let .artist(id, _) = query.scope {
            let albumIds = Set(try library.albums(
                limit: Int.max,
                filter: LibraryAlbumFilter(artistId: id)
            ).items.map(\.id))
            let songs = try library.songs(limit: Int.max).items.map(\.mediaValue)
            let filtered = songs
                .filter { $0.artistId == id || $0.albumId.map(albumIds.contains) == true }
                .filter { !query.favoritesOnly || $0.starred != nil }
                .filter { query.search.matchesEveryWord(in: [$0.title, $0.artist, $0.album]) }
            return LibraryOrder.songs(filtered, by: query.sort, ascending: query.ascending)
                .page(offset: offset, limit: limit)
        }

        var filter = LibrarySongFilter(search: query.search)
        if query.favoritesOnly || query.scope == .favorites {
            filter.starredOnly = true
        }
        switch query.scope {
        case .all, .favorites: break
        case let .genre(name): filter.genre = name
        case .artist, .album: break
        }
        // The newest songs come page by page out of the database. The other
        // orders it cannot give: it compares the bytes of names, and leaves
        // songs that are equal in any order.
        if query.sort == .recentlyAdded {
            filter.sortBy = "created"
            filter.sortOrder = query.ascending ? "asc" : "desc"
            return try library.songs(limit: limit, offset: offset, filter: filter).map(\.mediaValue)
        }
        let songs = try library.songs(limit: Int.max, filter: filter).items.map(\.mediaValue)
        return LibraryOrder.songs(songs, by: query.sort, ascending: query.ascending)
            .page(offset: offset, limit: limit)
    }

    func serverSongs(
        _ query: SongListQuery,
        offset: Int,
        limit: Int
    ) async throws -> LibraryPage<Song> {
        let values: [Song]
        let isKnownTotal: Bool
        let pageLimit = min(limit, Self.serverPageLimit)
        switch query.scope {
        case .all:
            if query.favoritesOnly {
                values = try await api.starred().songs
                isKnownTotal = true
            } else {
                let search = query.search.trimmingCharacters(in: .whitespacesAndNewlines)
                let text = search.isEmpty ? buildAllSongsQuery(serverType: serverType() ?? "") : search
                values = try await searchServer(text, page: .songs(count: pageLimit, offset: offset)).songs
                isKnownTotal = false
            }
        case .favorites:
            values = try await api.starred().songs
            isKnownTotal = true
        case let .artist(id, _):
            let artist = try await artist(id: id)
            var songs: [Song] = []
            for album in artist.albums {
                songs += try await self.album(id: album.id).songs
            }
            values = query.favoritesOnly ? songs.filter { $0.starred != nil } : songs
            isKnownTotal = true
        case let .album(id):
            let songs = try await album(id: id).songs
                .filter { !query.favoritesOnly || $0.starred != nil }
                .filter { query.search.matchesEveryWord(in: [$0.title, $0.artist, $0.album]) }
            return songs.page(offset: offset, limit: limit)
        case let .genre(name):
            if query.favoritesOnly {
                values = try await api.starred().songs.filter {
                    $0.genre == name || $0.genres.contains(name)
                }
                isKnownTotal = true
            } else {
                values = try await api.songsByGenre(name, count: pageLimit, offset: offset)
                isKnownTotal = false
            }
        }

        let matches = values
            .filter { query.search.matchesEveryWord(in: [$0.title, $0.artist, $0.album]) }
        let sorted = LibraryOrder.songs(matches, by: query.sort, ascending: query.ascending)
        return isKnownTotal
            ? sorted.page(offset: offset, limit: limit)
            : sorted.serverPage(offset: offset, limit: pageLimit)
    }

    func localFavoritesPlaylistDetail() throws -> PlaylistDetail {
        let songs = try library.songs(
            limit: Int.max,
            filter: LibrarySongFilter(starredOnly: true, sortBy: "starredAt", sortOrder: "desc")
        ).items.map(\.mediaValue)
        return Self.favoritesPlaylistDetail(name: favoritesPlaylistName(), songs: songs)
    }

    static func favoritesPlaylistDetail(name: String, songs: [Song]) -> PlaylistDetail {
        let playlist = Playlist.favorites(
            name: name,
            songCount: songs.count,
            duration: songs.reduce(0) { $0 + $1.duration },
            changed: songs.compactMap(\.starred).max()
        )
        return PlaylistDetail(playlist: playlist, songs: songs)
    }

    func serverFavoriteAlbums(
        _ query: AlbumListQuery,
        offset: Int,
        limit: Int
    ) async throws -> LibraryPage<Album> {
        var albums = try await api.starred().albums
        if !query.search.isEmpty {
            albums = albums.filter { query.search.matchesEveryWord(in: [$0.name, $0.artist]) }
        }
        switch query.filter {
        case let .byGenre(genre):
            albums = albums.filter { $0.genre == genre || $0.genres.contains(genre) }
        case let .discography(artistId):
            albums = albums.filter { $0.artistId == artistId }
        case let .search(text):
            guard !SearchHelper.tokenize(text).isEmpty else {
                return LibraryPage(items: [], total: 0, hasMore: false)
            }
            albums = albums.filter { text.matchesEveryWord(in: [$0.name, $0.artist]) }
        default:
            break
        }

        let ordered: [Album]
        switch query.filter {
        case .alphabeticalByName, .byGenre, .search:
            ordered = LibraryOrder.albums(albums, byArtist: false, ascending: !query.isReversed)
        case .alphabeticalByArtist:
            ordered = LibraryOrder.albums(albums, byArtist: true, ascending: !query.isReversed)
        case .recentlyAdded:
            ordered = albums.sorted {
                let lhs = $0.created ?? .distantPast
                let rhs = $1.created ?? .distantPast
                return query.isReversed ? lhs < rhs : lhs > rhs
            }
        case .recentlyPlayed:
            ordered = albums.sorted {
                let lhs = $0.played ?? .distantPast
                let rhs = $1.played ?? .distantPast
                return query.isReversed ? lhs < rhs : lhs > rhs
            }
        case .mostPlayed:
            ordered = albums.sorted {
                let lhs = $0.playCount ?? 0
                let rhs = $1.playCount ?? 0
                return query.isReversed ? lhs < rhs : lhs > rhs
            }
        case .favorites:
            ordered = albums.sorted {
                let lhs = $0.starred ?? .distantPast
                let rhs = $1.starred ?? .distantPast
                return query.isReversed ? lhs < rhs : lhs > rhs
            }
        case let .byYear(newestFirst):
            let descending = newestFirst != query.isReversed
            ordered = albums.sorted {
                let lhs = $0.year ?? 0
                let rhs = $1.year ?? 0
                if lhs != rhs { return descending ? lhs > rhs : lhs < rhs }
                return $0.name.localizedAscending($1.name)
            }
        case .discography:
            let base = albums.sorted(by: Self.albumYearOrder)
            ordered = query.isReversed ? base.reversed() : base
        case .random:
            ordered = albums.shuffled()
        }
        return ordered.page(offset: offset, limit: limit)
    }

    func detail<T: Sendable>(
        server: () async throws -> T,
        cached: () async -> T?
    ) async throws -> T {
        if !connectivity.isOnline {
            if let value = await cached() { return value }
            throw SubsonicAPIError.offline
        }
        do {
            return try await server()
        } catch let error as SubsonicAPIError {
            if error.isConnectivityFailure, let value = await cached() { return value }
            throw error
        }
    }

    func localHomeAlbums(_ section: HomeSection, size: Int) throws -> [Album] {
        if section == .explore {
            return try library.albums(limit: size, filter: LibraryAlbumFilter(sortBy: "random"))
                .items.map(\.mediaValue)
        }
        var albums = try library.albums(limit: Int.max).items.map(\.mediaValue)

        let songs = try library.songs(limit: Int.max).items.map(\.mediaValue)
        var playCounts: [String: Int] = [:]
        var playedDates: [String: Date] = [:]
        for song in songs {
            guard let albumId = song.albumId else { continue }
            playCounts[albumId, default: 0] += song.playCount ?? 0
            if let played = song.played,
               played > (playedDates[albumId] ?? .distantPast) {
                playedDates[albumId] = played
            }
        }

        switch section {
        case .recentlyPlayed:
            albums = albums
                .filter { max($0.played ?? .distantPast, playedDates[$0.id] ?? .distantPast) > .distantPast }
                .sorted {
                    max($0.played ?? .distantPast, playedDates[$0.id] ?? .distantPast)
                        > max($1.played ?? .distantPast, playedDates[$1.id] ?? .distantPast)
                }
        case .mostPlayed:
            albums = albums
                .filter { (playCounts[$0.id] ?? $0.playCount ?? 0) > 0 }
                .sorted {
                    (playCounts[$0.id] ?? $0.playCount ?? 0)
                        > (playCounts[$1.id] ?? $1.playCount ?? 0)
                }
        case .recentlyAdded:
            albums.sort { ($0.created ?? .distantPast) > ($1.created ?? .distantPast) }
        case .explore: break
        }
        return Array(albums.prefix(size))
    }

    static func albumYearOrder(_ lhs: Album, _ rhs: Album) -> Bool {
        if (lhs.year ?? 0) != (rhs.year ?? 0) { return (lhs.year ?? 0) > (rhs.year ?? 0) }
        return lhs.name.localizedAscending(rhs.name)
    }

    static func playlistOrder(_ lhs: Playlist, _ rhs: Playlist) -> Bool {
        if (lhs.changed ?? .distantPast) != (rhs.changed ?? .distantPast) {
            return (lhs.changed ?? .distantPast) > (rhs.changed ?? .distantPast)
        }
        return lhs.name.localizedAscending(rhs.name)
    }
}

private extension LibraryPage {
    func map<Output: Sendable>(_ transform: (Item) -> Output) -> LibraryPage<Output> {
        LibraryPage<Output>(items: items.map(transform), total: total, hasMore: hasMore)
    }
}

private extension Array where Element: Sendable {
    func page(offset: Int, limit: Int) -> LibraryPage<Element> {
        let start = Swift.min(Swift.max(0, offset), count)
        let end = start + Swift.min(Swift.max(0, limit), count - start)
        return LibraryPage(
            items: Array(self[start..<end]),
            total: count,
            hasMore: end < count
        )
    }

    func lookaheadPage(offset: Int, limit: Int) -> LibraryPage<Element> {
        let limit = Swift.max(0, limit)
        return LibraryPage(items: Array(prefix(limit)), total: offset + count, hasMore: count > limit)
    }

    func serverPage(offset: Int, limit: Int) -> LibraryPage<Element> {
        LibraryPage(
            items: self,
            total: offset + count,
            hasMore: count == limit
        )
    }
}

private extension String {
    func matchesEveryWord(in values: [String]) -> Bool {
        let words = SearchHelper.tokenize(self)
        guard !words.isEmpty else { return true }
        let normalized = values.map {
            $0.folding(
                options: [.caseInsensitive, .diacriticInsensitive, .widthInsensitive],
                locale: nil
            )
        }
        return words.allSatisfy { word in normalized.contains { $0.contains(word) } }
    }

    func localizedComparison(_ other: String) -> ComparisonResult {
        compare(
            other,
            options: [.caseInsensitive, .diacriticInsensitive, .widthInsensitive],
            range: nil,
            locale: .current
        )
    }

    func localizedAscending(_ other: String) -> Bool {
        localizedComparison(other) == .orderedAscending
    }
}

private extension StarTarget {
    var coreValue: AonsokuCoreGenerated.StarTarget {
        .init(albumIds: albumIds, artistIds: artistIds, songIds: songIds)
    }
}

/// Navidrome lists every song for an empty quoted search; other servers take
/// an empty one.
private func buildAllSongsQuery(serverType: String) -> String {
    serverType == "navidrome" ? "\"\"" : ""
}
