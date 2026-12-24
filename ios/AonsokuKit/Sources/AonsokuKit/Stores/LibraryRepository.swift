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

/// Library reads for the native UI, all through the unified core.
///
/// Lists and search read the core's synced library, so they work offline and
/// answer instantly. Before the first sync has finished they fall back to the
/// server through the core's Subsonic RPCs. Details are read from the server
/// when online, for fields the library does not keep, and fall back to the
/// library copy when offline or on a connectivity failure. `cached*`
/// variants return the library copy immediately so screens can render before
/// the server replies.
///
/// Mirrors the web native list paths (`src/service/*`, `src/native/data/*`,
/// `src/lib/offlineQueryClient.ts`).
public final class LibraryRepository: @unchecked Sendable {
    public let connectivity: any Connectivity
    /// The signed-in server type (`navidrome`, `lms`, ...), read from any
    /// thread. Navidrome needs `""` to list everything through `search3`.
    public let serverType: @Sendable () -> String?
    public let favoritesPlaylistName: @Sendable () -> String
    let coreLibrary: @Sendable () async throws -> LibraryClient
    let coreSubsonic: @Sendable () async throws -> SubsonicClient
    private let coreSyncDate: @Sendable () async throws -> Date?

    public init(
        connectivity: any Connectivity,
        serverType: @escaping @Sendable () -> String? = { nil },
        favoritesPlaylistName: @escaping @Sendable () -> String = { "Favorite Songs" },
        coreLibrary: @escaping @Sendable () async throws -> LibraryClient,
        coreSubsonic: @escaping @Sendable () async throws -> SubsonicClient,
        coreSyncDate: @escaping @Sendable () async throws -> Date?
    ) {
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
        let page = try await coreRequest {
            try await localAlbums(query, offset: offset, limit: limit, client: coreLibrary())
        }
        if try await useCoreResult(hasRows: page.total > 0) { return page }
        return try await serverAlbums(query, offset: offset, limit: limit)
    }

