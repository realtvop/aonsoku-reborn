import AonsokuKit
import Perception
import SwiftUI

/// The Library tab, like the web's mobile library: the kinds of things in
/// the library as rows with icon tiles, then the playlists.
struct LibraryView: View {
    @Environment(AppModel.self) private var app
    @Environment(Router.self) private var router
    @Environment(FavoritesStore.self) private var favorites
    @Environment(PlaylistsStore.self) private var playlists
    @Environment(SettingsStore.self) private var settings
    @Environment(NetworkMonitor.self) private var network
    @Environment(LibrarySyncStore.self) private var sync
    @Environment(CompanionStore.self) private var companion
    @Environment(Localizer.self) private var t
    @Environment(\.horizontalSizeClass) private var sizeClass

    /// Playlists shown here; the full list has search and editing.
    private static let playlistLimit = 12

    var body: some View {
        WithPerceptionTracking {
            AppPageScroll {
                VStack(alignment: .leading, spacing: Layout.sectionSpacing) {
                    VStack(spacing: 2) {
                        ForEach(categories) { category in
                            WithPerceptionTracking {
                                Button {
                                    if let route = category.tab.sidebarRoute(preferences: app.services.preferences) {
                                        router.navigate(to: route, sidebarDestination: category.tab)
                                    }
                                } label: {
                                    LibraryRow(title: t(category.titleKey)) {
                                        IconTile(systemImage: category.symbol)
                                    }
                                }
                                .buttonStyle(RowHighlightStyle())
                            }
                        }
                        // Discovery has no tab of its own on phones; it joins
                        // the rows once a Companion Server is set up.
                        if companion.isConfigured {
                            Button {
                                router.navigate(to: .companion)
                            } label: {
                                LibraryRow(title: t("companion.title")) {
                                    IconTile(systemImage: CompanionSymbols.discovery)
                                }
                            }
                            .buttonStyle(RowHighlightStyle())
                        }
                    }
                    .padding(.horizontal, rowInset)
                    playlistsSection
                }
                .padding(.top, 4)
                .padding(.bottom, 24)
            }
            .padSidebarPageHeading(t("sidebar.library"))
            .offlineBanner()
            .themedBackground()
            .rootPageHeader(t("sidebar.library"))
            .refreshable {
                await playlists.reload()
                if network.isOnline, !sync.isSyncing {
                    sync.syncIncremental()
                }
            }
            .task { await playlists.loadIfNeeded() }
        }
    }

    /// Rows reach past the margin by their own padding, so their icons line
    /// up with the titles while the highlight has room around them.
    private var rowInset: CGFloat {
        Layout.margin(sizeClass) - libraryRowPadding
    }

    @ViewBuilder
    private var playlistsSection: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(alignment: .firstTextBaseline, spacing: 12) {
                SectionHeader(title: t("sidebar.playlists"), route: .playlists)
                Button {
                    router.present(.createPlaylist(songs: []))
                } label: {
                    Image(systemName: "plus")
                        .font(.subheadline.weight(.semibold))
                        .frame(width: 28, height: 28)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .foregroundStyle(.tint)
                .accessibilityLabel(t("options.playlist.create"))
            }
            .pageMargins()
            let displayedPlaylists = [Playlist.favoritesSummary(favorites: favorites, t: t)]
                + playlists.playlists.prefix(max(0, Self.playlistLimit - 1))
            VStack(spacing: 2) {
                ForEach(displayedPlaylists) { playlist in
                    WithPerceptionTracking {
                        NavigationLink(value: AppRoute.playlist(id: playlist.id)) {
                            LibraryRow(
                                title: playlist.displayName(t),
                                subtitle: t("playlist.songCount", count: playlist.songCount)
                            ) {
                                PlaylistArtwork(
                                    playlistId: playlist.id,
                                    coverArt: playlist.coverArt,
                                    size: .small
                                )
                                .detailZoomSource(.playlist(playlist.id))
                                .frame(width: 44, height: 44)
                            }
                        }
                        .buttonStyle(RowHighlightStyle())
                        .contextMenu {
                            PlaylistMenuItems(playlist: playlist)
                        }
                    }
                }
            }
            .padding(.horizontal, rowInset)
        }
    }

    /// The categories the user keeps, in their order. They arrange them in
    /// the iPad sidebar.
    private var categories: [LibraryCategory] {
        settings.settings.content.visibleLibraryCategories
    }
}

extension LibraryCategory {
    /// The category whose sidebar tab `tab` is.
    init?(_ tab: AppTab) {
        guard let category = Self.allCases.first(where: { $0.tab == tab }) else { return nil }
        self = category
    }

    var tab: AppTab {
        switch self {
        case .artists: .artists
        case .songs: .songs
        case .albums: .albums
        case .genres: .genres
        case .radios: .radios
        case .downloads: .downloads
        }
    }

    var titleKey: String {
        switch self {
        case .artists: "sidebar.artists"
        case .songs: "sidebar.songs"
        case .albums: "sidebar.albums"
        case .genres: "table.columns.genres"
        case .radios: "sidebar.radios"
        case .downloads: "offline.badge.downloaded"
        }
    }

    var symbol: String {
        switch self {
        case .artists: "music.mic"
        case .songs: "music.note"
        case .albums: "square.stack"
        case .genres: "guitars"
        case .radios: "dot.radiowaves.left.and.right"
        case .downloads: "arrow.down.circle"
        }
    }
}

extension ContentSettings {
    /// The category the iPad sidebar opens for Library: `last` while the
    /// user keeps it, otherwise the first one they keep.
    func sidebarTab(preferring last: AppTab) -> AppTab? {
        let visible = visibleLibraryCategories
        if let category = LibraryCategory(last), visible.contains(category) { return last }
        return visible.first?.tab
    }
}

/// The inset of a library row's content from its highlight.
private let libraryRowPadding: CGFloat = 10

/// A library row: an icon tile or cover, the title and a chevron.
private struct LibraryRow<Leading: View>: View {
    let title: String
    var subtitle: String?
    @ViewBuilder let leading: Leading

    var body: some View {
        WithPerceptionTracking {
            HStack(spacing: 12) {
                leading
                VStack(alignment: .leading, spacing: 1) {
                    Text(title)
                        .font(.callout.weight(.medium))
                        .foregroundStyle(Color.primary)
                        .lineLimit(1)
                    if let subtitle {
                        Text(subtitle)
                            .font(.footnote)
                            .themeForeground(.mutedForeground)
                            .lineLimit(1)
                    }
                }
                Spacer(minLength: 8)
                Image(systemName: "chevron.forward")
                    .font(.footnote.weight(.semibold))
                    .themeForeground(.mutedForeground, opacity: 0.7)
            }
            .padding(.horizontal, libraryRowPadding)
            .frame(minHeight: 56)
            .contentShape(.rect)
        }
    }
}

/// Highlights a row on a rounded patch of the theme's accent while it is
/// pressed, like the web's `active:bg-accent`.
struct RowHighlightStyle: ButtonStyle {
    func makeBody(configuration: Configuration) -> some View {
        WithPerceptionTracking {
            configuration.label
                .background {
                    WithPerceptionTracking {
                        if configuration.isPressed {
                            RoundedRectangle(cornerRadius: 10, style: .continuous)
                                .themeFill(.accent, opacity: 0.7)
                        }
                    }
                }
        }
    }
}
