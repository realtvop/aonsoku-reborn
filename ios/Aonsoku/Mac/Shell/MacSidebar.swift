import AonsokuKit
import AppKit
import Perception
import SwiftUI

/// The Mac window's sidebar, laid out as the iPad's: Search and Home, the
/// Library categories in the user's order, All Playlists and the playlists,
/// and at the bottom the account, with the library sync's progress above it
/// while it runs.
struct MacSidebar: View {
    static let widths: ClosedRange<CGFloat> = 200...320

    @Environment(Router.self) private var router
    @Environment(FavoritesStore.self) private var favorites
    @Environment(PlaylistsStore.self) private var playlists
    @Environment(SettingsStore.self) private var settings
    @Environment(CompanionStore.self) private var companion
    @Environment(Localizer.self) private var t
    @State private var isEditing = false

    var body: some View {
        WithPerceptionTracking {
            List(selection: selection) {
                row(.search, t("sidebar.miniSearch"), systemImage: "magnifyingglass")
                row(.home, t("sidebar.home"), systemImage: "house.fill")
                if companion.isConfigured {
                    row(.discovery, t("companion.title"), systemImage: CompanionSymbols.discovery)
                }
                Section {
                    if isEditing {
                        editableCategories
                    } else {
                        visibleCategories
                    }
                } header: {
                    libraryHeader
                }
                .collapsible(false)
                Section(t("sidebar.playlists")) {
                    // Every playlist as tiles, with their search and order, as
                    // Apple Music's All Playlists.
                    row(.playlists, t("native.mac.sidebar.allPlaylists"), systemImage: "square.grid.2x2")
                    ForEach([Playlist.favoritesSummary(favorites: favorites, t: t)] + playlists.playlists) { playlist in
                        WithPerceptionTracking {
                            SidebarPlaylistRow(playlist: playlist)
                        }
                    }
                    Button {
                        router.present(.createPlaylist(songs: []))
                    } label: {
                        Label {
                            Text(t("options.playlist.create"))
                        } icon: {
                            Image(systemName: "plus").themeForeground(.primary)
                        }
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .contentShape(.rect)
                    }
                    .buttonStyle(.plain)
                }
            }
            .listStyle(.sidebar)
            .appHideScrollEdgeEffects(for: .top)
            .overlay(alignment: .top) {
                MacTopBarOverlay {
                    MacWindowDragStrip()
                        .padding(.leading, MacToolbarLayout.windowControlsClearance)
                }
            }
            .tint(nil)
            .background { MacSidebarReclick { router.popToRoot() }.allowsHitTesting(false) }
            .appSafeAreaBar(edge: .bottom) {
                VStack(spacing: 0) {
                    SidebarSyncFooter()
                    MacAccountBar()
                }
            }
            .onDisappear { isEditing = false }
            // Not initially: the server is unknown until the first check.
            .appOnChange(of: companion.isConfigured) { _, isConfigured in
                if !isConfigured, router.section == .discovery { router.select(section: .home) }
            }
            // Links to Discovery select its row while there is one.
            .appOnChange(of: companion.isConfigured, initial: true) { _, isConfigured in
                router.showsDiscoverySection = isConfigured
            }
            .appOnChange(of: showsHiddenCategory, initial: true) { _, isHidden in
                guard isHidden else { return }
                router.select(section: content.visibleLibraryCategories.first?.section ?? .home)
            }
        }
    }

    private func row(_ section: SidebarSection, _ title: String, systemImage: String) -> some View {
        Label {
            Text(title)
        } icon: {
            Image(systemName: systemImage).themeForeground(.primary)
        }
        .background { MacSidebarRowHighlight().allowsHitTesting(false) }
        .tag(section)
    }

    // MARK: Library

