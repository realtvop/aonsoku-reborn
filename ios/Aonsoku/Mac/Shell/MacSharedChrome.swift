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
    static var contextMenuPreview: ContentShapeKinds { [] }
}

extension View {
    /// The iPad pointer's highlight, as a fill behind the control.
    @ViewBuilder
    func hoverEffect(_ effect: HoverEffect = .automatic) -> some View {
        switch effect {
        case .highlight: modifier(HoverHighlight())
        case .automatic, .lift: self
        }
    }
}

/// A circle behind a roughly square control, else a rounded rectangle.
private struct HoverHighlight: ViewModifier {
    @State private var isHovered = false
    @Environment(\.isEnabled) private var isEnabled

    func body(content: Content) -> some View {
        content
            .background {
                HoverHighlightShape()
                    .fill(.primary.opacity(isHovered && isEnabled ? 0.1 : 0))
                    .allowsHitTesting(false)
            }
            .onHover { isHovered = $0 }
            .animation(.easeOut(duration: 0.12), value: isHovered)
    }
}

nonisolated private struct HoverHighlightShape: Shape {
    func path(in rect: CGRect) -> Path {
        let side = min(rect.width, rect.height)
        guard max(rect.width, rect.height) <= side * 1.3 else {
            return RoundedRectangle(cornerRadius: min(8, side / 2), style: .continuous).path(in: rect)
        }
        return Path(ellipseIn: CGRect(
            x: rect.midX - side / 2, y: rect.midY - side / 2, width: side, height: side
        ))
    }
}

// MARK: - Window toolbar

/// A page's toolbar items, left out while Now Playing covers the page.
struct MacPageToolbar<Items: ToolbarContent>: ViewModifier {
    @ToolbarContentBuilder let items: () -> Items

    @Environment(Router.self) private var router

    func body(content: Content) -> some View {
        WithPerceptionTracking {
            let isCovered = router.isNowPlayingPresented
            content.toolbar {
                if !isCovered { items() }
            }
        }
    }
}

struct MacToolbarColorScheme: ViewModifier {
    let scheme: ColorScheme?

    @Environment(Router.self) private var router

    func body(content: Content) -> some View {
        WithPerceptionTracking {
            content.toolbarColorScheme(router.isNowPlayingPresented ? .dark : scheme, for: .windowToolbar)
        }
    }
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
