import AonsokuKit
import Perception
import SwiftUI
import UIKit

/// Each tab retains its own navigation path on every supported system.
struct MainTabView: View {
    @State private var presentation = PlayerPresentationState()
    @State private var padChrome = PadNavigationChromeState()
    @State private var windowState = TabWindowState()
    /// The split view's sidebar before iOS 26, which floats over the page in portrait.
    @State private var columnVisibility = NavigationSplitViewVisibility.automatic
    @Environment(AppModel.self) private var app
    @Environment(Router.self) private var router
    @Environment(PlayerStore.self) private var player
    @Environment(PlaylistsStore.self) private var playlists
    @Environment(SettingsStore.self) private var settings
    @Environment(Localizer.self) private var t
    @Environment(\.horizontalSizeClass) private var sizeClass
    @Environment(\.scenePhase) private var scenePhase

    var body: some View {
        WithPerceptionTracking {
            @Perception.Bindable var router = router
            Group {
                if #available(iOS 26, *) {
                    if isPad {
                        PadTabBarController(
                            app: app, router: router, presentation: presentation, padChrome: padChrome,
                            selectedTab: router.selectedTab, currentPageTitle: currentPageTitle,
                            isCompact: sizeClass == .compact,
                            homeScrollOffset: padChrome.homeScrollOffset,
                            usesPadBar: usesPadBar, windowState: windowState,
                            libraryLayout: settings.settings.content, playlists: playlists.playlists,
                            language: t.language
                        )
                        .ignoresSafeArea()
                    } else {
                        modernTabs
                    }
                } else {
                    legacyNavigation
                }
            }
            .onGeometryChange(for: Bool.self, of: { $0.safeAreaInsets.bottom > 0 }) {
                windowState.hasBottomInset = $0
            }
            .environment(presentation)
            .padNavigationChromeHost(padChrome)
            .nowPlayingPresentation(presentation)
            .task { await playlists.loadIfNeeded() }
            .appOnChange(of: scenePhase, initial: true) { _, phase in
                if isPad { windowState.scenePhase = phase }
            }
            .appOnChange(of: sidebarDestinations, initial: true) { _, destinations in
                router.sidebarDestinations = destinations
            }
            .appOnChange(of: sizeClass, initial: true) { _, sizeClass in
                if isPad, sizeClass == .compact {
                    if padChrome.homeScrollOffset != 0 { padChrome.homeScrollOffset = 0 }
                    router.adaptSelectionForCompact(preferences: app.services.preferences)
                }
            }
            .sheet(isPresented: $router.isAccountPresented) {
                WithPerceptionTracking { AccountView() }
            }
            .appOnChange(of: player.playbackStarts) {
                if settings.settings.playback.autoOpenNowPlaying, router.topLayer == .root {
                    router.presentNowPlaying()
                }
            }
            .globalPresentations(.root)
        }
    }

    @available(iOS 26, *)
    private var modernTabs: some View {
        WithPerceptionTracking {
            TabView(selection: selection) {
                Tab(t("sidebar.home"), systemImage: "house.fill", value: AppTab.home) { home }
                Tab(t("sidebar.library"), systemImage: "books.vertical.fill", value: AppTab.library) { library }
                Tab(t("sidebar.miniSearch"), systemImage: "magnifyingglass", value: AppTab.search, role: .search) { search }
            }
            .tabViewStyle(.sidebarAdaptable)
            .tabBarMinimizeBehavior(.onScrollDown)
            .playerBottomAccessory(isEnabled: !usesPadBar, presentation: presentation)
        }
    }

    private var legacyNavigation: some View {
        WithPerceptionTracking {
            if usesPadBar {
                NavigationSplitView(columnVisibility: $columnVisibility) {
                    LegacyPadSidebar()
                } detail: {
                    WithPerceptionTracking {
                        tabStack(router.selectedTab).id(router.selectedTab)
                    }
                }
                .appOnChange(of: columnVisibility, initial: true) { _, visibility in
                    let shown = visibility == .all || visibility == .doubleColumn
                    padChrome.isSidebarShown = shown
                    router.isSidebarShown = shown
                }
                .onReceive(NotificationCenter.default.publisher(for: .togglePadSidebar)) { _ in
                    columnVisibility = padChrome.isSidebarShown ? .detailOnly : .all
                }
            } else {
                TabView(selection: selection) {
                    home.tabItem { Label(t("sidebar.home"), systemImage: "house.fill") }.tag(AppTab.home)
                    library.tabItem { Label(t("sidebar.library"), systemImage: "books.vertical.fill") }.tag(AppTab.library)
                    search.tabItem { Label(t("sidebar.miniSearch"), systemImage: "magnifyingglass") }.tag(AppTab.search)
                }
            }
        }
    }

    private var home: some View { tabStack(.home) }
    private var library: some View { tabStack(.library) }
    private var search: some View { tabStack(.search) }

    private func tabStack(_ tab: AppTab) -> AppTabStack {
        AppTabStack(tab: tab, windowState: windowState)
    }

    /// Library categories a link opens as their sidebar tab. Playlist links
    /// and categories the user hid push onto the current stack instead.
    private var sidebarDestinations: Set<AppTab> {
        guard usesPadBar else { return [] }
        return Set(settings.settings.content.visibleLibraryCategories.map(\.tab))
    }

    private var currentPageTitle: String? {
        guard usesPadBar, let route = router.currentPath.last else { return nil }
        return padChrome.pageTitle(for: route) ?? route.padPageTitle(t, playlists: playlists.playlists)
    }

    private var isPad: Bool { UIDevice.current.userInterfaceIdiom == .pad }

    /// iPad in regular width floats its own player bar over the content
    /// column, as Apple Music does, instead of using the tab bar accessory.
    private var usesPadBar: Bool {
        isPad && sizeClass == .regular
    }

    private var selection: Binding<AppTab> {
        Binding(get: { router.selectedTab }, set: { router.select($0) })
    }
}

