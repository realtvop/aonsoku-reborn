import AonsokuKit
import Perception
import SwiftUI

// The Mac side of chrome that shared pages ask for and iOS draws with UIKit:
// the iPad's page headings, the artwork zoom and the pointer hover effects. A
// Mac window has a toolbar and hover of its own.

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

/// A page's part of the window's toolbar, around its items. Pages draw their
/// titles themselves: without one, the items would follow Back and Forward
/// instead of standing at the end. A spacer in the split view's toolbar turns
/// into an empty button once the window reopens.
struct MacStackPage: ViewModifier {
    func body(content: Content) -> some View {
        content
            .navigationBarBackButtonHidden(true)
            .toolbar {
                ToolbarItem(placement: .navigation) { Spacer() }
            }
    }
}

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

/// The field that narrows what a page lists, at the trailing end of the window's
/// toolbar as the iPad's is in its navigation bar.
struct MacFilterField: ViewModifier {
    @Binding var text: String
    let prompt: String

    func body(content: Content) -> some View {
        content.appPageToolbar {
            // The field's glass stays apart from the page's buttons.
            if #available(macOS 26, *) {
                ToolbarSpacer(.fixed, placement: .primaryAction)
            }
            ToolbarItem(placement: .primaryAction) {
                MacFilterFieldContent(text: $text, prompt: prompt)
            }
        }
    }
}

private struct MacFilterFieldContent: View {
    @Binding var text: String
    let prompt: String

    var body: some View {
        if #available(macOS 26, *) {
            // The toolbar draws the glass behind an item this tall.
            MacSearchField(text: $text, prompt: prompt)
                .frame(width: 200, height: 36)
        } else {
            MacSearchField(text: $text, prompt: prompt)
                .frame(width: 200, height: 28)
                .background(.quaternary.opacity(0.6), in: .capsule)
        }
    }
}

/// The inside of a search field: Esc or its button clear the text.
struct MacSearchField: View {
    @Binding var text: String
    let prompt: String

    @FocusState private var isFocused: Bool
    @Environment(Localizer.self) private var t

    var body: some View {
        WithPerceptionTracking {
            HStack(spacing: 6) {
                Image(systemName: "magnifyingglass")
                    .foregroundStyle(.secondary)
                    .accessibilityHidden(true)
                TextField(prompt, text: $text)
                    .textFieldStyle(.plain)
                    .focused($isFocused)
                    .autocorrectionDisabled()
                    .accessibilityLabel(prompt)
                    .onExitCommand { text = "" }
                if !text.isEmpty {
                    Button {
                        text = ""
                    } label: {
                        Image(systemName: "xmark.circle.fill")
                            .foregroundStyle(.secondary)
                            .contentShape(.circle)
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel(t("generic.clear"))
                    .help(t("generic.clear"))
                }
            }
            .padding(.horizontal, 10)
            .frame(maxHeight: .infinity)
            .contentShape(.rect)
            .onTapGesture { isFocused = true }
        }
    }
}

// MARK: - iPad navigation chrome

/// Always reports an iPad with its sidebar open, so pages draw their headings
/// themselves and the toolbar shows no titles.
@MainActor
@Perceptible
final class PadNavigationChromeState {
    static let homeScrollCollapseDistance: CGFloat = 80

    let isPadRegular = true
    let isSidebarShown = true
    var homeScrollOffset: CGFloat = 0
    var isTopBarMode: Bool { false }
    var hidesPageTitleBar: Bool { true }
}

/// What an iPad window shares with the hosts of its tabs. A Mac window's pages
/// have SwiftUI's own values.
@MainActor
@Perceptible
final class TabWindowState {
    var scenePhase: ScenePhase = .inactive
}

struct PadPageDestination {
    let tab: AppTab
    let route: AppRoute
}

extension EnvironmentValues {
    @Entry var padPageDestination: PadPageDestination?
}

extension View {
    /// Fades the page out under the toolbar's items. The window's toolbar never
    /// shows titles.
    func padTransparentNavigationChrome(suppressesTitle: Bool = false) -> some View {
        appSoftScrollEdgeEffect(for: .top)
    }

