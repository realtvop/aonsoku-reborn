import AonsokuKit
import AppKit
import Perception
import SwiftUI

/// The signed-in Mac window, laid out as a landscape iPad: the sidebar, each
/// section's own navigation stack with Back in the toolbar, and
/// the player bar floating over the content, which opens into the
/// full-window player.
struct MacMainView: View {
    @Environment(Router.self) private var router
    @Environment(PlayerPresentationState.self) private var presentation
    @Environment(PlaylistsStore.self) private var playlists
    @Environment(PinnedHomeStore.self) private var pinned
    @Environment(\.openSettings) private var openSettings
    @Environment(\.macFullScreenToolbarHeight) private var fullScreenToolbarHeight

    @AppStorage("mac.sidebar.section") private var storedSection = SidebarSection.home.storageKey
    @State private var chrome = PadNavigationChromeState()
    @State private var placement = MacPlayerBarPlacement()

    var body: some View {
        WithPerceptionTracking {
            let isCovered = router.isNowPlayingPresented
            splitView
                .onGeometryChange(for: CGRect.self) { $0.frame(in: .global) } action: { frame in
                    placement.windowChanged(to: frame, in: presentation)
                }
                .nowPlayingPresentation(presentation)
                .overlay(alignment: .topLeading) {
                    if fullScreenToolbarHeight != nil, isCovered {
                        MacToolbarBand(alignment: .leading) { _ in
                            MacCloseNowPlayingButton()
                                .labelStyle(.iconOnly)
                                .appGlassButtonStyle()
                                .padding(.leading, 12)
                        }
                    }
                }
                .modifier(MacShellObservers(storedSection: $storedSection))
                .globalPresentations(.root)
                .onAppear {
                    router.settingsWindowOpener = { openSettings() }
                    if let section = SidebarSection(storageKey: storedSection) {
                        router.section = section
                    }
                    placement.windowAppeared(in: presentation)
                }
                .onDisappear {
                    presentation.accessory = nil
                    presentation.panel = nil
                }
                .task { await playlists.loadIfNeeded() }
                .task(id: pinned.items) { await pinned.refresh() }
                .environment(chrome)
                .environment(\.horizontalSizeClass, .regular)
        }
    }

    private var splitView: some View {
        WithPerceptionTracking {
            // The window's toolbar stays above the full-window player.
            let isCovered = router.isNowPlayingPresented
            let canGoBack = router.canGoBack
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
                        .overlay(alignment: .topLeading) {
                            if fullScreenToolbarHeight != nil, !isCovered, canGoBack {
                                MacToolbarBand(alignment: .leading) { _ in
                                    MacBackButton()
                                        .labelStyle(.iconOnly)
                                        .appGlassButtonStyle()
                                        .padding(.leading, 12)
                                }
                            }
                        }
                        .id(router.section)
                }
                .background {
                    MacSplitViewChrome(fullScreenTopInset: fullScreenToolbarHeight ?? 0)
                        .allowsHitTesting(false)
                }
                .onGeometryChange(for: CGFloat.self) { $0.frame(in: .global).minX } action: { leading in
                    placement.columnMoved(to: leading, in: presentation)
                }
            }
            .toolbar {
                if fullScreenToolbarHeight != nil {
                    // Keep a native toolbar for AppKit's hover reveal.
                    ToolbarItem(placement: .navigation) {
                        Spacer(minLength: 0)
                            .frame(width: 1, height: 1)
                            .accessibilityHidden(true)
                    }
                } else {
                    if isCovered {
                        ToolbarItem(placement: .navigation) { MacCloseNowPlayingButton() }
                            .appHideSharedBackground()
                    } else if canGoBack {
                        ToolbarItem(placement: .navigation) { MacBackButton() }
                    }
                }
            }
            .toolbar(removing: .title)
            .toolbarBackgroundVisibility(fullScreenToolbarHeight == nil ? .hidden : .automatic, for: .windowToolbar)
        }
    }
}

/// Keeps the sidebar open and gives both native columns full-screen top clearance.
private struct MacSplitViewChrome: NSViewRepresentable {
    let fullScreenTopInset: CGFloat

    func makeNSView(context: Context) -> SplitViewReader { SplitViewReader() }

    func updateNSView(_ view: SplitViewReader, context: Context) {
        view.fullScreenTopInset = fullScreenTopInset
        view.updateColumns()
    }

    static func dismantleNSView(_ view: SplitViewReader, coordinator: ()) {
        view.restoreTopInsets()
    }