/// The split view's sidebar before iOS 26. Edit arranges the Library
/// categories and hides them, like the UIKit sidebar on iOS 26.
private struct LegacyPadSidebar: View {
    @Environment(Router.self) private var router
    @Environment(PlaylistsStore.self) private var playlists
    @Environment(SettingsStore.self) private var settings
    @Environment(Localizer.self) private var t
    @State private var editMode = EditMode.inactive

    var body: some View {
        WithPerceptionTracking {
            // Rows aren't selected while editing, and no selection circles appear.
            List(selection: isEditing ? nil : selection) {
                Label(t("sidebar.miniSearch"), systemImage: "magnifyingglass").tag(AppTab.search)
                Label(t("sidebar.home"), systemImage: "house.fill").tag(AppTab.home)
                Section(t("sidebar.library")) {
                    if isEditing {
                        editableCategories
                    } else {
                        ForEach(content.visibleLibraryCategories) { category in
                            WithPerceptionTracking {
                                Label(t(category.titleKey), systemImage: category.symbol).tag(category.tab)
                            }
                        }
                    }
                }
                Section {
                    ForEach(playlists.playlists) { playlist in
                        Label {
                            Text(playlist.name)
                        } icon: {
                            ArtworkImage(
                                id: playlist.coverArt, size: .small,
                                cornerRadius: Layout.rowArtworkRadius, placeholder: "music.note.list"
                            )
                            .frame(width: Layout.sidebarArtworkSize, height: Layout.sidebarArtworkSize)
                        }
                        .contextMenu { PlaylistMenuItems(playlist: playlist) }
                        .tag(AppTab.playlist(id: playlist.id))
                    }
                } header: {
                    HStack {
                        Text(t("sidebar.playlists"))
                        Spacer()
                        Button {
                            router.present(.createPlaylist(songs: []))
                        } label: {
                            Image(systemName: "plus")
                        }
                        .buttonStyle(.plain)
                        .accessibilityLabel(t("options.playlist.create"))
                    }
                }
            }
            .listStyle(.sidebar)
            .scrollContentBackground(.hidden)
            .themedBackground()
            .safeAreaInset(edge: .bottom, spacing: 0) {
                SidebarAccountBar()
                    .background(.thickMaterial, ignoresSafeAreaEdges: .bottom)
            }
            .navigationTitle("Aonsoku")
            .toolbar {
                ToolbarItem(placement: .primaryAction) { EditButton() }
            }
            .environment(\.editMode, $editMode)
            .onDisappear { editMode = .inactive }
            .appOnChange(of: showsHiddenCategory, initial: true) { _, hidden in
                guard hidden else { return }
                router.select(content.sidebarTab(preferring: router.lastLibraryTab) ?? .library, resetPaths: true)
            }
        }
    }