    /// The title names the window in the Window menu and Mission Control.
    func padListNavigationChrome(_ title: String, displayMode: AppTitleDisplayMode = .large) -> some View {
        navigationTitle(title)
            .appTitleDisplayMode(displayMode)
            .padTransparentNavigationChrome(suppressesTitle: true)
    }

    func padSidebarPageHeading(_ title: String) -> some View {
        modifier(MacPageHeading(title: title))
    }

    func padPageTitle(_ title: String?) -> some View { self }
}

/// A page's large title between the toolbar's items, where the iPad draws it
/// beside its sidebar. It scrolls away with the page.
private struct MacPageHeading: ViewModifier {
    let title: String

    @Environment(Router.self) private var router
    @Environment(\.horizontalSizeClass) private var sizeClass
    @Environment(\.themeContext) private var theme
    @State private var scrollDistance: CGFloat = 0

    /// The height of the window's unified toolbar.
    private static let toolbarHeight: CGFloat = 52
    /// Where the window buttons and the sidebar toggle end while the sidebar
    /// is hidden, and the width of Back and Forward after them.
    private static let windowControlsEnd: CGFloat = 132
    private static let historyWidth: CGFloat = 73
    /// A page's filter field and one button beside it.
    private static let trailingItemsWidth: CGFloat = 268

    func body(content: Content) -> some View {
        WithPerceptionTracking {
            let page = content
                .appOnScrollGeometryChange(for: CGFloat.self) { geometry in
                    min(max(0, geometry.contentOffset.y + geometry.contentInsets.top), 120)
                } action: { _, distance in
                    scrollDistance = distance
                }
                .overlay(alignment: .topLeading) { heading }
            if #available(macOS 26, *) {
                page
            } else {
                // The older toolbar's background would cover the heading.
                page.toolbarBackgroundVisibility(.hidden, for: .windowToolbar)
            }
        }
    }

    private var heading: some View {
        GeometryReader { geometry in
            WithPerceptionTracking {
                let frame = geometry.frame(in: .global)
                let height = Self.toolbarHeight
                ZStack(alignment: .topLeading) {
                    if scrollDistance > 0, !Self.fadesUnderToolbar {
                        let page = ThemeColor.page.color(in: theme.palette)
                        LinearGradient(colors: [page.opacity(0.85), page.opacity(0)], startPoint: .top, endPoint: .bottom)
                            .frame(height: height)
                            .accessibilityHidden(true)
                    }
                    if scrollDistance < height {
                        Text(title)
                            .displayFont(.largeTitle)
                            .lineLimit(2)
                            .minimumScaleFactor(0.5)
                            .multilineTextAlignment(.leading)
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .frame(height: height, alignment: .leading)
                            .padding(.leading, leading(columnLeading: frame.minX) - frame.minX)
                            .padding(.trailing, Self.trailingItemsWidth)
                            .offset(y: -scrollDistance)
                            .frame(height: height, alignment: .topLeading)
                            .clipped()
                            .accessibilityAddTraits(.isHeader)
                    }
                }
                .offset(y: -frame.minY)
            }
        }
        .allowsHitTesting(false)
    }

    /// On the page's margin, past the toolbar's leading items.
    private func leading(columnLeading: CGFloat) -> CGFloat {
        var itemsEnd = max(columnLeading, Self.windowControlsEnd)
        if router.canGoBack || router.canGoForward {
            itemsEnd += 7 + Self.historyWidth
        }
        return max(columnLeading + Layout.margin(sizeClass), itemsEnd + 12)
    }

    /// The system fades content out under the toolbar's items.
    private static var fadesUnderToolbar: Bool {
        if #available(macOS 26, *) { true } else { false }
    }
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
