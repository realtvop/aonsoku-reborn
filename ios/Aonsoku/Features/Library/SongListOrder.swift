import AonsokuKit
import Perception
import SwiftUI

// What the pages that list songs share: their order and its menu, and
// playing all of a list.

extension SongListQuery {
    /// The names whose letters group the list; nil for an order that is not
    /// by name, and for the few songs a search finds.
    var letterName: KeyPath<Song, String>? {
        guard AppMetrics.groupsByLetter, search.isEmpty else { return nil }
        switch sort {
        case .title: return \.title
        case .artist: return \.artist
        case .album: return \.album
        case .recentlyAdded, .genre, .duration, .favorite, .playCount: return nil
        }
    }

    /// How many songs load at once. A list by name is grouped and has an
    /// index, and a table a scroll bar, for all of it.
    var pageSize: Int {
        sort.isAlphabetical || AppMetrics.tabulatesSongs ? LibraryRepository.wholeList : 100
    }

    /// Changes the order, or turns the current one round.
    mutating func order(by sort: SongSort) {
        ascending = self.sort == sort ? !ascending : sort.startsAscending
        self.sort = sort
    }
}

extension SongSort {
    /// The orders a page's menu offers: all of them beside a table with its
    /// columns, and the usual ones elsewhere.
    static var menuOrders: [SongSort] {
        AppMetrics.tabulatesSongs ? allCases : [.title, .recentlyAdded, .artist, .album]
    }

    func directionKey(ascending: Bool) -> String {
        switch self {
        case .title, .artist, .album, .genre:
            ascending ? "native.sort.aToZ" : "native.sort.zToA"
        case .recentlyAdded:
            ascending ? "native.sort.oldestFirst" : "native.sort.newestFirst"
        case .duration, .favorite, .playCount:
            ascending ? "table.sort.asc" : "table.sort.desc"
        }
    }
}

/// The orders of a song list, for its page's menu.
struct SongSortMenuItems: View {
    @Binding var query: SongListQuery

    @Environment(Localizer.self) private var t

    var body: some View {
        WithPerceptionTracking {
            ForEach(SongSort.menuOrders, id: \.self) { sort in
                WithPerceptionTracking {
                    SortMenuItem(
                        title: t(sort.labelKey),
                        isSelected: query.sort == sort,
                        direction: t(sort.directionKey(ascending: query.ascending))
                    ) {
                        query.order(by: sort)
                    }
                }
            }
        }
    }
}

/// The order the user picked for the library's songs.
enum SongListPreference {
    static let key = "songs-list-order"

    /// The whole library in the saved order, or by title.
    static func load(_ preferences: PreferencesService) -> SongListQuery {
        var query = SongListQuery()
        let parts = preferences.getString(key)?.split(separator: " ").map(String.init) ?? []
        if parts.count == 2, let sort = SongSort(rawValue: parts[0]) {
            query.sort = sort
            query.ascending = parts[1] == "asc"
        }
        return query
    }

    static func save(_ query: SongListQuery, to preferences: PreferencesService) {
        preferences.setString("\(query.sort.rawValue) \(query.ascending ? "asc" : "desc")", for: key)
    }
}

extension PlayerStore {
    /// Plays everything a page lists, or shuffles it, with the songs the page
    /// has not loaded yet. Of the whole library or a genre, Shuffle then gets
    /// a random sample.
    func playAll(
        of list: QueriedList<SongListQuery, Song>,
        shuffled: Bool,
        repository: LibraryRepository,
        source: QueueSource? = nil,
        sourceName: String
    ) async throws {
        guard let collection = list.collection, let query = list.query else { return }
        var songs = collection.items
        if collection.hasMore {
            let limit = Self.listQueueLimit
            switch query.scope {
            case .all where shuffled && query.search.isEmpty:
                songs = try await repository.randomSongs(size: limit)
            case let .genre(genre) where shuffled && query.search.isEmpty:
                songs = try await repository.randomSongs(size: limit, genre: genre)
            default:
                let all = shuffled ? LibraryRepository.wholeList : limit
                songs = try await repository.songs(query, offset: 0, limit: all).items
            }
        }
        if shuffled {
            shuffleList(songs, source: source, sourceName: sourceName)
        } else {
            playList(songs, source: source, sourceName: sourceName)
        }
    }
}
