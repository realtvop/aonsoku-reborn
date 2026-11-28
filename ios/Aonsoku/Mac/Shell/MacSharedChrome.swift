import AonsokuKit
import Perception
import SwiftUI

// The Mac side of chrome that shared pages ask for and only an iPad draws: the
// regular-width sidebar chrome, the artwork zoom and the pointer hover effects.
// A Mac window has a sidebar, a toolbar and hover of its own.

// MARK: - Pointer

enum HoverEffect {
    case automatic
    case highlight
    case lift
}

extension ContentShapeKinds {
    static var hoverEffect: ContentShapeKinds { [] }
}

extension View {
    func hoverEffect(_ effect: HoverEffect = .automatic) -> some View { self }
}

// MARK: - iPad navigation chrome

/// Always reports a window without iPad chrome.
@MainActor
@Perceptible
final class PadNavigationChromeState {
    static let homeScrollCollapseDistance: CGFloat = 80

    var isPadRegular = false
    var isSidebarShown = false
    var homeScrollOffset: CGFloat = 0
    var isTopBarMode: Bool { false }
    var hidesPageTitleBar: Bool { false }
}

struct PadPageDestination {
    let tab: AppTab
    let route: AppRoute
}

extension EnvironmentValues {
    @Entry var padPageDestination: PadPageDestination?
}

extension View {
    func padTransparentNavigationChrome(suppressesTitle: Bool = false) -> some View { self }

    func padListNavigationChrome(_ title: String, displayMode: AppTitleDisplayMode = .large) -> some View {
        navigationTitle(title)
            .appTitleDisplayMode(displayMode)
    }

    func padSidebarPageHeading(_ title: String) -> some View { self }

    func padPageTitle(_ title: String?) -> some View { self }
}

// MARK: - Artwork zoom

enum DetailZoomKey: Hashable {
    case album(String)
    case playlist(String)
}

enum DetailZoom {
    static func noteLinkPush(_ route: AppRoute) {}
}

extension View {
    func detailZoomSource(_ key: DetailZoomKey, cornerRadius: CGFloat) -> some View { self }
    func detailZoomDestination(_ key: DetailZoomKey, cornerRadius: CGFloat) -> some View { self }
}