    /// Every category in the user's order, with a checkmark for the ones
    /// the sidebar shows.
    private var editableCategories: some View {
        ForEach(content.libraryCategories) { category in
            WithPerceptionTracking {
                let shown = !content.isHidden(category)
                Button {
                    settings.update { $0.content.setHidden(shown, for: category) }
                } label: {
                    HStack(spacing: 12) {
                        Group {
                            if shown {
                                Image(systemName: "checkmark.circle.fill").foregroundStyle(.tint)
                            } else {
                                Image(systemName: "circle").themeForeground(.mutedForeground)
                            }
                        }
                        .font(.title3)
                        Label(t(category.titleKey), systemImage: category.symbol)
                        Spacer(minLength: 0)
                    }
                    .contentShape(.rect)
                }
                .buttonStyle(.plain)
                .accessibilityAddTraits(shown ? .isSelected : [])
            }
        }
        .onMove { source, destination in
            var order = content.libraryCategories
            order.move(fromOffsets: source, toOffset: destination)
            settings.update { $0.content.setLibraryOrder(order) }
        }
    }

    private var content: ContentSettings { settings.settings.content }

    private var isEditing: Bool { editMode.isEditing }

    /// The selected page is a category the user hid. It changes once
    /// editing ends, not while the user is still choosing.
    private var showsHiddenCategory: Bool {
        guard !isEditing, let category = LibraryCategory(router.selectedTab) else { return false }
        return content.isHidden(category)
    }

    private var selection: Binding<AppTab?> {
        Binding(get: { router.selectedTab }, set: { if let tab = $0 { router.select(tab, resetPaths: true) } })
    }
}

/// Window values shared with the separately hosted iPad tab content.
@MainActor
@Perceptible
final class TabWindowState {
    var hasBottomInset = true
    var scenePhase: ScenePhase = .inactive
}

/// Shared by the SwiftUI tab and split views and by each UIKit tab's host.
struct AppTabStack: View {
    let tab: AppTab
    let windowState: TabWindowState
    @Environment(AppModel.self) private var app
    @Environment(Router.self) private var router
    @Environment(PadNavigationChromeState.self) private var padChrome

    var body: some View {
        WithPerceptionTracking {
            // Track path mutations on iOS 16, where the binding is read by NavigationStack.
            let _ = router.path(for: tab)
            ZStack(alignment: .bottom) {
                NavigationStack(path: router.binding(for: tab)) {
                    WithPerceptionTracking {
                        root.appDestinations(in: tab)
                    }
                }
                .overlay(alignment: .top) { PadSidebarStatusBarBlur() }
                .padding(.bottom, bodyBottomPadding)
            }
            .playerAccessorySlot(
                PlayerSlotContent(
                    isActive: router.selectedTab == tab, usesPadBar: padChrome.isPadRegular,
                    bottomPadding: windowState.hasBottomInset ? 12 : 16
                )
            )
        }
    }

