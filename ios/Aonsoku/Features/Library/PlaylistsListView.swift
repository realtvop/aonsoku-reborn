import AonsokuKit
import Perception
import SwiftUI

/// The user's playlists and those shared with them as tiles or rows, with New
/// Playlist first. Their layout and order are kept.
struct PlaylistsListView: View {
    @State private var searchText = ""
    /// What the library finds for the search, also by pinyin or romaji.
    @State private var matchingIDs: Set<String> = []
    /// Nil until the user picks one.
    @AppStorage("library.playlists.layout.v1") private var savedLayout: CollectionLayout?
    @AppStorage("library.playlists.sort.v1") private var sort = PlaylistSort.recentlyChanged
    @AppStorage("library.playlists.reversed.v1") private var isReversed = false

    @Environment(AppModel.self) private var app
    @Environment(Router.self) private var router
    @Environment(FavoritesStore.self) private var favorites
    @Environment(PlaylistsStore.self) private var playlists
    @Environment(SessionStore.self) private var session
    @Environment(Localizer.self) private var t
    @Environment(\.horizontalSizeClass) private var sizeClass

    var body: some View {
        WithPerceptionTracking {
            let shown = shownPlaylists
            Group {
                switch layout.wrappedValue {
                case .grid: grid(shown)
                case .list: list(shown)
                }
            }
            .loadStates(playlists.phase, isEmpty: false) {
                Task { await playlists.reload() }
            } empty: {
                EmptyStateView(title: t("sidebar.emptyPlaylist"), systemImage: "music.note.list") {
                    Button(t("options.playlist.create"), action: createPlaylist)
                        .appGlassButtonStyle(prominent: true)
                }
            }
            .overlay {
                WithPerceptionTracking {
                    if isSearching, shown.isEmpty {
                        EmptyStateView(title: t("options.playlist.notFound"), systemImage: "magnifyingglass")
                    }
                }
            }
            .offlineBanner()
            .themedBackground()
            .padListNavigationChrome(t("sidebar.playlists"))
            .libraryToolbar {
                CollectionLayoutPicker(layout: layout)
                PlaylistSortMenuItems(sort: $sort, isReversed: $isReversed)
            }
            .appFilterField(text: $searchText, prompt: t("options.playlist.search"))
            .appRefreshable { await playlists.reload() }
            .task { await playlists.loadIfNeeded() }
            .task(id: trimmedSearch) {
                let found = await app.repository.playlistIDs(matching: trimmedSearch)
                if !Task.isCancelled { matchingIDs = found }
            }
        }
    }

    // MARK: Layout

    private func grid(_ shown: [Playlist]) -> some View {
        AppPageScroll {
            TileGrid {
                WithPerceptionTracking {
                    if showsNewPlaylist {
                        NewPlaylistTile(action: createPlaylist)
                    }
                    ForEach(shown) { playlist in
                        WithPerceptionTracking {
                            PlaylistTile(playlist: playlist)
                        }
                    }
                }
            }
            .padding(.top, 8)
            .padding(.bottom, 24)
        }
        .padSidebarPageHeading(t("sidebar.playlists"), keepsTitle: true)
    }

    private func list(_ shown: [Playlist]) -> some View {
        AppList {
            if showsNewPlaylist {
                NewPlaylistRow(action: createPlaylist)
                    .themedRow(plain: true)
            }
            ForEach(shown) { playlist in
                WithPerceptionTracking {
                    PlaylistRow(playlist: playlist)
                        .appSwipeActions(edge: .trailing, allowsFullSwipe: false) {
                            if playlist.isEditable(by: session.account?.username) {
                                // Not a destructive role: the row stays until the
                                // deletion is confirmed.
                                Button {
                                    router.playlistPendingDeletion = playlist
                                } label: {
                                    Label(t("options.playlist.delete"), systemImage: "trash")
                                }
                                .tint(.red)
                                Button {
                                    router.present(.editPlaylist(
                                        playlist, editsOrder: !Layout.movesPlaylistSongsInPlace
                                    ))
                                } label: {
                                    Label(t("options.playlist.edit"), systemImage: "pencil")
                                }
                            }
                        }
                        .themedRow(plain: true)
                }
            }
        }
        .padSidebarPageHeading(t("sidebar.playlists"), keepsTitle: true)
        .appPlainListStyle()
    }

    /// Tiles on a wide page and rows on a phone, until the user picks.
    private var layout: Binding<CollectionLayout> {
        Binding(
            get: { savedLayout ?? (sizeClass == .regular ? .grid : .list) },
            set: { savedLayout = $0 }
        )
    }

    private var showsNewPlaylist: Bool {
        !isSearching
    }

    private func createPlaylist() {
        router.present(.createPlaylist(songs: []))
    }

    // MARK: Playlists

    private var trimmedSearch: String {
        searchText.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    private var isSearching: Bool {
        !trimmedSearch.isEmpty
    }

    private var shownPlaylists: [Playlist] {
        let search = trimmedSearch
        let favoritesPlaylist = Playlist.favoritesSummary(favorites: favorites, t: t)
        let found = search.isEmpty
            ? playlists.playlists
            : playlists.playlists.filter {
                $0.name.localizedStandardContains(search) || matchingIDs.contains($0.id)
            }
        let sorted = sort.ordered(found)
        let ordered = isReversed ? Array(sorted.reversed()) : sorted
        let includesFavorites = search.isEmpty || favoritesPlaylist.name.localizedStandardContains(search)
        return includesFavorites ? [favoritesPlaylist] + ordered : ordered
    }
}

/// The orders the page of playlists offers.
private enum PlaylistSort: String, CaseIterable, Identifiable {
    case name
    case recentlyChanged

