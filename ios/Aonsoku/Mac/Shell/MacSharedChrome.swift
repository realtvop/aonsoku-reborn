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

extension EnvironmentValues {
    @Entry var macFullScreenToolbarHeight: CGFloat? = nil
    @Entry var macHasFilterField = false
}

enum MacToolbarLayout {
    static let height: CGFloat = 52
}

/// Places controls in the transparent band above the scrolling content.
struct MacToolbarBand<Items: View>: View {
    let alignment: Alignment
    @ViewBuilder let items: (GeometryProxy) -> Items

    @Environment(\.macFullScreenToolbarHeight) private var fullScreenHeight

    var body: some View {
        GeometryReader { geometry in
            items(geometry)
                .frame(maxWidth: .infinity, alignment: alignment)
                .frame(height: fullScreenHeight ?? MacToolbarLayout.height)
                .offset(y: -geometry.frame(in: .global).minY)
        }
        .ignoresSafeArea(.container, edges: .top)
    }
}

/// A page's part of the window toolbar. Pages draw their own titles, so a
/// spacer keeps their toolbar items at the trailing end. The page owns the
/// spacer because one on the split view becomes an empty button after reopening.
struct MacStackPage: ViewModifier {
    @Environment(\.macFullScreenToolbarHeight) private var fullScreenHeight

    func body(content: Content) -> some View {
        content
            .navigationBarBackButtonHidden(true)
            .toolbar {
                if fullScreenHeight == nil {
                    ToolbarItem(placement: .navigation) { Spacer() }
                }
            }
    }
}

/// A page's toolbar items, left out while Now Playing covers the page.
struct MacPageToolbar<Items: ToolbarContent, FullScreenItems: View>: ViewModifier {
    var reservesFilterWidth = true
    @ToolbarContentBuilder let items: () -> Items
    @ViewBuilder let fullScreenItems: () -> FullScreenItems

    @Environment(Router.self) private var router
    @Environment(\.macFullScreenToolbarHeight) private var fullScreenHeight
    @Environment(\.macHasFilterField) private var hasFilterField

    func body(content: Content) -> some View {
        WithPerceptionTracking {
            let isCovered = router.isNowPlayingPresented
            content
                .toolbar {
                    if !isCovered, fullScreenHeight == nil { items() }
                }
                .overlay(alignment: .topTrailing) {
                    if !isCovered, fullScreenHeight != nil {
                        MacToolbarBand(alignment: .trailing) { _ in
                            WithPerceptionTracking { fullScreenItems() }
                                .labelStyle(.iconOnly)
                                .appGlassButtonStyle()
                                .appButtonMenu()
                                .padding(.trailing, reservesFilterWidth && hasFilterField ? 224 : 12)
                        }
                    }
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
        content
            .environment(\.macHasFilterField, true)
            .modifier(MacPageToolbar(reservesFilterWidth: false) {
                // The field's glass stays apart from the page's buttons.
                if #available(macOS 26, *) {
                    ToolbarSpacer(.fixed, placement: .primaryAction)
                }
                ToolbarItem(placement: .primaryAction) {
                    MacFilterFieldContent(text: $text, prompt: prompt)
                }
            } fullScreenItems: {
                if #available(macOS 26, *) {
                    MacFilterFieldContent(text: $text, prompt: prompt)
                        .appGlass(in: .capsule)
                } else {
                    MacFilterFieldContent(text: $text, prompt: prompt)
                }
            })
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

    func padSidebarPageHeading(_ title: String, trailingItems: Int = 1, keepsTitle: Bool = false) -> some View {
        modifier(MacPageHeading(title: title, trailingItems: trailingItems))
    }

    func macInlinePageTitle(_ title: String, trailingItems: Int = 1, isVisible: Bool = true) -> some View {
        overlay(alignment: .topLeading) {
            MacInlinePageTitle(title: title, trailingItems: trailingItems)
                .opacity(isVisible ? 1 : 0)
                .accessibilityHidden(!isVisible)
        }
    }

    func padPageTitle(_ title: String?) -> some View { self }
}

/// Home's large heading scrolls below the toolbar. Other pages use its inline band.
private struct MacPageHeading: ViewModifier {
    let title: String
    let trailingItems: Int

    @Environment(Router.self) private var router
    @Environment(\.padPageDestination) private var destination
    @Environment(\.horizontalSizeClass) private var sizeClass
    @State private var scrollDistance: CGFloat = 0

    private static let headingHeight: CGFloat = 52

    func body(content: Content) -> some View {
        WithPerceptionTracking {
            if router.section == .home, destination == nil {
                content
                    .contentMargins(.top, Self.headingHeight, for: .scrollContent)
                    .appOnScrollGeometryChange(for: CGFloat.self) { geometry in
                        min(max(0, geometry.contentOffset.y + geometry.contentInsets.top), Self.headingHeight)
                    } action: { _, distance in
                        scrollDistance = distance
                    }
                    .overlay(alignment: .topLeading) {
                        if scrollDistance < Self.headingHeight {
                            largeHeading
                        }
                    }
            } else {
                content.macInlinePageTitle(title, trailingItems: trailingItems)
            }
        }
    }

    private var largeHeading: some View {
        Text(title)
            .displayFont(.largeTitle)
            .lineLimit(1)
            .padding(.horizontal, Layout.margin(sizeClass))
            .frame(maxWidth: .infinity, alignment: .leading)
            .frame(height: Self.headingHeight)
            .offset(y: -scrollDistance)
            .clipped()
            .accessibilityAddTraits(.isHeader)
            .allowsHitTesting(false)
    }
}

private struct MacInlinePageTitle: View {
    let title: String
    let trailingItems: Int

    @Environment(Router.self) private var router
    @Environment(\.padPageDestination) private var destination
    @Environment(\.horizontalSizeClass) private var sizeClass
    @Environment(\.macHasFilterField) private var hasFilterField

    var body: some View {
        WithPerceptionTracking {
            if !router.isNowPlayingPresented {
                MacToolbarBand(alignment: .leading) { geometry in
                    let controls = max(0, 132 - geometry.frame(in: .global).minX)
                    let back = destination == nil ? 0.0 : 45.0
                    let leading = max(Layout.margin(sizeClass), controls + back + 12)
                    let trailing = (hasFilterField ? 220.0 : 12.0) + CGFloat(trailingItems) * 48
                    Text(title)
                        .displayFont(.inline)
                        .lineLimit(1)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .padding(.leading, leading)
                        .padding(.trailing, trailing)
                        .accessibilityAddTraits(.isHeader)
                }
                .allowsHitTesting(false)
            }
        }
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
