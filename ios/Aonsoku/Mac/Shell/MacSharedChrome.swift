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
}

enum MacToolbarLayout {
    static let height: CGFloat = 52
    static let leadingMargin: CGFloat = 14
    static let trailingMargin: CGFloat = 14
    static let controlSpacing: CGFloat = 8
    static let filterWidth: CGFloat = 200
    /// Leading offset past the three traffic lights in either window mode.
    static let windowControlsClearance: CGFloat = 92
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

/// A page's part of the transparent top bar: optional Back button, left-aligned
/// inline title, and window drag surface spanning up to the trailing controls.
struct MacStackPage: ViewModifier {
    @Environment(Router.self) private var router
    @Environment(\.padPageDestination) private var destination
    @Environment(\.horizontalSizeClass) private var sizeClass

    @State private var topBarTitle = MacTopBarTitle()
    @State private var trailingWidth: CGFloat = 0

    func body(content: Content) -> some View {
        WithPerceptionTracking {
            let showsBack = destination != nil && router.canGoBack
            content
                .navigationBarBackButtonHidden(true)
                .appHideScrollEdgeEffects(for: .top)
                .onPreferenceChange(MacTopBarTitleKey.self) { topBarTitle = $0 }
                .onPreferenceChange(MacTopBarTrailingWidthKey.self) { trailingWidth = $0 }
                .overlay(alignment: .top) {
                    if !router.isNowPlayingPresented {
                        MacTopBarOverlay {
                            HStack(spacing: 10) {
                                if showsBack {
                                    MacBackButton()
                                        .macTopBarControlStyle()
                                }
                                if !topBarTitle.text.isEmpty {
                                    Text(topBarTitle.text)
                                        .displayFont(.inline)
                                        .lineLimit(1)
                                        .opacity(topBarTitle.isVisible ? 1 : 0)
                                        .animation(.easeInOut(duration: 0.2), value: topBarTitle.isVisible)
                                        .background { MacWindowDragStrip() }
                                        .accessibilityAddTraits(.isHeader)
                                        .accessibilityHidden(!topBarTitle.isVisible)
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
                }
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

/// The field that narrows what a page lists, at the trailing end of the transparent top bar.
struct MacFilterField: ViewModifier {
    @Binding var text: String
    let prompt: String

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
                                MacFilterFieldContent(text: $text, prompt: prompt)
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

    var body: some View {
        if #available(macOS 26, *) {
            MacSearchField(text: $text, prompt: prompt)
                .frame(width: MacToolbarLayout.filterWidth, height: 36)
                .appInteractiveGlass(in: .capsule)
        } else {
            MacSearchField(text: $text, prompt: prompt)
                .frame(width: MacToolbarLayout.filterWidth, height: 28)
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
    /// Lets the page scroll visibly beneath the window's toolbar.
    func padTransparentNavigationChrome(suppressesTitle: Bool = false) -> some View {
        appHideScrollEdgeEffects(for: .top)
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

    func macInlinePageTitle(_ title: String, isVisible: Bool = true) -> some View {
        preference(key: MacTopBarTitleKey.self, value: MacTopBarTitle(text: title, isVisible: isVisible))
    }

    func padPageTitle(_ title: String?) -> some View { self }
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
                content.macInlinePageTitle(title, isVisible: true)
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
