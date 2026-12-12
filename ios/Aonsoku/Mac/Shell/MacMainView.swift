import AonsokuKit
import AppKit
import Perception
import SwiftUI

@MainActor
@Observable
final class MacSidebarVisibility {
    private static let storageKey = "mac.sidebar.isHidden"

    private(set) var isHidden = UserDefaults.standard.bool(forKey: storageKey) {
        didSet {
            UserDefaults.standard.set(isHidden, forKey: Self.storageKey)
        }
    }

    var columns: NavigationSplitViewVisibility { isHidden ? .detailOnly : .all }

    func toggle() {
        withAnimation { isHidden.toggle() }
    }
}

/// The signed-in Mac window's content, laid out as a landscape iPad: the
/// sidebar and each section's own navigation stack with Back in its page's
/// top bar. The AppKit player (`MacPlayerView`) floats its bar over the
/// content and opens into the full-window player; the shell around both
/// (`MacShellController`) follows the window's state.
struct MacMainView: View {
    let sidebar: MacSidebarVisibility
    /// The detail column moved or resized: the player bar centers in it.
    let columnChanged: () -> Void

    @Environment(Router.self) private var router
    @Environment(CompanionStore.self) private var companion
    @Environment(SettingsStore.self) private var settings
    @Environment(Localizer.self) private var t
    @State private var isEditingSidebar = false

    var body: some View {
        WithPerceptionTracking {
            let sidebarIsHidden = sidebar.isHidden
            NavigationSplitView(columnVisibility: Binding(
                get: { sidebar.columns },
                // SwiftUI can reset the split view's own visibility as a window reopens.
                set: { _ in }
            )) {
                MacSidebar(isEditing: $isEditingSidebar)
                    // The column only takes the width when it is set last.
                    .toolbar(removing: .sidebarToggle)
                    .navigationSplitViewColumnWidth(
                        min: MacSidebar.widths.lowerBound, ideal: 230, max: MacSidebar.widths.upperBound
                    )
            } detail: {
                WithPerceptionTracking {
                    MacSectionStack(section: router.section)
                        .overlay {
                            MacBackSwipe(section: router.section)
                                .frame(maxWidth: .infinity, maxHeight: .infinity)
                                .allowsHitTesting(false)
                                .accessibilityHidden(true)
                        }
                        .id(router.section)
                }
                .background {
                    MacSplitViewChrome()
                        .allowsHitTesting(false)
                }
                .onGeometryChange(for: CGRect.self) { $0.frame(in: .global) } action: { _ in
                    columnChanged()
                }
            }
            .appOnChange(of: companion.isConfigured, initial: true) { _, isConfigured in
                router.showsDiscoverySection = isConfigured
            }
            // The server is unknown until the first check.
            .appOnChange(of: companion.isConfigured) { _, isConfigured in
                if !isConfigured, router.section == .discovery { router.select(section: .home) }
            }
            .appOnChange(of: showsHiddenCategory, initial: true) { _, isHidden in
                guard isHidden else { return }
                router.select(section: settings.settings.content.visibleLibraryCategories.first?.section ?? .home)
            }
            .toolbar {
                ToolbarItem(placement: .navigation) {
                    let title = t(sidebarIsHidden ? "native.mac.sidebar.show" : "native.mac.sidebar.hide")
                    Button(title, systemImage: "sidebar.left", action: sidebar.toggle)
                        .labelStyle(.iconOnly)
                        .help(title)
                }
                // A page with no title or actions would take the toolbar
                // away, and the traffic lights and the page's top with it.
                if #available(macOS 26, *) {
                    ToolbarSpacer(.flexible)
                } else {
                    ToolbarItem(placement: .navigation) {
                        Color.clear
                            .frame(width: 1, height: 1)
                            .accessibilityHidden(true)
                    }
                }
            }
        }
    }

    private var showsHiddenCategory: Bool {
        guard !isEditingSidebar, let category = LibraryCategory.allCases.first(where: { $0.section == router.section })
        else { return false }
        return settings.settings.content.isHidden(category)
    }
}

/// Lets both columns reach under the toolbar and reserves collapse for the toolbar and menu.
private struct MacSplitViewChrome: NSViewRepresentable {
    func makeNSView(context: Context) -> SplitViewReader { SplitViewReader() }

    func updateNSView(_ view: SplitViewReader, context: Context) {
        view.updateColumns()
    }

    static func dismantleNSView(_ view: SplitViewReader, coordinator: ()) {
        view.detach()
    }