    /// The songs of `albums`, album by album, until there are `limit`.
    public func songs(ofAlbums albums: [Album], limit: Int) async throws -> [Song] {
        var songs: [Song] = []
        for album in albums where songs.count < limit {
            try Task.checkCancellation()
            if let cached = await cachedAlbum(id: album.id) {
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
        let client = try await coreLibrary()
        let values = try await corePages { offset, limit in
            try await client.queryArtists(.init(favoritesOnly: starredOnly, limit: limit, offset: offset, search: search))
        }.map(\.mediaValue)
        if try await useCoreResult(hasRows: !values.isEmpty) {
            return LibraryOrder.artists(values).page(offset: offset, limit: limit)
        }
        let all = try await coreRequest {
            let subsonic = try await coreSubsonic()
            return try await starredOnly
                ? subsonic.getStarred().artists.map(\.mediaValue)
                : subsonic.getArtists().map(\.mediaValue)
        }
        let filtered = all.filter { search.matchesEveryWord(in: [$0.name]) }
        return LibraryOrder.artists(filtered).page(offset: offset, limit: limit)
    }

    public func songs(
        _ query: SongListQuery,
        offset: Int,
        limit: Int
    ) async throws -> LibraryPage<Song> {
        let page = try await coreRequest {
            try await coreSongs(query, client: coreLibrary(), offset: offset, limit: limit)
        }
        if try await useCoreResult(hasRows: page.total > 0) { return page }
        return try await serverSongs(query, offset: offset, limit: limit)
    }

    /// Genres by name, with song and album counts.
    public func genres() async throws -> [Genre] {
        let values = try await coreRequest { try await coreLibrary().queryGenres(.init()).map(\.mediaValue) }
        if try await useCoreResult(hasRows: !values.isEmpty) {
            return values.sorted { $0.name.localizedAscending($1.name) }
        }
        let genres = try await coreRequest { try await coreSubsonic().getGenres().map(\.mediaValue) }
        return genres.sorted { $0.name.localizedAscending($1.name) }
    }

    /// The user's playlists, most recently changed first.
    public func playlists() async throws -> [Playlist] {
        let client = try await coreLibrary()
        // The views already present Favorite Songs separately.
        let rows = try await corePages { offset, limit in
            try await client.queryPlaylists(.init(limit: limit, offset: offset))
        }.filter { $0.id != Playlist.favoritesID }
        if try await useCoreResult(hasRows: !rows.isEmpty) {
            return rows.map(\.mediaValue).sorted(by: Self.playlistOrder)
        }
        let values = try await coreRequest { try await coreSubsonic().getPlaylists().map(\.mediaValue) }
        return values.sorted(by: Self.playlistOrder)
    }

    // MARK: - Details

    public func album(id: String) async throws -> AlbumDetail {
        try await detail(server: {
            try await coreRequest { try await coreSubsonic().getAlbum(.init(id: id)).mediaValue }
        }, cached: {
            await cachedAlbum(id: id)
        })
    }

    public func cachedAlbum(id: String) async -> AlbumDetail? {
        guard let client = try? await coreLibrary(),
              let songs = try? await corePages({ offset, limit in
                  try await client.querySongs(.init(albumId: id, limit: limit, offset: offset, sort: .albumOrder))
              }),
              let album = try? await findCoreAlbum(id: id, title: songs.first?.album, client: client) else { return nil }
        return AlbumDetail(album: album, songs: songs.map(\.mediaValue))
    }

    /// The artist and their albums, newest first (discography).
    public func artist(id: String) async throws -> ArtistDetail {
        try await detail(server: {
            let result = try await coreRequest { try await coreSubsonic().getArtist(.init(id: id)).mediaValue }
            return ArtistDetail(
                artist: result.artist,
                albums: result.albums.sorted(by: Self.albumYearOrder)
            )
        }, cached: {
            await cachedArtist(id: id)
        })
    }

    public func cachedArtist(id: String) async -> ArtistDetail? {
        guard let client = try? await coreLibrary(),
              let albums = try? await corePages({ offset, limit in
                  try await client.queryAlbums(.init(artistId: id, limit: limit, offset: offset, sort: .yearNewest))
              }),
              let artist = try? await findCoreRow(id: id, idOf: \.id, load: { offset, limit in
                  try await client.queryArtists(.init(limit: limit, offset: offset, search: albums.first?.artist))
              }) else { return nil }
        return ArtistDetail(artist: artist.mediaValue, albums: albums.map(\.mediaValue).sorted(by: Self.albumYearOrder))
    }

    public func playlist(id: String) async throws -> PlaylistDetail {
        if id == Playlist.favoritesID {
            let songs = try await corePlaylistSongs(id: id, client: coreLibrary())
            if try await useCoreResult(hasRows: !songs.isEmpty) {
                return Self.favoritesPlaylistDetail(name: favoritesPlaylistName(), songs: songs)
            }
            return try await detail(server: {
                let songs = try await starred().songs.sorted {
                    ($0.starred ?? .distantPast) > ($1.starred ?? .distantPast)
                }
                return Self.favoritesPlaylistDetail(name: favoritesPlaylistName(), songs: songs)
            }, cached: {
                await cachedPlaylist(id: id)
            })
        }
        return try await detail(server: {
            try await coreRequest { try await coreSubsonic().getPlaylist(.init(id: id)).mediaValue }
        }, cached: {
            await cachedPlaylist(id: id)
        })
    }

    /// The playlist as the server has it now, never the local copy, which
    /// it replaces.
    public func refreshedPlaylist(id: String) async throws -> PlaylistDetail {
        guard id != Playlist.favoritesID else { throw SubsonicAPIError.unsupported }
        return try await coreRequest {
            try await coreLibrary().refreshPlaylist(.init(id: id)).mediaValue
        }
    }

    public func cachedPlaylist(id: String) async -> PlaylistDetail? {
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

    public func song(id: String) async throws -> Song {
        try await detail(server: { try await serverSong(id: id) }, cached: {
            try? await coreSongsByID([id]).first
        })
    }

    /// Songs for `ids` in the same order, from the library first and the
    /// server for misses. Unknown ids are skipped.
    public func songs(ids: [String]) async throws -> [Song] {
        guard !ids.isEmpty else { return [] }
        let local = try await coreSongsByID(Set(ids))
        var byId = Dictionary(local.map { ($0.id, $0) }, uniquingKeysWith: { _, latest in latest })
        if connectivity.isOnline {
            var seen = Set<String>()
            let missing = ids.filter { byId[$0] == nil && seen.insert($0).inserted }
            // A few at a time: one by one, a long queue took a request's
            // round trip per song.
            let limit = 6
            try await withThrowingTaskGroup(of: (String, Song?).self) { group in
                for id in missing.prefix(limit) {
                    group.addTask { (id, try await self.serverSongIfFound(id: id)) }
                }
                var next = min(limit, missing.count)
                while let result = try await group.next() {
                    if let song = result.1 { byId[result.0] = song }
                    if next < missing.count {
                        let id = missing[next]
                        next += 1
                        group.addTask { (id, try await self.serverSongIfFound(id: id)) }
                    }
                }
            }
        }
        return ids.compactMap { byId[$0] }
    }

    /// The server's song, or nil when the server does not know it.
    private func serverSongIfFound(id: String) async throws -> Song? {
        do {
            return try await serverSong(id: id)
        } catch let error as SubsonicAPIError {
            if case .notFound = error { return nil }
            throw error
        }
    }

    /// Album notes and links; nil offline or when the server has none.
    public func albumInfo(id: String) async -> AlbumInfo? {
        guard connectivity.isOnline else { return nil }
        return try? await coreRequest { try await coreSubsonic().getAlbumInfo(.init(id: id)).mediaValue }
    }

    /// Biography, image and similar artists; nil offline or when the server
    /// has none.
    public func artistInfo(id: String) async -> ArtistInfo? {
        guard connectivity.isOnline else { return nil }
        return try? await coreRequest { try await coreSubsonic().getArtistInfo(.init(id: id)).mediaValue }
    }

    /// Most popular songs by the artist; empty offline.
    public func topSongs(artistName: String, count: Int = 10) async -> [Song] {
        guard connectivity.isOnline else { return [] }
        return (try? await coreRequest {
            try await coreSubsonic().getTopSongs(.init(artist: artistName, count: Int64(count))).map(\.mediaValue)
        }) ?? []
    }

    // MARK: - Search

    /// The synced library's matches: every word has to match, as typed or as
    /// pinyin or romaji. Before the first sync, or with nothing found, the
    /// server's `search3`. Returns up to `limit` of each kind.
    public func search(_ text: String, limit: Int = 20) async throws -> SearchResults {
        let query = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !query.isEmpty else { return SearchResults() }
        let local = try await coreRequest {
            let result = try await coreLibrary().search(.init(limit: Int64(limit), query: query))
            return SearchResults(
                artists: result.artists.map(\.mediaValue),
                albums: result.albums.map(\.mediaValue), songs: result.songs.map(\.mediaValue)
            )
        }
        guard connectivity.isOnline else { return local }
        if !local.isEmpty, try await coreSyncDate() != nil { return local }
        do {
            return try await searchServer(
                query,
                page: SearchPage(
                    artistCount: limit,
                    albumCount: limit,
                    songCount: limit
                )
            )
        } catch let error as SubsonicAPIError where error.isConnectivityFailure && !local.isEmpty {
            return local
        }
    }

    /// The playlists whose names match, also by pinyin or romaji, for a page
    /// that filters the playlists it already shows.
    public func playlistIDs(matching text: String) async -> Set<String> {
        guard !text.isEmpty, let client = try? await coreLibrary() else { return [] }
        let found = try? await corePages { offset, limit in
            try await client.queryPlaylists(.init(limit: limit, offset: offset, search: text))
        }
        // Favorite Songs has a translated name, which the core does not know.
        return Set((found ?? []).map(\.id)).subtracting([Playlist.favoritesID])
    }

    /// The genres that match, as `playlistIDs(matching:)`.
    public func genreNames(matching text: String) async -> Set<String> {
        guard !text.isEmpty, let client = try? await coreLibrary() else { return [] }
        let found = try? await coreRequest { try await client.queryGenres(.init(search: text)).map(\.mediaValue) }
        return Set((found ?? []).map(\.name))
    }

    public func randomSongs(size: Int, genre: String? = nil) async throws -> [Song] {
        if connectivity.isOnline {
            return try await coreRequest {
                try await coreSubsonic().getRandomSongs(.init(genre: genre, size: Int64(size))).map(\.mediaValue)
            }
        }
        let client = try await coreLibrary()
        let songs = try await corePages { offset, limit in
            try await client.querySongs(.init(genre: genre, limit: limit, offset: offset))
        }
        return songs.shuffled().prefix(max(0, size)).map(\.mediaValue)
    }

    public func playlistSongs(id: String) async throws -> [Song] {
        try await corePlaylistSongs(id: id, client: coreLibrary())
    }

    func coreStarredPlaylistSongIDs() async throws -> Set<String> {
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
        let id = try await coreRequest {
            try await coreLibrary().createPlaylist(.init(rpcName: name, songIds: songIds))
        }
        if let id {
            if let detail = await cachedPlaylist(id: id) { return detail.playlist }
            return try await playlist(id: id).playlist
        }
        return try await coreRequest { try await coreSubsonic().getPlaylists().map(\.mediaValue) }
            .filter { $0.name == name }
            .max { ($0.created ?? .distantPast) < ($1.created ?? .distantPast) }
    }

    public func updatePlaylist(id: String, changes: PlaylistChanges) async throws {
        guard id != Playlist.favoritesID else { throw SubsonicAPIError.unsupported }
        try await coreRequest {
            try await coreLibrary().updatePlaylist(.init(
                comment: changes.comment, id: id, isPublic: changes.isPublic, rpcName: changes.name,
                songIdsToAdd: changes.songIdsToAdd, songIndexesToRemove: changes.songIndexesToRemove.map(Int64.init)
            ))
        }
    }

    public func deletePlaylist(id: String) async throws {
        guard id != Playlist.favoritesID else { throw SubsonicAPIError.unsupported }
        try await coreRequest { try await coreLibrary().deletePlaylist(.init(id: id)) }
    }

    public func star(_ target: StarTarget) async throws {
        try await coreRequest { try await coreSubsonic().star(target.coreValue) }
    }

    public func unstar(_ target: StarTarget) async throws {
        try await coreRequest { try await coreSubsonic().unstar(target.coreValue) }
    }

    func coreStarredIds() async throws -> LibraryStarredIds {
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

    /// Every song, album, playlist and artist of the core's library, for
    /// naming rows of the cache manager. Empty when the library cannot be read.
    func cachedLibraryNames() async -> (songs: [Song], albums: [Album], playlists: [Playlist], artists: [Artist]) {
        guard let client = try? await coreLibrary() else { return ([], [], [], []) }
        async let songs = try? corePages { offset, limit in
            try await client.querySongs(.init(limit: limit, offset: offset))
        }
        async let albums = try? corePages { offset, limit in
            try await client.queryAlbums(.init(limit: limit, offset: offset))
        }
        async let playlists = try? corePages { offset, limit in
            try await client.queryPlaylists(.init(limit: limit, offset: offset))
        }
        async let artists = try? corePages { offset, limit in
            try await client.queryArtists(.init(limit: limit, offset: offset))
        }
        return await (
            (songs ?? []).map(\.mediaValue), (albums ?? []).map(\.mediaValue),
            (playlists ?? []).map(\.mediaValue), (artists ?? []).map(\.mediaValue)
        )
    }

    /// Covers to cache. With `useAlbumCoverForSongs` song covers are
    /// skipped, except those of `trackCoverAlbumIds`' songs.
    func coreCoverArtIDs(
        useAlbumCoverForSongs: Bool, trackCoverAlbumIds: Set<String> = []
    ) async throws -> [String] {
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
            for albumId in trackCoverAlbumIds.sorted() where !albumId.isEmpty {
                let songs = try await corePages { offset, limit in
                    try await client.querySongs(.init(albumId: albumId, limit: limit, offset: offset))
                }
                ids += songs.compactMap(\.coverArt)
            }
        } else {
            let songs = try await corePages { offset, limit in
                try await client.querySongs(.init(limit: limit, offset: offset))
            }
            ids += songs.compactMap(\.coverArt)
        }
        var seen = Set<String>()
        return ids.filter { !$0.isEmpty && seen.insert($0).inserted }
    }

    // MARK: - Radio

    public func radioStations() async throws -> [RadioStation] {
        try await coreRequest { try await coreSubsonic().getRadios().map(\.mediaValue) }
    }

    public func createRadioStation(name: String, streamUrl: String, homePageUrl: String?) async throws {
        try await coreRequest {
            try await coreSubsonic().createRadio(.init(homePageUrl: homePageUrl, rpcName: name, streamUrl: streamUrl))
        }
    }

    public func updateRadioStation(_ station: RadioStation) async throws {
        try await coreRequest {
            try await coreSubsonic().updateRadio(.init(
                homePageUrl: station.homePageUrl, id: station.id, rpcName: station.name, streamUrl: station.streamUrl
            ))
        }
    }

    public func deleteRadioStation(id: String) async throws {
        try await coreRequest { try await coreSubsonic().deleteRadio(.init(id: id)) }
    }

    // MARK: - Server

    public func scanStatus() async throws -> ScanStatus {
        try await coreRequest { try await coreSubsonic().getScanStatus().mediaValue }
    }

    public func startScan() async throws -> ScanStatus {
        try await coreRequest { try await coreSubsonic().startScan().mediaValue }
    }
}

private extension LibraryRepository {
    /// The most items a server is asked for at a time (Subsonic's own limit).
    static let serverPageLimit = 500

    /// Whether the core's library answers, or has yet to finish a first sync
    /// that the server has to stand in for.
    func useCoreResult(hasRows: Bool) async throws -> Bool {
        if hasRows || !connectivity.isOnline { return true }
        return try await coreSyncDate() != nil
    }

    /// The server's starred songs, albums and artists.
    internal func starred() async throws -> SearchResults {
        try await coreRequest { try await coreSubsonic().getStarred().mediaValue }
    }

    func serverSong(id: String) async throws -> Song {
        try await coreRequest { try await coreSubsonic().getSong(.init(id: id)).mediaValue }
    }

    func searchServer(_ query: String, page: SearchPage) async throws -> SearchResults {
        try await coreRequest {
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
        guard let coreType = AlbumListOptionsType(rawValue: type.rawValue) else {
            throw SubsonicAPIError.unsupported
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
        client: LibraryClient
    ) async throws -> LibraryPage<Album> {
        if case let .search(text) = query.filter, SearchHelper.tokenize(text).isEmpty {
            return LibraryPage(items: [], total: 0, hasMore: false)
        }
        var search = query.search
        var favoritesOnly: Bool? = query.favoritesOnly ? true : nil
        var artistId: String?
        var genre: String?
        // Lists by name are ordered here: the database compares bytes, which
        // would split a letter's group.
        var isByName = false
        var isByArtist = false
        var isByYear = false
        var isDescending = false
        var sort = AlbumQuerySort.rpcName
        switch query.filter {
        case .alphabeticalByName:
            isByName = true
        case .alphabeticalByArtist:
            isByName = true
            isByArtist = true
        case .recentlyAdded:
            sort = .recentlyAdded
            isDescending = true
        case .recentlyPlayed:
            sort = .recentlyPlayed
            isDescending = true
        case .mostPlayed:
            sort = .mostPlayed
            isDescending = true
        case .random:
            sort = .random
        case .favorites:
            favoritesOnly = true
            sort = .starred
            isDescending = true
        case let .byYear(newestFirst):
            isByYear = true
            isDescending = newestFirst
        case let .byGenre(name):
            genre = name
            isByName = true
        case let .discography(id):
            artistId = id
            isByYear = true
            isDescending = true
        case let .search(text):
            search = text
            isByName = true
        }
        isDescending = isDescending != query.isReversed
        if isByYear { sort = isDescending ? .yearNewest : .yearOldest }
        // SQL's random order cannot be paged repeatedly without repeats.
        if sort == .random {
            let limit = min(max(0, limit), Self.wholeList)
            let values = try await client.queryAlbums(.init(
                favoritesOnly: favoritesOnly, limit: Int64(limit) + 1,
                offset: Int64(max(0, offset)), search: search, sort: sort
            )).map(\.mediaValue)
            return values.lookaheadPage(offset: offset, limit: limit)
        }
        let values = try await corePages { offset, limit in
            try await client.queryAlbums(.init(
                artistId: artistId, ascending: !isDescending,
                favoritesOnly: favoritesOnly, genre: genre,
                limit: limit, offset: offset, search: search, sort: sort
            ))
        }.map(\.mediaValue)
        let albums = isByName ? LibraryOrder.albums(values, byArtist: isByArtist, ascending: !isDescending) : values
        return albums.page(offset: offset, limit: limit)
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
                values = try await starred().songs
                isKnownTotal = true
            } else {
                let search = query.search.trimmingCharacters(in: .whitespacesAndNewlines)
                let text = search.isEmpty ? buildAllSongsQuery(serverType: serverType() ?? "") : search
                values = try await searchServer(text, page: .songs(count: pageLimit, offset: offset)).songs
                isKnownTotal = false
            }
        case .favorites:
            values = try await starred().songs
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
                values = try await starred().songs.filter {
                    $0.genre == name || $0.genres.contains(name)
                }
                isKnownTotal = true
            } else {
                values = try await coreRequest {
                    try await coreSubsonic().getSongsByGenre(.init(
                        count: Int64(pageLimit), genre: name, offset: Int64(offset)
                    )).map(\.mediaValue)
                }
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
        var albums = try await starred().albums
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

/// Navidrome lists every song for an empty quoted search; other servers take
/// an empty one.
private func buildAllSongsQuery(serverType: String) -> String {
    serverType == "navidrome" ? "\"\"" : ""
}
