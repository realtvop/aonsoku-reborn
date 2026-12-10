import AonsokuKit
import AppKit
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

// MARK: - Top bar

extension EnvironmentValues {
    @Entry var macTopBarTrailingInset: CGFloat = MacToolbarLayout.trailingMargin
    /// The page around the view, as its stack shows it.
    @Entry var macTopBar: MacTopBar?
}

enum MacToolbarLayout {
    /// The transparent strip above both columns, as tall as the toolbar.
    static let height: CGFloat = 52
    static let leadingMargin: CGFloat = 14
    static let trailingMargin: CGFloat = 14
    static let controlSpacing: CGFloat = 8
    static let filterWidth: CGFloat = 200
    /// Leading offset past the three traffic lights in either window mode.
    static let windowControlsClearance: CGFloat = 92
}

/// What a stack's page shows in its top bar besides what it says itself.
struct MacTopBar {
    /// Back shows over a page past the section's first.
    let showsBack: Bool
    /// The page's title stays out of the bar, even scrolled: an album's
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

nonisolated private struct MacTopBarTrailingWidthKey: PreferenceKey {
    static let defaultValue: CGFloat = 0

    static func reduce(value: inout CGFloat, nextValue: () -> CGFloat) {
        value = max(value, nextValue())
    }
}

/// Hosts controls in the transparent top safe area across windowed and full-screen modes.
struct MacTopBarOverlay<Content: View>: View {
    @ViewBuilder let content: () -> Content

    var body: some View {
        VStack(spacing: 0) {
            content()
                .frame(maxWidth: .infinity)
                .frame(height: MacToolbarLayout.height)
            Spacer(minLength: 0)
        }
        .ignoresSafeArea(.container, edges: .top)
    }
}

/// Empty space in the transparent top safe area moves and zooms the window.
struct MacWindowDragStrip: View {
    var body: some View {
        Color.clear
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .contentShape(.rect)
            .gesture(WindowDragGesture())
            .simultaneousGesture(
                TapGesture(count: 2).onEnded {
                    NSApp.keyWindow?.performZoom(nil)
                }
            )
    }
}

extension View {
    /// The round glass buttons and menus of the top bar.
    @ViewBuilder
    func macTopBarControlStyle() -> some View {
        if #available(macOS 26, *) {
            labelStyle(.iconOnly)
                .buttonStyle(MacTopBarButtonStyle(controlSize: .extraLarge))
                .menuStyle(MacTopBarMenuStyle())
                .controlSize(.extraLarge)
                .tint(nil)
        } else {
            labelStyle(.iconOnly)
                .buttonStyle(MacTopBarButtonStyle(controlSize: .large))
                .appButtonMenu()
                .controlSize(.large)
                .tint(nil)
        }
    }
}

/// A round glass button, as tall as the window toolbar's.
private struct MacTopBarButtonStyle: PrimitiveButtonStyle {
    let controlSize: ControlSize

    func makeBody(configuration: Configuration) -> some View {
        Button(role: configuration.role, action: configuration.trigger) {
            configuration.label
                .labelStyle(.iconOnly)
                .frame(width: 17, height: 17)
        }
        .appGlassButtonStyle()
        .appCircularButtonBorder()
        .controlSize(controlSize)
    }
}

@available(macOS 26, *)
private struct MacTopBarMenuStyle: MenuStyle {
    func makeBody(configuration: Configuration) -> some View {
        Menu(configuration)
            .menuStyle(.borderlessButton)
            .menuIndicator(.hidden)
            .labelStyle(.iconOnly)
            .frame(width: 36, height: 36)
            .contentShape(.circle)
            .appInteractiveGlass(in: .circle)
    }
}

/// Page actions that share one glass capsule, as the items of one
/// `ToolbarItemGroup` do in an iOS navigation bar.
struct MacTopBarGroup<Content: View>: View {
    @ViewBuilder let content: () -> Content

    var body: some View {
        HStack(spacing: 0) {
            content()
        }
        .buttonStyle(MacTopBarGroupButtonStyle(side: Self.height))
        .frame(height: Self.height)
        .padding(.horizontal, 2)
        .appInteractiveGlass(in: .capsule)
    }

    /// As tall as a round top-bar button.
    private static var height: CGFloat {
        if #available(macOS 26, *) { 36 } else { 28 }
    }
}

/// A borderless icon in a group's capsule, which draws the glass.
private struct MacTopBarGroupButtonStyle: PrimitiveButtonStyle {
    let side: CGFloat

    func makeBody(configuration: Configuration) -> some View {
        Button(role: configuration.role, action: configuration.trigger) {
            configuration.label
                .labelStyle(.iconOnly)
                .frame(width: side, height: side)
                .contentShape(.rect)
        }
        .buttonStyle(.borderless)
    }
}

