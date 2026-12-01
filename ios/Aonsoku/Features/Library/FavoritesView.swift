import AonsokuKit
import Perception
import SwiftUI

/// Liked songs, albums and artists, one kind at a time under a segmented
/// control that stays below the navigation bar.
struct FavoritesView: View {
    enum Kind: String, CaseIterable, Identifiable {
        case songs
        case albums
        case artists

        var id: String { rawValue }

        var titleKey: String {
            switch self {
            case .songs: "sidebar.songs"
            case .albums: "sidebar.albums"
            case .artists: "sidebar.artists"
            }
        }
    }

    @State private var kind = Kind.songs

    @Environment(Localizer.self) private var t

    var body: some View {
        WithPerceptionTracking {
            Group {
                switch kind {
                case .songs: FavoriteSongs()
                case .albums: FavoriteAlbums()
                case .artists: FavoriteArtists()
                }
            }
            .appSafeAreaBar(edge: .top) {
                Picker(t("favorites.headline"), selection: $kind) {
                    ForEach(Kind.allCases) { kind in
                        WithPerceptionTracking {
                            Text(t(kind.titleKey)).tag(kind)
                        }
                    }
                }
                .pickerStyle(.segmented)
                .labelsHidden()
                .pageMargins()
                .padding(.bottom, 8)
            }
            .offlineBanner()
            .themedBackground()
            // A large title would sit under the blur of the bar holding the
            // picker, so the title stays inline.
            .padListNavigationChrome(t("favorites.headline"), displayMode: .inline)
        }
    }
}

private struct FavoriteSongs: View {
    @State private var query = SongListQuery(scope: .favorites, sort: .recentlyAdded, ascending: false)
    @State private var list = QueriedList<SongListQuery, Song>()

    @Environment(AppModel.self) private var app
    @Environment(PlayerStore.self) private var player
    @Environment(FavoritesStore.self) private var favorites
    @Environment(ToastCenter.self) private var toasts
    @Environment(Localizer.self) private var t

    var body: some View {
        WithPerceptionTracking {
            QueriedCollection(list: list, query: query, pageSize: query.pageSize) { repository, query, offset, limit in
                try await repository.songs(query, offset: offset, limit: limit)
            } content: { collection, shownQuery in
                WithPerceptionTracking {
                    SongCollectionView(
                        collection: collection,
                        query: shownQuery,
                        pageTitle: t("favorites.headline"),
                        order: { sort, ascending in
                            query.sort = sort
                            query.ascending = ascending
                        },
                        playback: playback
                    ) { index in
                        player.playList(collection.items, startingAt: index, sourceName: t("favorites.headline"))
                    } empty: {
                        EmptyStateView(title: t("favorites.noSongs"), systemImage: "heart")
                    }
                    .appNavigationSubtitle(collection.isEmpty ? "" : t("favorites.songCount", count: collection.total))
                    .reloadsOnChange(of: favorites.revision, collection)
                }
            }
            .libraryToolbar(playback: playback) {
                SongSortMenuItems(query: $query)
            }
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
        let name = t("favorites.headline")
        Task {
            do {
                try await player.playAll(of: list, shuffled: shuffled, repository: repository, sourceName: name)
            } catch {
                toasts.show(error: error)
            }
        }
    }
}

private struct FavoriteAlbums: View {
    @State private var list = QueriedList<AlbumListQuery, Album>()
    @AppStorage(AlbumListPreference.layoutKey) private var layout = CollectionLayout.grid

    @Environment(AppModel.self) private var app
    @Environment(PlayerStore.self) private var player
    @Environment(FavoritesStore.self) private var favorites
    @Environment(ToastCenter.self) private var toasts
    @Environment(Localizer.self) private var t

    var body: some View {
        WithPerceptionTracking {
            QueriedCollection(
                list: list,
                query: AlbumListQuery(filter: .favorites)
            ) { repository, query, offset, limit in
                try await repository.albums(query, offset: offset, limit: limit)
            } content: { collection, shownQuery in
                WithPerceptionTracking {
                    AlbumCollectionView(
                        collection: collection,
                        query: shownQuery,
                        layout: layout,
                        pageTitle: t("favorites.headline"),
                        playback: playback
                    ) {
                        EmptyStateView(title: t("native.favorites.noAlbums"), systemImage: "heart")
                    }
                    .appNavigationSubtitle(collection.isEmpty ? "" : t("artist.info.albumsCount", count: collection.total))
                    .reloadsOnChange(of: favorites.revision, collection)
                }
            }
            .libraryToolbar(playback: playback) {
                CollectionLayoutPicker(layout: $layout)
            }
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
        let name = t("favorites.headline")
        Task {
            do {
                try await player.playAll(of: list, shuffled: shuffled, repository: repository, sourceName: name)
            } catch {
                toasts.show(error: error)
            }
        }
    }
}

private struct FavoriteArtists: View {
    @State private var list = QueriedList<String, Artist>()

    @Environment(FavoritesStore.self) private var favorites
    @Environment(Localizer.self) private var t

    var body: some View {
        WithPerceptionTracking {
            QueriedCollection(list: list, query: "starred") { repository, _, offset, limit in
                try await repository.artists(starredOnly: true, offset: offset, limit: limit)
            } content: { collection, _ in
                WithPerceptionTracking {
                    PagedArtistList(collection: collection, pageTitle: t("favorites.headline")) {
                        EmptyStateView(title: t("native.favorites.noArtists"), systemImage: "heart")
                    }
                    .appNavigationSubtitle("")
                    .reloadsOnChange(of: favorites.revision, collection)
                }
            }
        }
    }
}

extension View {
    /// Reloads `collection` when `value` changes while it is still on its
    /// first page, so a like or unlike shows without losing a deep scroll
    /// position.
    func reloadsOnChange<Value: Equatable, Item: Identifiable & Sendable>(
        of value: Value,
        _ collection: PagedCollection<Item>
    ) -> some View {
        appOnChange(of: value) {
            guard collection.items.count <= collection.pageSize else { return }
            collection.reload()
        }
    }
}
