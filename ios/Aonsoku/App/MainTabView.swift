import AonsokuKit
import Perception
import SwiftUI
import UIKit

/// Each tab retains its own navigation path on every supported system.
struct MainTabView: View {
    @State private var presentation = PlayerPresentationState()
    @State private var padChrome = PadNavigationChromeState()
    /// Whether the window has a bottom inset: the home indicator, or the keyboard.
    @State private var hasBottomInset = true
    /// The split view's sidebar before iOS 26, which floats over the page in portrait.
    @State private var columnVisibility = NavigationSplitViewVisibility.automatic
    @Environment(Router.self) private var router
    @Environment(PlayerStore.self) private var player
    @Environment(SettingsStore.self) private var settings
    @Environment(Localizer.self) private var t
    @Environment(\.horizontalSizeClass) private var sizeClass

    var body: some View {
        WithPerceptionTracking {
            @Perception.Bindable var router = router
            Group {
                if #available(iOS 26, *) { modernTabs }
                else { legacyNavigation }
            }
            .onGeometryChange(for: Bool.self, of: { $0.safeAreaInsets.bottom > 0 }) { hasBottomInset = $0 }
            .environment(presentation)
            .padNavigationChromeHost(padChrome)
            .nowPlayingPresentation(presentation)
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
            if sizeClass == .regular {
                NavigationSplitView(columnVisibility: $columnVisibility) {
                    WithPerceptionTracking {
                        List(selection: sidebarSelection) {
                            Label(t("sidebar.home"), systemImage: "house.fill").tag(AppTab.home)
                            Label(t("sidebar.library"), systemImage: "books.vertical.fill").tag(AppTab.library)
                            Label(t("sidebar.miniSearch"), systemImage: "magnifyingglass").tag(AppTab.search)
                        }
                        .listStyle(.sidebar)
                        .scrollContentBackground(.hidden)
                        .themedBackground()
                        .navigationTitle("Aonsoku")
                    }
                } detail: {
                    WithPerceptionTracking {
                        switch router.selectedTab {
                        case .home: home
                        case .library: library
                        case .search: search
                        }
                    }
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

    private var home: some View {
        WithPerceptionTracking {
            @Perception.Bindable var router = router
            NavigationStack(path: $router.homePath) {
                HomeView().appDestinations()
            }
            .playerAccessorySlot(playerSlot(for: .home))
        }
    }

    private var library: some View {
        WithPerceptionTracking {
            @Perception.Bindable var router = router
            NavigationStack(path: $router.libraryPath) {
                LibraryView().appDestinations()
            }
            .playerAccessorySlot(playerSlot(for: .library))
        }
    }

    private var search: some View {
        WithPerceptionTracking {
            @Perception.Bindable var router = router
            NavigationStack(path: $router.searchPath) {
                SearchView().appDestinations()
            }
            .playerAccessorySlot(playerSlot(for: .search))
        }
    }

    /// iPad in regular width floats its own player bar over the content
    /// column, as Apple Music does, instead of using the tab bar accessory.
    private var usesPadBar: Bool {
        UIDevice.current.userInterfaceIdiom == .pad && sizeClass == .regular
    }

    /// Keeps the bar off the screen edge on iPads without a home indicator.
    private var padBarBottomPadding: CGFloat { hasBottomInset ? 4 : 12 }

    private func playerSlot(for tab: AppTab) -> PlayerSlotContent {
        PlayerSlotContent(
            isActive: router.selectedTab == tab, usesPadBar: usesPadBar,
            bottomPadding: padBarBottomPadding, splitSidebarShown: splitSidebarShown
        )
    }

    /// Before iOS 26 the split view reports its sidebar. Nil has the slot
    /// read the iOS 26 tab view's sidebar from UIKit.
    private var splitSidebarShown: Bool? {
        if #available(iOS 26, *) { return nil }
        return columnVisibility == .all || columnVisibility == .doubleColumn
    }

    private var selection: Binding<AppTab> {
        Binding(get: { router.selectedTab }, set: { router.select($0) })
    }

    private var sidebarSelection: Binding<AppTab?> {
        Binding(get: { router.selectedTab }, set: { if let tab = $0 { router.select(tab) } })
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
                // A bar region gives the floating player the scroll edge effect.
                safeAreaBar(edge: .bottom) { slot }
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
    let splitSidebarShown: Bool?

    var body: some View {
        WithPerceptionTracking {
            if usesPadBar {
                PadPlayerBarSlot(
                    isActive: isActive, bottomPadding: bottomPadding,
                    splitSidebarShown: splitSidebarShown
                )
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
