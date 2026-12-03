import AonsokuKit
import Perception
import SwiftUI

/// The albums of the whole library, or one slice of them: a genre, an
/// artist's discography or search results. The library's have a field and an
/// order to choose, which is remembered like the web album list. Play and
/// Shuffle start all of them.
struct AlbumsListView: View {
    @State private var query: AlbumListQuery
    @State private var searchText = ""
    @State private var list = QueriedList<AlbumListQuery, Album>()
    @AppStorage(AlbumListPreference.layoutKey) private var layout = CollectionLayout.grid

    @Environment(AppModel.self) private var app
    @Environment(PlayerStore.self) private var player
    @Environment(FavoritesStore.self) private var favorites
    @Environment(ToastCenter.self) private var toasts
    @Environment(Localizer.self) private var t

    init(query: AlbumListQuery) {
        if query.filter == .favorites {
            _query = State(initialValue: AlbumListQuery(
                filter: .alphabeticalByName,
                search: query.search,
                isReversed: query.isReversed,
                favoritesOnly: true
            ))
        } else {
            _query = State(initialValue: query)
        }
    }

    var body: some View {
        WithPerceptionTracking {
            QueriedCollection(
                list: list,
                query: effectiveQuery,
                pageSize: effectiveQuery.pageSize,
                debounce: isSearching ? .milliseconds(300) : .zero
            ) { repository, query, offset, limit in
                try await repository.albums(query, offset: offset, limit: limit)
            } content: { collection, shownQuery in
                WithPerceptionTracking {
                    AlbumCollectionView(
                        collection: collection,
                        query: shownQuery,
                        layout: layout,
                        pageTitle: title,
                        trailingItems: songsLink == nil ? 3 : 4,
                        playback: playback
                    ) {
                        if isSearching {
                            EmptyStateView(title: t("command.noResults"), systemImage: "magnifyingglass")
                        } else if query.favoritesOnly {
                            EmptyStateView(title: t("native.favorites.noAlbums"), systemImage: "heart")
                        } else {
                            EmptyStateView(
                                title: t("album.list.empty.title"),
                                systemImage: "square.stack",
                                description: t("album.list.empty.info")
                            )
                        }
                    }
                    .reloadsOnChange(of: query.favoritesOnly ? favorites.revision : 0, collection)
                }
            }
            .offlineBanner()
            .themedBackground()
            .appNavigationSubtitle(subtitle)
            .padListNavigationChrome(title)
            .libraryToolbar(playback: playback, link: songsLink, isFiltered: query.favoritesOnly) {
                CollectionLayoutPicker(layout: $layout)
                Section {
                    FavoritesFilterMenuItem(isOn: $query.favoritesOnly)
                }
                if isSortable {
                    AlbumSortMenuItems(query: $query)
                }
            }
            .appFilterField(isSortable, text: $searchText, prompt: t("album.list.search.placeholder"))
            .appOnChange(of: query) { _, query in
                AlbumListPreference.save(query, to: app.services.preferences)
            }
        }
    }

    /// The whole library in a chosen order, as opposed to a fixed slice.
    private var isSortable: Bool {
        AlbumSortOption(query.filter) != nil
    }

    private var isSearching: Bool {
        !trimmedSearch.isEmpty
    }

    private var trimmedSearch: String {
        searchText.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    private var effectiveQuery: AlbumListQuery {
        var effective = query
        effective.search = isSortable ? trimmedSearch : ""
        return effective
    }

    private var title: String { query.filter.pageTitle(t) }

    private var subtitle: String {
        let base: String = switch query.filter {
        case .byGenre, .discography: ""
        case let .search(text): "“\(text)”"
        default: query.filter.title(t)
        }
        guard query.favoritesOnly else { return base }
        let favoritesLabel = t("album.list.filter.favorites")
        return base.isEmpty ? favoritesLabel : "\(favoritesLabel) · \(base)"
    }

    /// A genre's songs.
    private var songsLink: LibraryLink? {
        guard case let .byGenre(genre) = query.filter else { return nil }
        return LibraryLink(
            title: t("sidebar.songs"),
            systemImage: "music.note",
            route: .songs(SongListQuery(scope: .genre(genre)))
        )
    }

    private var source: QueueSource? {
        switch query.filter {
        case let .byGenre(genre): .genre(genre)
        case let .discography(artistId): .artist(artistId)
        default: nil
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