    private var libraryHeader: some View {
        HStack {
            Text(t("sidebar.library"))
            Spacer()
            if isEditing {
                Button(t("native.mac.sidebar.done")) {
                    isEditing = false
                }
                .buttonStyle(.borderless)
                .padding(.trailing, 8)
            }
        }
        .contentShape(.rect)
        .contextMenu {
            if !isEditing {
                Button(t("native.mac.sidebar.edit")) {
                    isEditing = true
                }
            }
        }
    }

    /// The categories the user keeps, which also move by dragging outside of
    /// editing.
    private var visibleCategories: some View {
        ForEach(content.visibleLibraryCategories) { category in
            WithPerceptionTracking {
                row(category.section, t(category.titleKey), systemImage: category.symbol)
            }
        }
        .onMove { source, destination in
            var visible = content.visibleLibraryCategories
            visible.move(fromOffsets: source, toOffset: destination)
            // Hidden categories keep their places.
            var moved = visible.makeIterator()
            let order = content.libraryCategories.compactMap { content.isHidden($0) ? $0 : moved.next() }
            settings.update { $0.content.setLibraryOrder(order) }
        }
    }

    /// Every category in the user's order, with a checkmark for the ones the
    /// sidebar shows. The label beside it drags the row.
    private var editableCategories: some View {
        ForEach(content.libraryCategories) { category in
            WithPerceptionTracking {
                let isShown = !content.isHidden(category)
                HStack(spacing: 8) {
                    Button {
                        settings.update { $0.content.setHidden(isShown, for: category) }
                    } label: {
                        Group {
                            if isShown {
                                Image(systemName: "checkmark.circle.fill").themeForeground(.primary)
                            } else {
                                Image(systemName: "circle").themeForeground(.mutedForeground)
                            }
                        }
                        .font(.title3)
                        .contentShape(.circle)
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel(t(category.titleKey))
                    .accessibilityAddTraits(isShown ? .isSelected : [])
                    Label {
                        Text(t(category.titleKey))
                    } icon: {
                        Image(systemName: category.symbol).themeForeground(.primary)
                    }
                    .accessibilityHidden(true)
                    Spacer(minLength: 0)
                    Image(systemName: "line.3.horizontal")
                        .themeForeground(.mutedForeground)
                        .accessibilityHidden(true)
                }
            }
        }
        .onMove { source, destination in
            var order = content.libraryCategories
            order.move(fromOffsets: source, toOffset: destination)
            settings.update { $0.content.setLibraryOrder(order) }
        }
    }

    private var content: ContentSettings { settings.settings.content }

    /// The selected page is a category the user hid. It changes once
    /// editing ends, not while the user is still choosing.
    private var showsHiddenCategory: Bool {
        guard !isEditing, let category = LibraryCategory.allCases.first(where: { $0.section == router.section })
        else { return false }
        return content.isHidden(category)
    }

    /// Clicking a row selects its section; clicking the selected one again
    /// returns it to its root (`MacSidebarReclick`).
    private var selection: Binding<SidebarSection?> {
        Binding(
            get: { router.section },
            set: { if let section = $0, section != router.section { router.select(section: section) } }
        )
    }
}

/// Keeps the native gray selection of a sidebar row when its table has focus.
private struct MacSidebarRowHighlight: NSViewRepresentable {
    func makeNSView(context: Context) -> Reader { Reader() }

    func updateNSView(_ view: Reader, context: Context) {
        view.useSecondaryHighlight()
    }

    final class Reader: NSView {
        private weak var observedRow: NSTableRowView?
        private var emphasisObservation: NSKeyValueObservation?

        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            useSecondaryHighlight()
        }

        func useSecondaryHighlight() {
            let row = window == nil ? nil : tableRow
            if observedRow !== row {
                observedRow = row
                emphasisObservation = row?.observe(\.isEmphasized) { row, _ in
                    MainActor.assumeIsolated {
                        if row.isEmphasized { row.isEmphasized = false }
                    }
                }
            }
            if let row, row.isEmphasized { row.isEmphasized = false }
        }

