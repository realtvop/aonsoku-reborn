import AonsokuKit
import Perception
import SwiftUI

// Mac counterparts for the iPad chrome used by shared pages.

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
    /// Shared controls use iPad pointer effects on iOS only.
    func hoverEffect(_ effect: HoverEffect = .automatic) -> some View { self }
}

// MARK: - Window toolbar

/// A page's part of the window toolbar. Pages draw their own titles, so a
/// spacer keeps their toolbar items at the trailing end. The page owns the
/// spacer because one on the split view becomes an empty button after reopening.
struct MacStackPage: ViewModifier {
    func body(content: Content) -> some View {
        content
            .navigationBarBackButtonHidden(true)
            .appPageToolbar {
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
    @Environment(\.macWindowIsFullScreen) private var isWindowFullScreen

    var body: some View {
        if #available(macOS 26, *) {
            MacSearchField(text: $text, prompt: prompt)
                .frame(width: 200, height: isWindowFullScreen ? 28 : 36)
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
    /// Fades the page out under the toolbar's items. The window's toolbar has no
    /// title of its own; a detail page shows its name there once it scrolls.
    func padTransparentNavigationChrome(suppressesTitle: Bool = false) -> some View {
        appSoftScrollEdgeEffect(for: .top)
    }

    /// The title names the window in the Window menu and Mission Control.
    func padListNavigationChrome(_ title: String, displayMode: AppTitleDisplayMode = .large) -> some View {
        navigationTitle(title)
            .appTitleDisplayMode(displayMode)
            .padTransparentNavigationChrome(suppressesTitle: true)
    }

    func padSidebarPageHeading(
        _ title: String, trailingItems: Int = 1, keepsTitle: Bool = false,
        alignsWithSidebarButtons: Bool = false
    ) -> some View {
        modifier(MacPageHeading(title: title, trailingItems: trailingItems, keepsTitle: keepsTitle))
    }

    func padPageTitle(_ title: String?) -> some View { self }
}

/// A page's large title between the toolbar's items, where the iPad draws it
/// beside its sidebar. It scrolls away with the page, or stays as a small title
/// on a page that keeps it.
private struct MacPageHeading: ViewModifier {
    let title: String
    let trailingItems: Int
    let keepsTitle: Bool

    @Environment(\.macWindowIsFullScreen) private var isWindowFullScreen
    @Environment(\.horizontalSizeClass) private var sizeClass
    @Environment(\.themeContext) private var theme
    @Environment(\.pageSubtitle) private var pageSubtitle
    @State private var scrollDistance: CGFloat = 0

    /// The height of the window's unified toolbar.
    private static let toolbarHeight: CGFloat = 52
    /// Leading clearance while the split view lays out the detail column.
    private static let windowControlsEnd: CGFloat = 132
    private static let backButtonWidth: CGFloat = 38
    /// A page's filter field, and each button beside it.
    private static let filterFieldWidth: CGFloat = 220
    private static let trailingItemWidth: CGFloat = 48

    func body(content: Content) -> some View {
        WithPerceptionTracking {
            let page = content
                .appOnScrollGeometryChange(for: CGFloat.self) { geometry in
                    min(max(0, geometry.contentOffset.y + geometry.contentInsets.top), 120)
                } action: { _, distance in
                    scrollDistance = distance
                }
            if isWindowFullScreen {
                // The detached toolbar is revealed over the window by macOS.
                page.safeAreaInset(edge: .top, spacing: 0) {
                    heading
                        .frame(height: Self.toolbarHeight)
                        .background(ThemeColor.page.color(in: theme.palette))
                }
            } else if #available(macOS 26, *) {
                page.overlay(alignment: .topLeading) { heading }
            } else {
                page.overlay(alignment: .topLeading) { heading }
                    .toolbarBackgroundVisibility(.hidden, for: .windowToolbar)
            }
        }
    }

    private var heading: some View {
        GeometryReader { geometry in
            WithPerceptionTracking {
                let frame = geometry.frame(in: .global)
                let height = Self.toolbarHeight
                ZStack(alignment: .topLeading) {
                    // The system's edge effect leaves a kept title on bare
                    // artwork, so it gets the fade on macOS 26 too.
                    if !isWindowFullScreen, scrollDistance > 0, keepsTitle || !Self.fadesUnderToolbar {
                        let page = ThemeColor.page.color(in: theme.palette)
                        LinearGradient(
                            stops: [
                                Gradient.Stop(color: page.opacity(0.95), location: 0),
                                Gradient.Stop(color: page.opacity(0.85), location: 0.6),
                                Gradient.Stop(color: page.opacity(0), location: 1),
                            ],
                            startPoint: .top,
                            endPoint: .bottom
                        )
                        .frame(height: height)
                        .opacity(min(1, scrollDistance / height))
                        .accessibilityHidden(true)
                    }
                    let margin = Layout.margin(sizeClass)
                    let leadingPadding = isWindowFullScreen ? margin : leading(columnLeading: frame.minX) - frame.minX
                    let toolbarItemsWidth = Self.filterFieldWidth + CGFloat(trailingItems) * Self.trailingItemWidth
                    let trailingPadding = isWindowFullScreen ? margin : toolbarItemsWidth
                    if scrollDistance < height {
                        HStack(alignment: .firstTextBaseline, spacing: 10) {
                            Text(title)
                                .displayFont(.largeTitle)
                                .lineLimit(2)
                                .minimumScaleFactor(0.5)
                                .multilineTextAlignment(.leading)
                            if !pageSubtitle.isEmpty {
                                Text(pageSubtitle)
                                    .font(.title3)
                                    .themeForeground(.mutedForeground)
                                    .lineLimit(1)
                                    .fixedSize()
                            }
                        }
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .frame(height: height, alignment: .leading)
                        .padding(.leading, leadingPadding)
                        .padding(.trailing, trailingPadding)
                        .offset(y: -scrollDistance)
                        .frame(height: height, alignment: .topLeading)
                        .clipped()
                        .accessibilityAddTraits(.isHeader)
                    } else if keepsTitle {
                        Text(title)
                            .displayFont(.inline)
                            .lineLimit(1)
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .frame(height: height)
                            .padding(.leading, leadingPadding)
                            .padding(.trailing, trailingPadding)
                            .accessibilityAddTraits(.isHeader)
                    }
                }
                .offset(y: isWindowFullScreen ? 0 : -frame.minY)
            }
        }
        .allowsHitTesting(false)
    }

    /// On the page's margin, past the toolbar's leading items.
    private func leading(columnLeading: CGFloat) -> CGFloat {
        let itemsEnd = max(columnLeading, Self.windowControlsEnd) + 7 + Self.backButtonWidth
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
