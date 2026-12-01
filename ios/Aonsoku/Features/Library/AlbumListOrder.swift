import AonsokuKit
import Perception
import SwiftUI

// What the pages that list albums share: their order and its menu, and
// playing all of a list.

extension AlbumListQuery {
    /// The names whose letters group the list; nil for an order that is not
    /// by name, and for the few albums a search finds.
    var letterName: KeyPath<Album, String>? {
        guard AppMetrics.groupsByLetter, search.isEmpty else { return nil }
        switch filter {
        case .alphabeticalByName, .byGenre: return \.name
        case .alphabeticalByArtist: return \.artist
        default: return nil
        }
    }

    /// How many albums load at once. A list that is grouped has an index for
    /// all of it.
    var pageSize: Int {
        letterName == nil ? 100 : LibraryRepository.wholeList
    }

    /// What an album says under its name. An artist's albums and those by
    /// year say the year.
    var caption: AlbumTile.Caption {
        switch filter {
        case .byYear, .discography: .year
        default: .artist
        }
    }

    /// Which way the order runs; nil for one with a single way.
    var directionKey: String? {
        switch filter {
        case .alphabeticalByName, .alphabeticalByArtist:
            isReversed ? "native.sort.zToA" : "native.sort.aToZ"
        case .recentlyAdded, .recentlyPlayed, .favorites:
            isReversed ? "native.sort.oldestFirst" : "native.sort.newestFirst"
        case let .byYear(newestFirst):
            newestFirst ? "native.sort.newestFirst" : "native.sort.oldestFirst"
        case .mostPlayed:
            isReversed ? "table.sort.asc" : "table.sort.desc"
        case .random, .byGenre, .discography, .search:
            nil
        }
    }

    /// Changes the order, or turns the current one round.
    mutating func order(by option: AlbumSortOption, newestFirst: Bool) {
        guard AlbumSortOption(filter) == option else {
            filter = option.filter(newestFirst: newestFirst)
            isReversed = false
            return
        }
        switch filter {
        case let .byYear(isNewestFirst): filter = .byYear(newestFirst: !isNewestFirst)
        case .random: break
        default: isReversed.toggle()
        }
    }
}

/// The orders the album list offers, which are the web mobile album
/// filters without genre, discography and search.
enum AlbumSortOption: String, CaseIterable, Identifiable {
    case recentlyAdded
    case recentlyPlayed
    case mostPlayed
    case name
    case artist
    case releaseYear
    case favorites
    case random

    var id: String { rawValue }

    init?(_ filter: AlbumListFilter) {
        switch filter {
        case .recentlyAdded: self = .recentlyAdded
        case .recentlyPlayed: self = .recentlyPlayed
        case .mostPlayed: self = .mostPlayed
        case .alphabeticalByName: self = .name
        case .alphabeticalByArtist: self = .artist
        case .byYear: self = .releaseYear
        case .favorites: self = .favorites
        case .random: self = .random
        case .byGenre, .discography, .search: return nil
        }
    }

    /// The web's stored value (`AlbumsFilters`).
    init?(webValue: String) {
        switch webValue {
        case "newest": self = .recentlyAdded
        case "recent": self = .recentlyPlayed
        case "frequent": self = .mostPlayed
        case "alphabeticalByName": self = .name
        case "alphabeticalByArtist": self = .artist
        case "byYear": self = .releaseYear
        case "starred": self = .favorites
        case "random": self = .random
        default: return nil
        }
    }

    var webValue: String {
        switch self {
        case .recentlyAdded: "newest"
        case .recentlyPlayed: "recent"
        case .mostPlayed: "frequent"
        case .name: "alphabeticalByName"
        case .artist: "alphabeticalByArtist"
        case .releaseYear: "byYear"
        case .favorites: "starred"
        case .random: "random"
        }
    }

    func filter(newestFirst: Bool) -> AlbumListFilter {
        switch self {
        case .recentlyAdded: .recentlyAdded
        case .recentlyPlayed: .recentlyPlayed
        case .mostPlayed: .mostPlayed
        case .name: .alphabeticalByName
        case .artist: .alphabeticalByArtist
        case .releaseYear: .byYear(newestFirst: newestFirst)
        case .favorites: .favorites
        case .random: .random
        }
    }