    private var bodyBottomPadding: CGFloat {
        guard #available(iOS 26, *), UIDevice.current.userInterfaceIdiom == .pad,
              padChrome.isPadRegular else { return 0 }
        return PadPlayerBarLayout.reservedHeight(
            bottomPadding: windowState.hasBottomInset ? 12 : 16
        )
    }

    @ViewBuilder
    private var root: some View {
        switch tab {
        case .home: HomeView()
        case .library: LibraryView()
        case .search: SearchView()
        default:
            if let route = tab.sidebarRoute(preferences: app.services.preferences) {
                let canGoBack = router.canReturnFromSidebarTab(tab)
                let backTitle = app.localizer("navigation.back")
                RouteView(route: route)
                    .toolbar {
                        if canGoBack {
                            ToolbarItem(placement: .navigationBarLeading) {
                                Button {
                                    router.returnToSidebarOrigin()
                                } label: {
                                    Label(backTitle, systemImage: "chevron.backward")
                                        .labelStyle(.iconOnly)
                                }
                            }
                        }
                    }
            }
        }
    }
}

@available(iOS 26, *)
private extension View {
    /// The native accessory carries the mini player on iPhone and in narrow
    /// iPad windows. iOS 26.0 cannot remove it, so there it stays hidden and
    /// silent while the iPad bar owns the layout.
    @ViewBuilder func playerBottomAccessory(
        isEnabled: Bool, presentation: PlayerPresentationState
    ) -> some View {
        if #available(iOS 26.1, *) {
            tabViewBottomAccessory(isEnabled: isEnabled) {
                PlayerAccessorySlot(publishes: isEnabled).environment(presentation)
            }
        } else {
            tabViewBottomAccessory {
                PlayerAccessorySlot(publishes: isEnabled).environment(presentation)
            }
        }
    }
}

private extension View {
    /// Reserves room for the player under a tab's navigation stack, rather
    /// than under the whole TabView. iPhone on iOS 26 leaves that to the
    /// native bottom accessory.
    @ViewBuilder func playerAccessorySlot(_ slot: PlayerSlotContent) -> some View {
        if #available(iOS 26, *) {
            if UIDevice.current.userInterfaceIdiom == .pad {
                // The UIKit host applies the actual bottom safe-area inset.
                // Keep this marker in the host's bounds so it can report the
                // floating bar's window frame without adding a second inset.
                overlay(alignment: .bottom) { slot }
            } else {
                self
            }
        } else {
            safeAreaInset(edge: .bottom, spacing: 0) { slot }
        }
    }
}

/// The iPad bar's slot in regular width, the mini player's slot before
/// iOS 26, or nothing where the native accessory supplies the layout.
private struct PlayerSlotContent: View {
    let isActive: Bool
    let usesPadBar: Bool
    let bottomPadding: CGFloat

    var body: some View {
        WithPerceptionTracking {
            if usesPadBar {
                PadPlayerBarSlot(isActive: isActive, bottomPadding: bottomPadding)
            } else if #available(iOS 26, *) {
                EmptyView()
            } else {
                LegacyPlayerAccessorySlot(isActive: isActive)
                    .padding(.horizontal, 12)
                    .padding(.vertical, 8)
            }
        }
    }
}

/// Layout only. The same presentation host still owns the sole cover and mini player.
private struct LegacyPlayerAccessorySlot: View {
    let isActive: Bool
    @Environment(PlayerPresentationState.self) private var presentation
    @State private var frame = CGRect.zero

    var body: some View {
        WithPerceptionTracking {
            Color.clear
                .frame(height: 36)
                .onGeometryChange(for: CGRect.self, of: { $0.frame(in: .global) }) { rect in
                    frame = rect
                    publish(rect)
                }
                .appOnChange(of: isActive, initial: true) { publish(frame) }
                .allowsHitTesting(false)
                .accessibilityHidden(true)
        }
    }

    private func publish(_ frame: CGRect) {
        guard isActive, frame.width > 0, frame.height > 0 else { return }
        presentation.accessory = PlayerAccessoryLayout(frame: frame, compactProgress: 0)
    }
}
