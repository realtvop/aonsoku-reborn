import AonsokuKit
import AppKit
import Perception
import SwiftUI

/// The signed-in Mac window's content, laid out as a landscape iPad: the
/// sidebar and each section's own navigation stack with Back in its page's
/// top bar. The AppKit player (`MacPlayerView`) floats its bar over the
/// content and opens into the full-window player; the shell around both
/// (`MacShellController`) follows the window's state.
struct MacMainView: View {
    /// The detail column moved or resized: the player bar centers in it.
    let columnChanged: () -> Void

    @Environment(Router.self) private var router

    var body: some View {
        WithPerceptionTracking {
            NavigationSplitView(columnVisibility: .constant(.all)) {
                MacSidebar()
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
            .toolbar {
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
}

/// Keeps the sidebar open, with both columns reaching under the toolbar.
private struct MacSplitViewChrome: NSViewRepresentable {
    func makeNSView(context: Context) -> SplitViewReader { SplitViewReader() }

    func updateNSView(_ view: SplitViewReader, context: Context) {
        view.updateColumns()
    }

    static func dismantleNSView(_ view: SplitViewReader, coordinator: ()) {
        view.detach()
    }

    final class SplitViewReader: NSView {
        private weak var lockedItem: NSSplitViewItem?
        private var observations: [NSKeyValueObservation] = []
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
            Self.lock(sidebar)
            guard sidebar !== lockedItem else { return }
            lockedItem = sidebar
            // SwiftUI sets the item up again later, as in a window that was
            // closed and reopened, which allows collapsing once more.
            let relock: (NSSplitViewItem) -> Void = { item in MainActor.assumeIsolated { Self.lock(item) } }
            observations = [
                sidebar.observe(\.canCollapse) { item, _ in relock(item) },
                sidebar.observe(\.canCollapseFromWindowResize) { item, _ in relock(item) },
            ]
        }

        func detach() {
            observations.removeAll()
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

        private static func lock(_ sidebar: NSSplitViewItem) {
            if sidebar.canCollapse { sidebar.canCollapse = false }
            if sidebar.canCollapseFromWindowResize { sidebar.canCollapseFromWindowResize = false }
            if sidebar.isCollapsed { sidebar.isCollapsed = false }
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
