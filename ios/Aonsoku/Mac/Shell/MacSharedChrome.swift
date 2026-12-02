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

    var body: some View {
        if #available(macOS 26, *) {
            MacSearchField(text: $text, prompt: prompt)
                .frame(width: 200, height: 28)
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
        modifier(MacPageHeading(title: title, keepsTitle: keepsTitle))
    }

    func padPageTitle(_ title: String?) -> some View { self }
}

/// The page heading occupies its own space below the window toolbar.
private struct MacPageHeading: ViewModifier {
    let title: String
    let keepsTitle: Bool

    @Environment(\.horizontalSizeClass) private var sizeClass
    @Environment(\.themeContext) private var theme
    @Environment(\.pageSubtitle) private var pageSubtitle
    @State private var scrollDistance: CGFloat = 0

    private static let height: CGFloat = 52

    func body(content: Content) -> some View {
        content
            .appOnScrollGeometryChange(for: CGFloat.self) { geometry in
                min(max(0, geometry.contentOffset.y + geometry.contentInsets.top), Self.height)
            } action: { _, distance in
                scrollDistance = distance
            }
            .safeAreaInset(edge: .top, spacing: 0) { heading }
    }

    private var heading: some View {
        ZStack(alignment: .leading) {
            if scrollDistance < Self.height {
                HStack(alignment: .firstTextBaseline, spacing: 10) {
                    Text(title)
                        .displayFont(.largeTitle)
                        .lineLimit(2)
                        .minimumScaleFactor(0.5)
                    if !pageSubtitle.isEmpty {
                        Text(pageSubtitle)
                            .font(.title3)
                            .themeForeground(.mutedForeground)
                            .lineLimit(1)
                            .fixedSize()
                    }
                }
                .offset(y: -scrollDistance)
            } else if keepsTitle {
                Text(title)
                    .displayFont(.inline)
                    .lineLimit(1)
            }
        }
        .accessibilityAddTraits(.isHeader)
        .padding(.horizontal, Layout.margin(sizeClass))
        .frame(maxWidth: .infinity, alignment: .leading)
        .frame(height: Self.height)
        .clipped()
        .background(ThemeColor.page.color(in: theme.palette))
        .allowsHitTesting(false)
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
