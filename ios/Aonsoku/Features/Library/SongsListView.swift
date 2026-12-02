import AonsokuKit
import Perception
import SwiftUI

/// The songs of the whole library, or of one artist or genre. The field and
/// the menu's order refine the list, and Play and Shuffle start all of it.
struct SongsListView: View {
    @State private var query: SongListQuery
    @State private var searchText: String
    @State private var list = QueriedList<SongListQuery, Song>()
    /// The page of the whole library keeps its order.
    private let isLibrary: Bool

    @Environment(AppModel.self) private var app
    @Environment(FavoritesStore.self) private var favorites
    @Environment(PlayerStore.self) private var player
    @Environment(ToastCenter.self) private var toasts
    @Environment(Localizer.self) private var t

    init(query: SongListQuery) {
        _query = State(initialValue: query)
        _searchText = State(initialValue: query.search)
        isLibrary = query.scope == .all && query.search.isEmpty
    }

    var body: some View {
        WithPerceptionTracking {
            QueriedCollection(
                list: list,
                query: effectiveQuery,
                pageSize: effectiveQuery.pageSize,
                debounce: isSearching ? .milliseconds(300) : .zero
            ) { repository, query, offset, limit in
                try await repository.songs(query, offset: offset, limit: limit)
            } content: { collection, shownQuery in
                WithPerceptionTracking {
                    SongCollectionView(
                        collection: collection,
                        query: shownQuery,
                        pageTitle: title,
                        order: { sort, ascending in
                            query.sort = sort
                            query.ascending = ascending
                        },
                        playback: playback
                    ) { index in
                        player.playList(collection.items, startingAt: index, source: source, sourceName: title)
                    } empty: {
                        if isSearching {
                            EmptyStateView(title: t("command.noResults"), systemImage: "magnifyingglass")
                        } else if query.favoritesOnly {
                            EmptyStateView(title: t("favorites.noSongs"), systemImage: "heart")
                        } else {
                            EmptyStateView(title: t("native.songs.empty"), systemImage: "music.note")
                        }
                    }
                    .appNavigationSubtitle(collection.isEmpty ? "" : t("playlist.songCount", count: collection.total))
                    // The Mac has no navigation subtitle; its page heading shows the count.
                    .environment(\.pageSubtitle, collection.isEmpty ? "" : t("playlist.songCount", count: collection.total))
                    .reloadsOnChange(of: query.favoritesOnly ? favorites.revision : 0, collection)
                }
            }
            .offlineBanner()
            .themedBackground()
            .padListNavigationChrome(title)
            .appFilterField(text: $searchText, prompt: t("songs.list.search.placeholder"))
            .libraryToolbar(playback: playback, isFiltered: query.favoritesOnly) {
                Section {
                    FavoritesFilterMenuItem(isOn: $query.favoritesOnly)
                }
                SongSortMenuItems(query: $query)
                if isFiltered {
                    Section {
                        Button(t("songs.list.filter.clear"), systemImage: "line.3.horizontal.decrease.circle") {
                            query.scope = .all
                        }
                    }
                }
            }
            .appOnChange(of: query) { _, query in
                guard isLibrary else { return }
                SongListPreference.save(query, to: app.services.preferences)
            }
        }
    }

    private var trimmedSearch: String {
        searchText.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    private var isSearching: Bool {
        !trimmedSearch.isEmpty
    }

    private var effectiveQuery: SongListQuery {
        var effective = query
        effective.search = trimmedSearch
        return effective
    }

    private var title: String { query.pageTitle(t) }

    private var source: QueueSource? {
        switch query.scope {
        case let .artist(id, _): .artist(id)
        case let .genre(genre): .genre(genre)
        case let .album(id): .album(id)
        case .all, .favorites: nil
        }
    }

    /// Artist and genre lists can widen to the whole library, as on the web.
    private var isFiltered: Bool {
        switch query.scope {
        case .artist, .genre: true
        case .all, .album, .favorites: false
        }
    }

    private var playback: LibraryPlayback {
        LibraryPlayback(isEnabled: list.collection?.isEmpty == false) {
            playAll(shuffled: false)
        } shuffle: {
            playAll(shuffled: true)
        }
    }

    private func playAll(shuffled: Bool) {
        let repository = app.repository
        let source = source
        let title = title
        Task {
            do {
                try await player.playAll(
                    of: list,
                    shuffled: shuffled,
                    repository: repository,
                    source: source,
                    sourceName: title
                )
            } catch {
                toasts.show(error: error)
            }
        }
    }
}