/// Returns to the previous page in the selected section.
private struct MacBackButton: View {
    @Environment(Router.self) private var router
    @Environment(Localizer.self) private var t

    var body: some View {
        WithPerceptionTracking {
            let label = t("navigation.back")
            Button {
                router.goBack()
            } label: {
                Label(label, systemImage: "chevron.backward")
            }
            .help(label)
        }
    }
}

/// Returns from Now Playing, which covers the window. It is drawn as the
/// controls of that player, which is dark in every theme.
struct MacCloseNowPlayingBar: View {
    @Environment(Router.self) private var router
    @Environment(Localizer.self) private var t
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        WithPerceptionTracking {
            let isCovered = router.isNowPlayingPresented
            Group {
                if isCovered {
                    MacTopBarOverlay {
                        HStack(spacing: 0) {
                            let label = t("native.mac.player.hideNowPlaying")
                            Button {
                                router.isNowPlayingPresented = false
                            } label: {
                                Label(label, systemImage: "chevron.down")
                            }
                            .help(label)
                            .environment(\.colorScheme, .dark)
                            .macTopBarControlStyle()
                            .padding(.leading, MacToolbarLayout.windowControlsClearance)
                            MacWindowDragStrip()
                        }
                    }
                    .transition(.opacity)
                }
            }
            .animation(.easeInOut(duration: reduceMotion ? 0.2 : PlayerMotion.presentation.duration), value: isCovered)
        }
    }
}

/// A page of the main window's stacks: Back, the page's inline title and
/// the window's drag surface up to the page's actions, in the transparent
/// strip above the page. From macOS 26 the strip is a bar of the page's
/// own, so while the bar shows the title, what scrolls under it blurs in
/// the system's soft scroll edge.
struct MacStackPage: ViewModifier {
    @Environment(Router.self) private var router
    @Environment(\.macTopBar) private var topBar
    @Environment(\.horizontalSizeClass) private var sizeClass

    @State private var pageTitle = MacTopBarTitle()
    @State private var trailingWidth: CGFloat = 0

    func body(content: Content) -> some View {
        WithPerceptionTracking {
            let isCovered = router.isNowPlayingPresented
            let title = topBar?.hidesTitle == true ? MacTopBarTitle() : pageTitle
            content
                .navigationBarBackButtonHidden(true)
                .onPreferenceChange(MacTopBarTitleKey.self) { title in
                    MainActor.assumeIsolated { pageTitle = title }
                }
                .onPreferenceChange(MacTopBarTrailingWidthKey.self) { width in
                    MainActor.assumeIsolated { trailingWidth = width }
                }
                .macPageTopBar(isTitled: !isCovered && title.isVisible && !title.text.isEmpty) {
                    if !isCovered {
                        bar(title: title)
                    }
                }
        }
    }

    private func bar(title: MacTopBarTitle) -> some View {
        let showsBack = topBar?.showsBack ?? false
        return HStack(spacing: 10) {
            if showsBack {
                MacBackButton()
                    .macTopBarControlStyle()
            }
            if !title.text.isEmpty {
                Text(title.text)
                    .displayFont(.inline)
                    .lineLimit(1)
                    .opacity(title.isVisible ? 1 : 0)
                    .animation(.easeInOut(duration: 0.2), value: title.isVisible)
                    .background { MacWindowDragStrip() }
                    .accessibilityAddTraits(.isHeader)
                    .accessibilityHidden(!title.isVisible)
            }
            MacWindowDragStrip()
        }
        .padding(.leading, showsBack ? MacToolbarLayout.leadingMargin : Layout.margin(sizeClass))
        .padding(
            .trailing,
            trailingWidth > 0
                ? trailingWidth + MacToolbarLayout.controlSpacing
                : MacToolbarLayout.trailingMargin
        )
    }
}

private extension View {
    /// The page's part of the strip. From macOS 26 it is a bar in place of
    /// the window's top safe area, which it replaces at the same height, so
    /// the page starts where it did: the system draws its scroll edge only
    /// under a bar's content. Before, it lies over the page.
    @ViewBuilder
    func macPageTopBar<Bar: View>(isTitled: Bool, @ViewBuilder bar: @escaping () -> Bar) -> some View {
        if #available(macOS 26, *) {
            safeAreaBar(edge: .top, spacing: 0) {
                bar()
                    .frame(maxWidth: .infinity)
                    .frame(height: MacToolbarLayout.height)
            }
            .ignoresSafeArea(.container, edges: .top)
            .scrollEdgeEffectHidden(!isTitled, for: .top)
            .scrollEdgeEffectStyle(isTitled ? .soft : nil, for: .top)
        } else {
            overlay(alignment: .top) { MacTopBarOverlay(content: bar) }
        }
    }
}

/// A page's actions in the transparent top bar, left out while Now Playing covers the page.
struct MacPageToolbar<Items: View>: ViewModifier {
    @ViewBuilder let items: () -> Items

