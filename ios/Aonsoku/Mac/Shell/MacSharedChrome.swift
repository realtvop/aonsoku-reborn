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
    /// The page around the view, as its stack shows it.
    @Entry var macTopBar: MacTopBar?
}

enum MacToolbarLayout {
    /// The window's unified toolbar, in which the traffic lights center.
    static let height: CGFloat = 52
    /// Leading offset past the three traffic lights.
    static let windowControlsClearance: CGFloat = 92
}

/// What a stack's page shows in the window toolbar besides what it says itself.
struct MacTopBar {
    /// The page's title stays out of the toolbar, even scrolled: an album's
    /// name stays in its header.
    let hidesTitle: Bool
}

nonisolated struct MacTopBarTitle: Equatable, Sendable {
    var text = ""
    var isVisible = false
}

nonisolated private struct MacTopBarTitleKey: PreferenceKey {
    static let defaultValue = MacTopBarTitle()

    static func reduce(value: inout MacTopBarTitle, nextValue: () -> MacTopBarTitle) {
        let next = nextValue()
        if !next.text.isEmpty || next.isVisible {
            value = next
        }
    }
}

/// Returns from Now Playing, which covers the window. It is drawn as the
/// controls of that player, which is dark in every theme, in the toolbar's
/// strip past the traffic lights; the empty strip around it drags the window.
struct MacCloseNowPlayingBar: View {
    @Environment(Router.self) private var router
    @Environment(Localizer.self) private var t
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        WithPerceptionTracking {
            let isCovered = router.isNowPlayingPresented
            Group {
                if isCovered {
                    VStack(spacing: 0) {
                        let label = t("native.mac.player.hideNowPlaying")
                        Button {
                            router.isNowPlayingPresented = false
                        } label: {
                            Label(label, systemImage: "chevron.down")
                                .labelStyle(.iconOnly)
                                .frame(width: 17, height: 17)
                        }
                        .appGlassButtonStyle()
                        .appCircularButtonBorder()
                        .controlSize(Self.controlSize)
                        .tint(nil)
                        .help(label)
                        .environment(\.colorScheme, .dark)
                        .padding(.leading, MacToolbarLayout.windowControlsClearance)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .frame(height: MacToolbarLayout.height)
                        Spacer(minLength: 0)
                    }
                    .ignoresSafeArea(.container, edges: .top)
                    .transition(.opacity)
                }
            }
            .animation(.easeInOut(duration: reduceMotion ? 0.2 : PlayerMotion.presentation.duration), value: isCovered)
        }
    }

    /// As tall as a toolbar button.
    private static var controlSize: ControlSize {
        if #available(macOS 26, *) { .extraLarge } else { .large }
    }
}

/// A page of the main window's stacks, in the window toolbar that SwiftUI
/// bridges from the shell: the stack's own Back and the title the page
/// reports (`MacTopBarTitle`). While Now Playing covers the page, neither
/// shows over the player. The page on top reports whether it has scrolled
/// under the toolbar, for the toolbar's blur (`MacShellController`), which
/// it scrolls under as one even edge, not the fading soft one.
struct MacStackPage: ViewModifier {
    @Environment(Router.self) private var router
    @Environment(PadNavigationChromeState.self) private var chrome: PadNavigationChromeState?
    @Environment(\.macTopBar) private var topBar
    @Environment(\.padPageDestination) private var destination

    @State private var pageTitle = MacTopBarTitle()
    @State private var isScrolled = false

    func body(content: Content) -> some View {
        WithPerceptionTracking {
            let isCovered = router.isNowPlayingPresented
            let showsTitle = !isCovered && topBar?.hidesTitle != true && pageTitle.isVisible
            let path = router.sectionPaths[router.section, default: []]
            let isOnTop = destination.map { path.last == $0.route } ?? path.isEmpty
            content
                .onPreferenceChange(MacTopBarTitleKey.self) { title in
                    MainActor.assumeIsolated { pageTitle = title }
                }
                .navigationTitle(showsTitle ? pageTitle.text : "")
                .navigationBarBackButtonHidden(isCovered)
                .macHardTopScrollEdge()
                .onScrollGeometryChange(for: Bool.self) { geometry in
                    geometry.contentOffset.y + geometry.contentInsets.top > 0.5
                } action: { _, scrolled in
                    isScrolled = scrolled
                    if isOnTop { chrome?.isPageScrolled = scrolled }
                }
                .onChange(of: isOnTop, initial: true) { _, isOnTop in
                    if isOnTop { chrome?.isPageScrolled = isScrolled }
                }
        }
    }
}

private extension View {
    @ViewBuilder
    func macHardTopScrollEdge() -> some View {
        if #available(macOS 26, *) {
            scrollEdgeEffectStyle(.hard, for: .top)
        } else {
            self
        }
    }
}

/// A page's actions in the window toolbar, left out while Now Playing covers the page.
struct MacPageToolbar<Items: ToolbarContent>: ViewModifier {
    @ToolbarContentBuilder let items: () -> Items