    final class SplitViewReader: NSView {
        private weak var observedSidebar: NSSplitViewItem?
        private var sidebarObservations: [NSKeyValueObservation] = []
        private var windowObservers: [NSObjectProtocol] = []
        private weak var observedWindow: NSWindow?

        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            observeWindowNotifications()
            updateColumns()
            // A new window's split view is set up after this view arrives.
            DispatchQueue.main.async { [weak self] in self?.updateColumns() }
        }

        override func layout() {
            super.layout()
            updateColumns()
        }

        func updateColumns() {
            guard window != nil, let controller = splitController() else { return }
            for item in controller.splitViewItems {
                if item.titlebarSeparatorStyle != .none {
                    item.titlebarSeparatorStyle = .none
                }
                if !item.allowsFullHeightLayout {
                    item.allowsFullHeightLayout = true
                }
            }
            guard let sidebar = controller.splitViewItems.first(where: { $0.behavior == .sidebar }) else { return }
            Self.preventAutomaticCollapse(sidebar)
            guard sidebar !== observedSidebar else { return }
            observedSidebar = sidebar
            // SwiftUI can reset the collapse policy when it sets up the item again.
            let preventCollapse: (NSSplitViewItem) -> Void = { item in
                MainActor.assumeIsolated { Self.preventAutomaticCollapse(item) }
            }
            sidebarObservations = [
                sidebar.observe(\.canCollapse) { item, _ in preventCollapse(item) },
                sidebar.observe(\.canCollapseFromWindowResize) { item, _ in preventCollapse(item) },
            ]
        }

        func detach() {
            sidebarObservations.removeAll()
            observedSidebar = nil
            removeWindowObservers()
        }

        private func observeWindowNotifications() {
            guard observedWindow !== window else { return }
            removeWindowObservers()
            observedWindow = window
            guard let window else { return }
            let center = NotificationCenter.default
            let names: [Notification.Name] = [
                NSWindow.willEnterFullScreenNotification,
                NSWindow.didEnterFullScreenNotification,
                NSWindow.willExitFullScreenNotification,
                NSWindow.didExitFullScreenNotification,
            ]
            windowObservers = names.map { name in
                center.addObserver(forName: name, object: window, queue: .main) { [weak self] _ in
                    MainActor.assumeIsolated {
                        self?.updateColumns()
                    }
                }
            }
        }

        private func removeWindowObservers() {
            let center = NotificationCenter.default
            for observer in windowObservers {
                center.removeObserver(observer)
            }
            windowObservers.removeAll()
            observedWindow = nil
        }

        private func splitController() -> NSSplitViewController? {
            var ancestor = superview
            while let view = ancestor {
                if let splitView = view as? NSSplitView,
                   let controller = splitView.delegate as? NSSplitViewController,
                   controller.splitViewItems.contains(where: { $0.behavior == .sidebar }) {
                    return controller
                }
                ancestor = view.superview
            }
            return nil
        }

        private static func preventAutomaticCollapse(_ sidebar: NSSplitViewItem) {
            if sidebar.canCollapse { sidebar.canCollapse = false }
            if sidebar.canCollapseFromWindowResize { sidebar.canCollapseFromWindowResize = false }
        }
    }
}

/// One section's navigation stack, over the router's path for it. A push
/// or a pop shows its page at once, as a desktop app does.
private struct MacSectionStack: View {
    let section: SidebarSection

    @Environment(Router.self) private var router

    var body: some View {
        WithPerceptionTracking {
            NavigationStack(path: router.sectionPath(for: section)) {
                MacSectionRoot(section: section)
                    .appDestinations()
            }
            .transaction(value: router.sectionPaths[section]) { transaction in
                transaction.disablesAnimations = true
            }
        }
    }
}

/// The page a section opens on.
private struct MacSectionRoot: View {
    let section: SidebarSection

    @Environment(AppModel.self) private var app

    var body: some View {
        WithPerceptionTracking {
            page
                .padPlayerBarInset()
                .appStackPage()
                .environment(\.macTopBar, MacTopBar(hidesTitle: false))
        }
    }

    @ViewBuilder
    private var page: some View {
        switch section {
        case .home: HomeView()
        case .search: SearchView()
        case .albums: AlbumsListView(query: AlbumListPreference.load(app.services.preferences))
        case .artists: ArtistsListView()
        case .songs: SongsListView(query: SongListPreference.load(app.services.preferences))
        case .genres: GenresView()
        case .radios: RadiosView()
        case .downloads: DownloadsView()
        case .discovery: CompanionView()
        case .playlists: PlaylistsListView()
        case let .playlist(id): PlaylistDetailView(playlistId: id)
        }
    }
}

extension AppRoute {
    /// An album's name stays in its header, out of the top bar even scrolled.
    var isAlbum: Bool {
        if case .album = self { return true }
        return false
    }
}