        private var tableRow: NSTableRowView? {
            var ancestor = superview
            while let view = ancestor {
                if let row = view as? NSTableRowView { return row }
                ancestor = view.superview
            }
            return nil
        }
    }
}

private extension LibraryCategory {
    var section: SidebarSection {
        switch self {
        case .artists: .artists
        case .songs: .songs
        case .albums: .albums
        case .genres: .genres
        case .radios: .radios
        case .downloads: .downloads
        }
    }
}

/// One of the user's playlists. Songs dropped on it are added to it.
private struct SidebarPlaylistRow: View {
    let playlist: Playlist

    @Environment(FavoritesStore.self) private var favorites
    @Environment(PlaylistsStore.self) private var playlists
    @Environment(SessionStore.self) private var session
    @Environment(ToastCenter.self) private var toasts
    @Environment(Localizer.self) private var t
    @State private var isTargeted = false

    var body: some View {
        WithPerceptionTracking {
            Label {
                Text(playlist.displayName(t))
                    .lineLimit(1)
            } icon: {
                if playlist.isFavorites {
                    PlaylistArtwork(
                        playlistId: playlist.id,
                        coverArt: nil,
                        size: .small
                    )
                    .frame(width: Layout.sidebarArtworkSize, height: Layout.sidebarArtworkSize)
                } else {
                    // A nil cover draws the same placeholder tile as the other rows.
                    ArtworkImage(
                        id: playlist.coverArt, size: .small,
                        placeholder: "music.note.list"
                    )
                    .frame(width: Layout.sidebarArtworkSize, height: Layout.sidebarArtworkSize)
                }
            }
            .background { MacSidebarRowHighlight().allowsHitTesting(false) }
            .tag(SidebarSection.playlist(id: playlist.id))
            .contextMenu { PlaylistMenuItems(playlist: playlist) }
            .dropDestination(for: MacSongTransfer.self) { items, _ in
                let ids = items.flatMap(\.songIds)
                guard !ids.isEmpty else { return false }
                if playlist.isFavorites {
                    Task { await favorites.setFavorite(songIds: ids, isFavorite: true) }
                    return true
                }
                guard playlist.isOwned(by: session.account?.username) else { return false }
                Task { await add(ids) }
                return true
            } isTargeted: { isTargeted = $0 }
            .listRowBackground(
                isTargeted ? RoundedRectangle(cornerRadius: 5).fill(.tint.opacity(0.25)) : nil
            )
        }
    }

    /// Adds the songs, saying which were already in the playlist, as Add
    /// to Playlist does.
    private func add(_ ids: [String]) async {
        do {
            let skipped = Set(try await playlists.add(songIds: ids, to: playlist.id))
            let name = ["name": playlist.name]
            if skipped.isSuperset(of: ids) {
                toasts.show(.key("native.playlist.alreadyAdded", name), style: .info, systemImage: "checkmark.circle")
            } else if !skipped.isEmpty {
                toasts.success("native.playlist.addedSkipped", name)
            } else {
                toasts.success("native.playlist.added", name)
            }
        } catch {
            toasts.show(error: error, fallbackKey: "native.playlist.addFailed")
        }
    }
}

/// The library sync's progress while it runs.
private struct SidebarSyncFooter: View {
    @Environment(LibrarySyncStore.self) private var sync
    @Environment(Localizer.self) private var t

    var body: some View {
        WithPerceptionTracking {
            if sync.isSyncing, let text = SyncPhaseText.text(sync.phase, t, operation: sync.operation) {
                VStack(alignment: .leading, spacing: 6) {
                    Text(text)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                    if let fraction = sync.phase.fraction {
                        ProgressView(value: fraction)
                            .controlSize(.small)
                    } else {
                        ProgressView()
                            .progressViewStyle(.linear)
                            .controlSize(.small)
                    }
                }
                .padding(.horizontal, 16)
                .padding(.vertical, 10)
                .accessibilityElement(children: .combine)
            }
        }
    }
}