    @Environment(Router.self) private var router
    @Environment(\.macTopBarTrailingInset) private var trailingInset

    @State private var actionsWidth: CGFloat = 0

    func body(content: Content) -> some View {
        WithPerceptionTracking {
            let isCovered = router.isNowPlayingPresented
            content
                .transformPreference(MacTopBarTrailingWidthKey.self) { value in
                    guard !isCovered, actionsWidth > 0 else { return }
                    value = max(value, trailingInset + actionsWidth)
                }
                .overlay(alignment: .top) {
                    if !isCovered {
                        MacTopBarOverlay {
                            HStack(spacing: 0) {
                                Spacer(minLength: 0)
                                WithPerceptionTracking { items() }
                                    .macTopBarControlStyle()
                                    .onGeometryChange(for: CGFloat.self, of: \.size.width) { width in
                                        if abs(actionsWidth - width) > 0.5 {
                                            actionsWidth = width
                                        }
                                    }
                            }
                            .padding(.trailing, trailingInset)
                        }
                    }
                }
        }
    }
}

/// The field that narrows what a page lists, at the trailing end of the
/// transparent top bar. Find on the page puts the cursor in it.
struct MacFilterField: ViewModifier {
    @Binding var text: String
    let prompt: String
    var onSubmit: (() -> Void)?

    @Environment(Router.self) private var router

    func body(content: Content) -> some View {
        WithPerceptionTracking {
            let isCovered = router.isNowPlayingPresented
            let occupiedWidth = MacToolbarLayout.trailingMargin + MacToolbarLayout.filterWidth
            content
                .environment(\.macTopBarTrailingInset, occupiedWidth + MacToolbarLayout.controlSpacing)
                .transformPreference(MacTopBarTrailingWidthKey.self) { value in
                    guard !isCovered else { return }
                    value = max(value, occupiedWidth)
                }
                .overlay(alignment: .top) {
                    if !isCovered {
                        MacTopBarOverlay {
                            HStack(spacing: 0) {
                                Spacer(minLength: 0)
                                MacFilterFieldContent(
                                    text: $text, prompt: prompt, onSubmit: onSubmit,
                                    focusRequests: router.filterFocusRequests
                                )
                            }
                            .padding(.trailing, MacToolbarLayout.trailingMargin)
                        }
                    }
                }
        }
    }
}

private struct MacFilterFieldContent: View {
    @Binding var text: String
    let prompt: String
    let onSubmit: (() -> Void)?
    let focusRequests: Int

    var body: some View {
        if #available(macOS 26, *) {
            MacSearchField(text: $text, prompt: prompt, onSubmit: onSubmit, focusRequests: focusRequests)
                .frame(width: MacToolbarLayout.filterWidth, height: 36)
                .appInteractiveGlass(in: .capsule)
        } else {
            MacSearchField(text: $text, prompt: prompt, onSubmit: onSubmit, focusRequests: focusRequests)
                .frame(width: MacToolbarLayout.filterWidth, height: 28)
                .background(.quaternary.opacity(0.6), in: .capsule)
        }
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
    /// page leaves its top edge to `MacStackPage`.
    func padTransparentNavigationChrome(suppressesTitle: Bool = false) -> some View {
        modifier(MacTransparentChrome())
    }

    /// The title names the window in the Window menu and Mission Control.
    func padListNavigationChrome(_ title: String, displayMode: AppTitleDisplayMode = .large) -> some View {
        navigationTitle(title)
            .appTitleDisplayMode(displayMode)
            .padTransparentNavigationChrome(suppressesTitle: true)
    }

    func padSidebarPageHeading(_ title: String, trailingItems: Int = 1, keepsTitle: Bool = false) -> some View {
        modifier(MacPageHeading(title: title))
    }

    /// The title of a page whose header names it, shown once that scrolls
    /// under the top bar.
    func macInlinePageTitle(_ title: String, isVisible: Bool) -> some View {
        preference(key: MacTopBarTitleKey.self, value: MacTopBarTitle(text: title, isVisible: isVisible))
    }

    func padPageTitle(_ title: String?) -> some View { self }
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

/// Home's large heading scrolls inside `HomeView`; other pages use the inline top bar title.
private struct MacPageHeading: ViewModifier {
    let title: String

    @Environment(Router.self) private var router
    @Environment(\.padPageDestination) private var destination

    func body(content: Content) -> some View {
        WithPerceptionTracking {
            if router.section == .home, destination == nil {
                content
            } else {
                content.preference(key: MacTopBarTitleKey.self, value: MacTopBarTitle(text: title, isVisible: true))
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
    func detailZoomSource(_ key: DetailZoomKey) -> some View { self }
    func detailZoomDestination(_ key: DetailZoomKey) -> some View { self }
}