    var labelKey: String {
        switch self {
        case .recentlyAdded: "album.list.filter.recentlyAdded"
        case .recentlyPlayed: "album.list.filter.recentlyPlayed"
        case .mostPlayed: "album.list.filter.mostPlayed"
        case .name: "album.list.filter.name"
        case .artist: "album.list.filter.artist"
        case .releaseYear: "album.list.filter.releaseYear"
        case .favorites: "album.list.filter.favorites"
        case .random: "album.list.filter.random"
        }
    }
}

/// The orders of the album list, for its page's menu.
struct AlbumSortMenuItems: View {
    @Binding var query: AlbumListQuery

    @Environment(AppModel.self) private var app
    @Environment(Localizer.self) private var t

    var body: some View {
        WithPerceptionTracking {
            Section {
                items([.name, .recentlyAdded, .artist, .releaseYear])
            }
            Section {
                items([.recentlyPlayed, .mostPlayed, .favorites, .random])
            }
        }
    }

    private func items(_ options: [AlbumSortOption]) -> some View {
        ForEach(options) { option in
            WithPerceptionTracking {
                SortMenuItem(
                    title: t(option.labelKey),
                    isSelected: AlbumSortOption(query.filter) == option,
                    direction: query.directionKey.map { t($0) }
                ) {
                    query.order(
                        by: option,
                        newestFirst: AlbumListPreference.savedNewestFirst(app.services.preferences)
                    )
                }
            }
        }
    }
}

/// The album list order the user picked, stored under the web's
/// preference keys (`PersistedAlbumListKeys`) so it carries over from the
/// previous app, with the direction beside it.
enum AlbumListPreference {
    static let filterKey = "albums-list-filter"
    static let yearKey = "albums-list-year"
    static let reversedKey = "albums-list-reversed"
    /// The layout of every album list, in the app's own defaults.
    static let layoutKey = "library.albums.layout.v1"

    /// The whole library in the saved order, or by name. Like the web mobile
    /// list, a saved genre or discography filter is not restored.
    static func load(_ preferences: PreferencesService) -> AlbumListQuery {
        let option = preferences.getString(filterKey).flatMap { AlbumSortOption(webValue: $0) } ?? .name
        return AlbumListQuery(
            filter: option.filter(newestFirst: savedNewestFirst(preferences)),
            isReversed: preferences.getString(reversedKey) == "true"
        )
    }

    /// The saved release year order; the web defaults to oldest first.
    static func savedNewestFirst(_ preferences: PreferencesService) -> Bool {
        preferences.getString(yearKey) == "newest"
    }

    static func save(_ query: AlbumListQuery, to preferences: PreferencesService) {
        guard let option = AlbumSortOption(query.filter) else { return }
        preferences.setString(option.webValue, for: filterKey)
        preferences.setString(query.isReversed ? "true" : "false", for: reversedKey)
        if case let .byYear(newestFirst) = query.filter {
            preferences.setString(newestFirst ? "newest" : "oldest", for: yearKey)
        }
    }
}

extension PlayerStore {
    /// Plays the albums a page lists one after the other, or shuffles their
    /// songs, with the albums the page has not loaded yet.
    func playAll(
        of list: QueriedList<AlbumListQuery, Album>,
        shuffled: Bool,
        repository: LibraryRepository,
        source: QueueSource? = nil,
        sourceName: String
    ) async throws {
        guard let collection = list.collection, let query = list.query else { return }
        var albums = collection.items
        // Asked again, a random list would be another one.
        if collection.hasMore, query.filter != .random {
            let limit = shuffled ? LibraryRepository.wholeList : Self.listQueueLimit
            albums = try await repository.albums(query, offset: 0, limit: limit).items
        }
        if shuffled {
            albums.shuffle()
        }
        let songs = try await repository.songs(ofAlbums: albums, limit: Self.listQueueLimit)
        if shuffled {
            shuffleList(songs, source: source, sourceName: sourceName)
        } else {
            playList(songs, source: source, sourceName: sourceName)
        }
    }
}
