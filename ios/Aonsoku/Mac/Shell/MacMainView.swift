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
                    MacSplitViewChrome(topSafeArea: MacToolbarLayout.height)
                        .allowsHitTesting(false)
                }
                .onGeometryChange(for: CGRect.self) { $0.frame(in: .global) } action: { _ in
                    columnChanged()
                }
            }
            .toolbar(removing: .title)
            .toolbarBackgroundVisibility(.hidden, for: .windowToolbar)
        }
    }
}

/// Keeps the sidebar open and gives both native columns consistent transparent
/// top safe area in both windowed and full-screen modes.
private struct MacSplitViewChrome: NSViewRepresentable {
    let topSafeArea: CGFloat

    func makeNSView(context: Context) -> SplitViewReader { SplitViewReader() }

    func updateNSView(_ view: SplitViewReader, context: Context) {
        view.topSafeArea = topSafeArea
        view.updateColumns()
    }

    static func dismantleNSView(_ view: SplitViewReader, coordinator: ()) {
        view.detach()
    }

    final class SplitViewReader: NSView {
        var topSafeArea: CGFloat = 0
        private weak var lockedItem: NSSplitViewItem?
        private var observations: [NSKeyValueObservation] = []
        private var safeAreaObservations: [ObjectIdentifier: NSKeyValueObservation] = [:]
        private var windowObservers: [NSObjectProtocol] = []
        private weak var observedWindow: NSWindow?
        private var isUpdatingInsets = false
        private let originalTopInsets = NSMapTable<NSView, NSNumber>.weakToStrongObjects()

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
                if item.viewController.isViewLoaded {
                    let view = item.viewController.view
                    observeSafeArea(of: view)
                    updateTopInset(of: view)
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
            restoreTopInsets()
            observations.removeAll()
            safeAreaObservations.removeAll()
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

        private func observeSafeArea(of view: NSView) {
            let key = ObjectIdentifier(view)
            guard safeAreaObservations[key] == nil else { return }
            safeAreaObservations[key] = view.observe(\.safeAreaInsets) { [weak self] observed, _ in
                MainActor.assumeIsolated {
                    self?.updateTopInset(of: observed)
                }
            }
        }

        func restoreTopInsets() {
            topSafeArea = 0
            for view in originalTopInsets.keyEnumerator().allObjects.compactMap({ $0 as? NSView }) {
                updateTopInset(of: view)
            }
        }

        private func updateTopInset(of view: NSView) {
            guard !isUpdatingInsets else { return }
            isUpdatingInsets = true
            defer { isUpdatingInsets = false }

            var insets = view.additionalSafeAreaInsets
            let originalTop = originalTopInsets.object(forKey: view)
            let target: CGFloat
            if topSafeArea > 0 {
                if originalTop == nil {
                    originalTopInsets.setObject(NSNumber(value: Double(insets.top)), forKey: view)
                }
                let inherited = max(0, view.safeAreaInsets.top - insets.top)
                // The unified toolbar can report an inset taller than the
                // transparent strip, even though no background covers it.
                target = topSafeArea - inherited
            } else if let originalTop {
                target = CGFloat(originalTop.doubleValue)
                originalTopInsets.removeObject(forKey: view)
            } else {
                return
            }
            if abs(insets.top - target) > 0.5 {
                insets.top = target
                view.additionalSafeAreaInsets = insets
            }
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
                .environment(\.macTopBar, MacTopBar(showsBack: false, hidesTitle: false))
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
