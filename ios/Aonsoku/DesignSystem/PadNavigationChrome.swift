import AonsokuKit
import Perception
import SwiftUI
import UIKit

@MainActor
@Perceptible
final class PadNavigationChromeState {
    static let homeScrollCollapseDistance: CGFloat = 80

    var isPadRegular: Bool = false
    var isSidebarShown: Bool = false
    var sidebarLayoutRevision = 0
    var homeScrollOffset: CGFloat = 0
    private var pageTitles: [AppRoute: String] = [:]

    var isTopBarMode: Bool { isPadRegular && !isSidebarShown }
    var hidesPageTitleBar: Bool { isPadRegular }

    func pageTitle(for route: AppRoute) -> String? {
        pageTitles[route]
    }

    func reportPageTitle(_ title: String, for route: AppRoute) {
        if pageTitles[route] != title { pageTitles[route] = title }
    }
}

struct PadPageDestination {
    let tab: AppTab
    let route: AppRoute
}

extension EnvironmentValues {
    @Entry var padPageDestination: PadPageDestination?
}

private struct PadPageTitleModifier: ViewModifier {
    let title: String?
    @Environment(\.padPageDestination) private var destination
    @Environment(PadNavigationChromeState.self) private var chrome: PadNavigationChromeState?
    @Environment(Router.self) private var router: Router?
    @Environment(\.horizontalSizeClass) private var sizeClass

    func body(content: Content) -> some View {
        content
            .onAppear { report(title) }
            .appOnChange(of: title) { _, title in report(title) }
            .appOnChange(of: sizeClass) { report(title) }
    }

    private func report(_ title: String?) {
        guard UIDevice.current.userInterfaceIdiom == .pad, sizeClass == .regular,
              let destination, let router, router.selectedTab == destination.tab,
              router.currentPath.last == destination.route,
              let title, !title.isEmpty else { return }
        chrome?.reportPageTitle(title, for: destination.route)
    }
}

extension AppRoute {
    func padPageTitle(_ t: Localizer, playlists: [Playlist]) -> String {
        switch self {
        case let .album(_, preview): preview?.name ?? t("album.headline")
        case let .artist(_, name): name.isEmpty ? t("artist.headline") : name
        case let .playlist(id): playlists.first { $0.id == id }?.name ?? t("playlist.headline")
        case let .albums(filter): filter.pageTitle(t)
        case let .songs(query): query.pageTitle(t)
        case .artists: t("sidebar.artists")
        case .playlists: t("sidebar.playlists")
        case .favorites: t("favorites.headline")
        case .genres: t("table.columns.genres")
        case .radios: t("sidebar.radios")
        case .downloads: t("offline.badge.downloaded")
        }
    }
}

extension View {
    func padNavigationChromeHost(_ chrome: PadNavigationChromeState) -> some View {
        modifier(PadNavigationChromeHost(chrome: chrome))
    }

    func padTransparentNavigationChrome(suppressesTitle: Bool = false) -> some View {
        modifier(PadTransparentNavigationChrome(suppressesTitle: suppressesTitle))
    }

    func padListNavigationChrome(
        _ title: String, displayMode: NavigationBarItem.TitleDisplayMode = .large,
        hasNavigationControls: Bool = false
    ) -> some View {
        modifier(PadListNavigationChrome(
            title: title, displayMode: displayMode, hasNavigationControls: hasNavigationControls
        ))
    }

    func padPageTitle(_ title: String?) -> some View {
        modifier(PadPageTitleModifier(title: title))
    }
}

private struct PadNavigationChromeHost: ViewModifier {
    let chrome: PadNavigationChromeState
    @Environment(\.horizontalSizeClass) private var sizeClass

    func body(content: Content) -> some View {
        content
            .environment(chrome)
            .appOnChange(of: sizeClass, initial: true) { _, sizeClass in
                let isPadRegular = UIDevice.current.userInterfaceIdiom == .pad && sizeClass == .regular
                chrome.isPadRegular = isPadRegular
                if !isPadRegular {
                    if chrome.isSidebarShown { chrome.isSidebarShown = false }
                    if chrome.homeScrollOffset != 0 { chrome.homeScrollOffset = 0 }
                }
            }
    }
}

private struct PadListNavigationChrome: ViewModifier {
    let title: String
    let displayMode: NavigationBarItem.TitleDisplayMode
    let hasNavigationControls: Bool
    @Environment(PadNavigationChromeState.self) private var chrome: PadNavigationChromeState?
    @Environment(Router.self) private var router: Router?

    func body(content: Content) -> some View {
        WithPerceptionTracking {
            let isPadRegular = chrome?.isPadRegular == true
            let isSidebarMode = isPadRegular && chrome?.isSidebarShown == true
            let hasBackButton = router.map {
                !$0.currentPath.isEmpty || $0.canReturnFromSidebarTab($0.selectedTab)
            } ?? false
            let hidesNavigationBar = isSidebarMode && !hasNavigationControls && !hasBackButton
            content
                .navigationTitle(title)
                .navigationBarTitleDisplayMode(isPadRegular ? .inline : displayMode)
                .toolbar(hidesNavigationBar ? .hidden : .visible, for: .navigationBar)
                .padTransparentNavigationChrome(suppressesTitle: isPadRegular)
                .appHideScrollEdgeEffects(for: .top, isHidden: isSidebarMode)
        }
    }
}

struct PadSidebarPageHeading: View {
    let title: String
    @Environment(PadNavigationChromeState.self) private var chrome: PadNavigationChromeState?

    var body: some View {
        WithPerceptionTracking {
            if chrome?.isPadRegular == true, chrome?.isSidebarShown == true {
                Text(title)
                    .displayFont(.largeTitle)
                    .lineLimit(nil)
                    .fixedSize(horizontal: false, vertical: true)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .pageMargins()
                    .padding(.vertical, 8)
                    .accessibilityAddTraits(.isHeader)
                    .listRowInsets(EdgeInsets())
                    .listRowSeparator(.hidden)
                    .themedRow(plain: true)
            }
        }
    }
}

private struct PadTransparentNavigationChrome: ViewModifier {
    let suppressesTitle: Bool
    @Environment(PadNavigationChromeState.self) private var chrome: PadNavigationChromeState?

    func body(content: Content) -> some View {
        WithPerceptionTracking {
            let isPadRegular = chrome?.isPadRegular == true
            content
                .appSoftScrollEdgeEffect(for: .top, isEnabled: isPadRegular)
                .appHideNavigationBarBackground(isPadRegular)
                .appHideNavigationTitle(isPadRegular && suppressesTitle)
        }
    }
}
