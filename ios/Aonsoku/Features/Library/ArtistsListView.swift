import AonsokuKit
import Perception
import SwiftUI

nonisolated private struct ArtistListQuery: Hashable, Sendable {
    var search = ""
    var favoritesOnly = false
}

/// Every artist by name, as round portraits in a list, like the web's
/// mobile artist list. On iOS it is grouped by letter.
struct ArtistsListView: View {
    @State private var searchText = ""
    @State private var favoritesOnly = false
    @State private var list = QueriedList<ArtistListQuery, Artist>()

    @Environment(FavoritesStore.self) private var favorites
    @Environment(Localizer.self) private var t

    var body: some View {
        WithPerceptionTracking {
            QueriedCollection(
                list: list,
                query: effectiveQuery,
                // A list that is grouped has an index for all of it.
                pageSize: letterName(trimmedSearch) == nil ? 100 : LibraryRepository.wholeList,
                debounce: isSearching ? .milliseconds(300) : .zero
            ) { repository, query, offset, limit in
                try await repository.artists(
                    search: query.search,
                    starredOnly: query.favoritesOnly,
                    offset: offset,
                    limit: limit
                )
            } content: { collection, shownQuery in
                WithPerceptionTracking {
                    PagedArtistList(
                        collection: collection,
                        letterName: letterName(shownQuery.search),
                        pageTitle: t("sidebar.artists")
                    ) {
                        if isSearching {
                            EmptyStateView(title: t("command.noResults"), systemImage: "magnifyingglass")
                        } else if favoritesOnly {
                            EmptyStateView(title: t("native.favorites.noArtists"), systemImage: "heart")
                        } else {
                            EmptyStateView(title: t("native.artists.empty"), systemImage: "music.mic")
                        }
                    }
                    .reloadsOnChange(of: favoritesOnly ? favorites.revision : 0, collection)
                }
            }
            .offlineBanner()
            .themedBackground()
            .appNavigationSubtitle(favoritesOnly ? t("album.list.filter.favorites") : "")
            .padListNavigationChrome(t("sidebar.artists"))
            .appFilterField(text: $searchText, prompt: t("native.artists.search"))
            .libraryToolbar(isFiltered: favoritesOnly) {
                FavoritesFilterMenuItem(isOn: $favoritesOnly)
            }
        }
    }

    private var effectiveQuery: ArtistListQuery {
        ArtistListQuery(search: trimmedSearch, favoritesOnly: favoritesOnly)
    }

    private var trimmedSearch: String {
        searchText.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    private var isSearching: Bool {
        !trimmedSearch.isEmpty
    }

    /// The names whose letters group the artists found with `search`; nil for
    /// the few that an actual search finds.
    private func letterName(_ search: String) -> KeyPath<Artist, String>? {
        AppMetrics.groupsByLetter && search.isEmpty ? \.name : nil
    }
}

/// A plain list of artists that loads the next page as the end comes into
/// view. Shared by Artists and Favorites.
struct PagedArtistList<Empty: View>: View {
    let collection: PagedCollection<Artist>
    /// The names whose letters group the list; nil for a list not by name.
    var letterName: KeyPath<Artist, String>?
    let pageTitle: String
    @ViewBuilder let empty: Empty

    @State private var rowsCache = LetteredRowsCache<Artist>()

    var body: some View {
        WithPerceptionTracking {
            let rows = rowsCache.rows(of: collection, by: letterName)
            AppList {
                ForEach(rows.rows) { row in
                    WithPerceptionTracking {
                        switch row {
                        case let .letter(letter):
                            LetterHeadingRow(letter: letter)
                        case let .items(artists, _, _):
                            artistRow(artists[artists.startIndex])
                        }
                    }
                }
                if collection.phase == .loadingMore {
                    ProgressView()
                        .frame(maxWidth: .infinity)
                        .listRowSeparator(.hidden)
                        .themedRow(plain: true)
                }
            }
            .padSidebarPageHeading(pageTitle, keepsTitle: true)
            .listStyle(.plain)
            #if os(macOS)
            // A plain Mac list adds about 8pt of cell inset of its own.
            .environment(\.appListHorizontalInset, 8)
            #endif
            .letterIndex(rows)
            .pagedStates(collection) { empty }
            .refreshable { await collection.refresh() }
        }
    }

    private func artistRow(_ artist: Artist) -> some View {
        ArtistRow(artist: artist)
            .onAppear { collection.loadMoreIfNeeded(currentItem: artist) }
            .themedRow(plain: true)
    }
}

/// An artist in a list: portrait, name and number of albums.
struct ArtistRow: View {
    let artist: Artist

    @Environment(Localizer.self) private var t

    var body: some View {
        WithPerceptionTracking {
            let artworkSize = AppMetrics.rowArtwork()
            AppNavigationLink(route: .artist(id: artist.id, name: artist.name)) {
                HStack(spacing: 12) {
                    ArtworkImage(id: artist.coverArt, size: .small, isCircular: true, placeholder: "music.mic")
                        .frame(width: artworkSize, height: artworkSize)
                    VStack(alignment: .leading, spacing: 2) {
                        Text(artist.name)
                            .font(.callout.weight(.medium))
                            .lineLimit(1)
                        if artist.albumCount > 0 {
                            Text(t("artist.info.albumsCount", count: artist.albumCount))
                                .font(.footnote)
                                .themeForeground(.mutedForeground)
                                .lineLimit(1)
                        }
                    }
                }
            }
            #if os(macOS)
            .buttonStyle(.plain)
            #endif
            .listRowSeparator(.hidden)
            .compactRowInsets()
            .contextMenu {
                ArtistMenuItems(artist: artist)
            }
        }
    }
}