    final class SplitViewReader: NSView {
        var fullScreenTopInset: CGFloat = 0
        private weak var lockedItem: NSSplitViewItem?
        private var observations: [NSKeyValueObservation] = []
        private let originalTopInsets = NSMapTable<NSView, NSNumber>.weakToStrongObjects()

        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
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
            for item in controller.splitViewItems where item.viewController.isViewLoaded {
                updateTopInset(of: item.viewController.view)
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

        func restoreTopInsets() {
            fullScreenTopInset = 0
            for view in originalTopInsets.keyEnumerator().allObjects.compactMap({ $0 as? NSView }) {
                updateTopInset(of: view)
            }
        }

        private func updateTopInset(of view: NSView) {
            var insets = view.additionalSafeAreaInsets
            let originalTop = originalTopInsets.object(forKey: view)
            let top: CGFloat
            if fullScreenTopInset > 0 {
                if originalTop == nil {
                    originalTopInsets.setObject(NSNumber(value: Double(insets.top)), forKey: view)
                }
                let original = originalTop.map { CGFloat($0.doubleValue) } ?? insets.top
                let inherited = max(0, view.safeAreaInsets.top - insets.top)
                top = max(original, fullScreenTopInset - inherited)
            } else if let originalTop {
                top = CGFloat(originalTop.doubleValue)
                originalTopInsets.removeObject(forKey: view)
            } else {
                return
            }
            if insets.top != top {
                insets.top = top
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

/// What the window follows: the selection to restore, a playlist deleted
/// under its own section, playback that starts and Now Playing opening.
private struct MacShellObservers: ViewModifier {
    @Binding var storedSection: String

    @Environment(Router.self) private var router
    @Environment(PlaylistsStore.self) private var playlists
    @Environment(SettingsStore.self) private var settings
    @Environment(PlayerStore.self) private var player

    @State private var coveredFocus = CoveredFocus()

    func body(content: Content) -> some View {
        WithPerceptionTracking {
            content
                .appOnChange(of: router.section) { _, section in
                    storedSection = section.storageKey
                }
                .appOnChange(of: playlists.playlists.map(\.id)) { _, ids in
                    // A playlist deleted from its own page leaves its section.
                    if case let .playlist(id) = router.section, id != Playlist.favoritesID,
                       playlists.phase == .loaded, !ids.contains(id) {
                        router.select(section: .home)
                    }
                }
                .appOnChange(of: player.playbackStarts) {
                    if settings.settings.playback.autoOpenNowPlaying, router.topLayer == .root {
                        router.presentNowPlaying()
                    }
                }
                .appOnChange(of: router.isNowPlayingPresented) { _, isPresented in
                    // The covered page's fields and lists give up the keyboard,
                    // and the one that had it takes it back when the page shows.
                    guard let window = NSApp.windows.first(where: {
                        $0.identifier?.rawValue.hasPrefix(MacWindowID.main) == true
                    }) else { return }
                    if isPresented {
                        coveredFocus.view = CoveredFocus.view(holding: window)
                        window.makeFirstResponder(nil)
                    } else if let view = coveredFocus.view, view.window === window,
                              !view.isHiddenOrHasHiddenAncestor {
                        window.makeFirstResponder(view)
                    }
                }
        }
    }

    /// The page view that had the keyboard when Now Playing covered it.
    private final class CoveredFocus {
        weak var view: NSView?

        /// The view holding `window`'s keyboard: a text field rather than the
        /// window's shared field editor that edits it.
        static func view(holding window: NSWindow) -> NSView? {
            let responder = window.firstResponder
            if let editor = responder as? NSText, editor.isFieldEditor {
                return editor.delegate as? NSView
            }
            return (responder as? NSView).flatMap { $0.window === window ? $0 : nil }
        }
    }
}

/// One section's navigation stack, over the router's path for it.
private struct MacSectionStack: View {
    let section: SidebarSection

    @Environment(Router.self) private var router

    var body: some View {
        WithPerceptionTracking {
            NavigationStack(path: router.sectionPath(for: section)) {
                MacSectionRoot(section: section)
                    .appDestinations()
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
        case .playlists: PlaylistsListView()
        case let .playlist(id): PlaylistDetailView(playlistId: id)
        }
    }
}

/// Returns from the full-window player, whose grabber sits below the toolbar.
/// It is drawn as the controls of that player, which is dark in every theme.
private struct MacCloseNowPlayingButton: View {
    @Environment(Router.self) private var router
    @Environment(Localizer.self) private var t

    var body: some View {
        WithPerceptionTracking {
            let label = t("native.mac.player.hideNowPlaying")
            Button {
                router.isNowPlayingPresented = false
            } label: {
                Label(label, systemImage: "chevron.down")
            }
            .help(label)
            .environment(\.colorScheme, .dark)
        }
    }
}

/// Returns to the previous page in the selected section.
private struct MacBackButton: View {
    @Environment(Router.self) private var router
    @Environment(Localizer.self) private var t

    var body: some View {
        WithPerceptionTracking {
            let label = t("navigation.back")
            Button {
                router.goBack()
            } label: {
                Label(label, systemImage: "chevron.backward")
            }
            .help(label)
        }
    }
}