    var id: String { rawValue }

    var labelKey: String {
        switch self {
        case .name: "table.columns.name"
        case .recentlyChanged: "native.sort.recentlyChanged"
        }
    }

    func directionKey(isReversed: Bool) -> String {
        switch self {
        case .name: isReversed ? "native.sort.zToA" : "native.sort.aToZ"
        case .recentlyChanged: isReversed ? "native.sort.oldestFirst" : "native.sort.newestFirst"
        }
    }

    /// The store has the most recently changed first.
    func ordered(_ playlists: [Playlist]) -> [Playlist] {
        switch self {
        case .name: playlists.sorted { $0.name.localizedStandardCompare($1.name) == .orderedAscending }
        case .recentlyChanged: playlists
        }
    }
}

/// The orders of the playlists, for their page's menu.
private struct PlaylistSortMenuItems: View {
    @Binding var sort: PlaylistSort
    @Binding var isReversed: Bool

    @Environment(Localizer.self) private var t

    var body: some View {
        WithPerceptionTracking {
            ForEach(PlaylistSort.allCases) { option in
                WithPerceptionTracking {
                    SortMenuItem(
                        title: t(option.labelKey),
                        isSelected: sort == option,
                        direction: t(option.directionKey(isReversed: isReversed))
                    ) {
                        choose(option)
                    }
                }
            }
        }
    }

    /// Changes the order, or turns the current one round.
    private func choose(_ option: PlaylistSort) {
        isReversed = sort == option ? !isReversed : false
        sort = option
    }
}

/// The New Playlist tile: a tinted plus where the cover would be.
private struct NewPlaylistTile: View {
    let action: () -> Void

    @Environment(Localizer.self) private var t

    var body: some View {
        WithPerceptionTracking {
            Button(action: action) {
                VStack(alignment: .leading, spacing: 8) {
                    ArtworkShape()
                        .themeFill(.border)
                        .aspectRatio(1, contentMode: .fit)
                        .overlay {
                            WithPerceptionTracking {
                                Image(systemName: "plus")
                                    .font(.largeTitle.weight(.semibold))
                                    .foregroundStyle(.tint)
                            }
                        }
                    Text(t("options.playlist.create"))
                        .font(.subheadline.weight(.semibold))
                        .foregroundStyle(.tint)
                        .lineLimit(1)
                }
                .contentShape(.rect)
            }
            .buttonStyle(.pressable)
        }
    }
}

/// The New Playlist row: a tinted plus on a tile where the cover would be.
struct NewPlaylistRow: View {
    let action: () -> Void

    @Environment(Localizer.self) private var t

    var body: some View {
        WithPerceptionTracking {
            let artworkSize = AppMetrics.rowArtwork(mobileSize: 48)
            Button(action: action) {
                HStack(spacing: 12) {
                    ArtworkShape()
                        .themeFill(.border)
                        .frame(width: artworkSize, height: artworkSize)
                        .overlay {
                            WithPerceptionTracking {
                                Image(systemName: "plus")
                                    .font(.title3.weight(.semibold))
                                    .foregroundStyle(.tint)
                            }
                        }
                    Text(t("options.playlist.create"))
                        .font(.callout.weight(.medium))
                        .foregroundStyle(.tint)
                    Spacer(minLength: 0)
                }
                .contentShape(.rect)
            }
            .buttonStyle(.plain)
            .listRowSeparator(.hidden)
            .compactRowInsets()
        }
    }
}

/// A playlist in a list: cover, name, length and, for a playlist someone
/// else shared, its owner.
struct PlaylistRow: View {
    let playlist: Playlist

    @Environment(SessionStore.self) private var session
    @Environment(Localizer.self) private var t

    var body: some View {
        WithPerceptionTracking {
            let artworkSize = AppMetrics.rowArtwork(mobileSize: 48)
            AppNavigationLink(route: .playlist(id: playlist.id)) {
                HStack(spacing: 12) {
                    PlaylistArtwork(
                        playlistId: playlist.id,
                        coverArt: playlist.coverArt,
                        size: .small
                    )
                    .detailZoomSource(.playlist(playlist.id))
                    .frame(width: artworkSize, height: artworkSize)
                    VStack(alignment: .leading, spacing: 2) {
                        Text(playlist.displayName(t))
                            .font(.callout.weight(.medium))
                            .lineLimit(1)
                        HStack(spacing: 4) {
                            Text(details)
                                .lineLimit(1)
                            PlaylistCacheBadge(playlistId: playlist.id)
                        }
                        .font(.footnote)
                        .themeForeground(.mutedForeground)
                    }
                }
                .appRowLinkLabel()
            }
            .appRowLinkStyle()
            .listRowSeparator(.hidden)
            .compactRowInsets()
            .contextMenu {
                PlaylistMenuItems(playlist: playlist)
            }
        }
    }

    private var details: String {
        let count = t("playlist.songCount", count: playlist.songCount)
        guard let owner = playlist.owner, !owner.isEmpty,
              !playlist.isOwned(by: session.account?.username)
        else { return count }
        return "\(count) · \(owner)"
    }
}