    @Environment(Router.self) private var router

    func body(content: Content) -> some View {
        WithPerceptionTracking {
            let isCovered = router.isNowPlayingPresented
            content
                .toolbar {
                    if !isCovered { items() }
                }
        }
    }
}

/// The field that narrows what a page lists: the window toolbar's search
/// field. Find on the page puts the cursor in it. It leaves the toolbar
/// while Now Playing covers the page.
struct MacFilterField: ViewModifier {
    @Binding var text: String
    let prompt: String
    var onSubmit: (() -> Void)?

    @Environment(Router.self) private var router

    func body(content: Content) -> some View {
        WithPerceptionTracking {
            let isCovered = router.isNowPlayingPresented
            let focusRequests = router.filterFocusRequests
            content
                .background {
                    if !isCovered {
                        MacToolbarSearch(text: $text, prompt: prompt, onSubmit: onSubmit, focusRequests: focusRequests)
                    }
                }
        }
    }
}

/// Puts the search field in the toolbar from behind the page, so it can
/// leave without rebuilding the page.
private struct MacToolbarSearch: View {
    @Binding var text: String
    let prompt: String
    let onSubmit: (() -> Void)?
    let focusRequests: Int

    @FocusState private var isFocused: Bool

    var body: some View {
        Color.clear
            .searchable(text: $text, placement: .toolbar, prompt: Text(prompt))
            .searchFocused($isFocused)
            .autocorrectionDisabled()
            .onSubmit(of: .search) { onSubmit?() }
            .onChange(of: focusRequests) { isFocused = true }
    }
}

/// The inside of a search field: Esc or its button clear the text, and
/// Return runs `onSubmit`. A change of `focusRequests` puts the cursor in it.
struct MacSearchField: View {
    @Binding var text: String
    let prompt: String
    var onSubmit: (() -> Void)?
    var focusRequests = 0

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
                    .onSubmit { onSubmit?() }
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
            .onChange(of: focusRequests) { isFocused = true }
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
    /// The section's page on top has scrolled under the toolbar.
    var isPageScrolled = false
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
    /// Lets the page scroll visibly beneath the window's toolbar. A stack's
    /// page keeps the system's scroll edge under the toolbar.
    func padTransparentNavigationChrome(suppressesTitle: Bool = false) -> some View {
        modifier(MacTransparentChrome())
    }

    /// The page's title: a stack's page shows it in the window toolbar, after
    /// a title its own heading reports; elsewhere it names the window.
    func padListNavigationChrome(_ title: String, displayMode: AppTitleDisplayMode = .large) -> some View {
        modifier(MacListNavigationChrome(title: title, displayMode: displayMode))
    }

    func padSidebarPageHeading(_ title: String, trailingItems: Int = 1, keepsTitle: Bool = false) -> some View {
        modifier(MacPageHeading(title: title))
    }

    /// The title of a page whose header names it, shown in the toolbar once
    /// that scrolls under it.
    func macInlinePageTitle(_ title: String, isVisible: Bool) -> some View {
        preference(key: MacTopBarTitleKey.self, value: MacTopBarTitle(text: title, isVisible: isVisible))
    }

    func padPageTitle(_ title: String?) -> some View { self }
}

private struct MacListNavigationChrome: ViewModifier {
    let title: String
    let displayMode: AppTitleDisplayMode

    @Environment(\.macTopBar) private var topBar

    @ViewBuilder
    func body(content: Content) -> some View {
        if topBar == nil {
            content
                .navigationTitle(title)
                .appTitleDisplayMode(displayMode)
                .padTransparentNavigationChrome(suppressesTitle: true)
        } else {
            content.transformPreference(MacTopBarTitleKey.self) { value in
                if value.text.isEmpty {
                    value = MacTopBarTitle(text: title, isVisible: true)
                }
            }
        }
    }
}

/// Outside the stacks the top scroll edge stays hidden.
private struct MacTransparentChrome: ViewModifier {
    @Environment(\.macTopBar) private var topBar

    @ViewBuilder
    func body(content: Content) -> some View {
        if topBar == nil {
            content.appHideScrollEdgeEffects(for: .top)
        } else {
            content
        }
    }
}

/// Home's large heading scrolls inside `HomeView`; other pages show their title in the toolbar.
private struct MacPageHeading: ViewModifier {
    let title: String

    @Environment(Router.self) private var router
    @Environment(\.padPageDestination) private var destination

    func body(content: Content) -> some View {
        WithPerceptionTracking {
            // Home's title is never shown, which keeps the page's other
            // titles out of the toolbar too.
            let isHome = router.section == .home && destination == nil
            content.preference(key: MacTopBarTitleKey.self, value: MacTopBarTitle(text: title, isVisible: !isHome))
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
    func detailZoomSource(_ key: DetailZoomKey) -> some View { self }
    func detailZoomDestination(_ key: DetailZoomKey) -> some View { self }
}
