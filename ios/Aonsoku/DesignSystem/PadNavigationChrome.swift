import AonsokuKit
import Perception
import SwiftUI
import UIKit

@MainActor
@Perceptible
final class PadNavigationChromeState {
    var isPadRegular: Bool = false
    var isSidebarShown: Bool = false
    var windowStatusBarHeight: CGFloat = 0
    var isHomeChromeHidden: Bool = false
    private var pageTitles: [AppRoute: String] = [:]

    var isTopBarMode: Bool { isPadRegular && !isSidebarShown }
    var hidesPageTitleBar: Bool { isTopBarMode }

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

struct StatusBarBlurOverlay: View {
    let height: CGFloat

    var body: some View {
        if height > 0 {
            Rectangle()
                .fill(.ultraThinMaterial)
                .frame(height: height)
                .mask {
                    LinearGradient(
                        stops: [
                            .init(color: .black, location: 0),
                            .init(color: .black, location: max(height - 4, 0) / height),
                            .init(color: .clear, location: 1)
                        ],
                        startPoint: .top, endPoint: .bottom
                    )
                }
                // Align the fixed-height strip to the top of the expanded overlay.
                .frame(maxHeight: .infinity, alignment: .top)
                .ignoresSafeArea(edges: .top)
                .allowsHitTesting(false)
                .accessibilityHidden(true)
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

    func padListNavigationChrome(displayMode: NavigationBarItem.TitleDisplayMode = .large) -> some View {
        modifier(PadListNavigationChrome(displayMode: displayMode))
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
                chrome.isPadRegular = UIDevice.current.userInterfaceIdiom == .pad && sizeClass == .regular
            }
            .onGeometryChange(for: CGFloat.self, of: { $0.safeAreaInsets.top }) {
                chrome.windowStatusBarHeight = $0
            }
            .overlay(alignment: .top) {
                WithPerceptionTracking {
                    if chrome.isPadRegular && chrome.windowStatusBarHeight > 0 {
                        StatusBarBlurOverlay(height: chrome.windowStatusBarHeight)
                    }
                }
            }
    }
}

private struct PadListNavigationChrome: ViewModifier {
    let displayMode: NavigationBarItem.TitleDisplayMode
    @Environment(PadNavigationChromeState.self) private var chrome: PadNavigationChromeState?

    func body(content: Content) -> some View {
        WithPerceptionTracking {
            let hidesTitle = chrome?.hidesPageTitleBar == true
            content
                .navigationBarTitleDisplayMode(hidesTitle ? .inline : displayMode)
                .padTransparentNavigationChrome(suppressesTitle: hidesTitle)
        }
    }
}

private struct PadTransparentNavigationChrome: ViewModifier {
    let suppressesTitle: Bool
    @Environment(PadNavigationChromeState.self) private var chrome: PadNavigationChromeState?

    func body(content: Content) -> some View {
        WithPerceptionTracking {
            if chrome?.isPadRegular == true {
                content
                    .appHideScrollEdgeEffects(for: .top)
                    .appHideNavigationBarBackground()
                    .appHideNavigationTitle(suppressesTitle)
            } else {
                content
            }
        }
    }
}
