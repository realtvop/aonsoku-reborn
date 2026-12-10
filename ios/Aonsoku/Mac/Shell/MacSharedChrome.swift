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

enum MacToolbarLayout {
    /// The transparent strip above both columns, as tall as the toolbar.
    static let height: CGFloat = 52
    static let filterWidth: CGFloat = 200
}

nonisolated struct MacTopBarTitle: Equatable, Sendable {
    var text = ""
    var isVisible = false
    /// Shown once the page's own title scrolls under the toolbar.
    var revealsOnScroll = false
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

/// What a hosted page puts in the window's toolbar: its inline title, its
/// actions and the field that narrows what it lists. The page publishes
/// them (`appStackPage()`, `appPageToolbar`, `appFilterField`) and the
/// toolbar shows those of the page on top (`MacShellToolbar`).
@MainActor
@Perceptible
final class MacTopBar {
    /// Back shows over a page past the section's first, with its title.
    let showsBack: Bool
    /// The page's title stays out of the toolbar, even scrolled.
    let hidesTitle: Bool
    var title = MacTopBarTitle()
    private(set) var actions: [MacTopBarActions] = []
    private(set) var filter: MacTopBarFilter?
    /// Each publisher's filter, the latest last. When a page rebuilds its
    /// content, the old publisher may still publish, and goes after the new
    /// one has: the field stays the newest one's.
    @PerceptionIgnored private var filters: [(owner: UUID, filter: MacTopBarFilter)] = []

    init(showsBack: Bool = false, hidesTitle: Bool = false) {
        self.showsBack = showsBack
        self.hidesTitle = hidesTitle
    }

    func setFilter(_ filter: MacTopBarFilter, owner: UUID) {
        if let index = filters.firstIndex(where: { $0.owner == owner }) {
            filters[index].filter = filter
        } else {
            filters.append((owner, filter))
        }
        self.filter = filters.last?.filter
    }

    func removeFilter(owner: UUID) {
        filters.removeAll { $0.owner == owner }
        filter = filters.last?.filter
    }

    func setActions(_ view: AnyView, for id: UUID, owner: UUID) {
        if let index = actions.firstIndex(where: { $0.id == id }) {
            actions[index].view = view
            actions[index].owner = owner
        } else {
            actions.append(MacTopBarActions(id: id, owner: owner, view: view))
        }
    }

    func removeActions(for id: UUID, owner: UUID) {
        actions.removeAll { $0.id == id && $0.owner == owner }
    }
}

/// One `appPageToolbar`'s items, built in the page, which keeps them up to
/// date as it updates, and drawn in the toolbar.
struct MacTopBarActions: Identifiable {
    let id: UUID
    /// The publisher that put them up (`MacTopBar.setActions`).
    var owner: UUID
    var view: AnyView
}

struct MacTopBarFilter {
    var text: Binding<String>
    var prompt: String
    /// What Return does, for a field that searches on it.
    var onSubmit: (() -> Void)?
}

extension EnvironmentValues {
    /// The top bar of the page around the view.
    @Entry var macTopBar: MacTopBar?
}

extension View {
    /// The round glass buttons and menus of the toolbar's page actions.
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

/// A page of the main window's stacks: it hands its inline title to the
/// toolbar, which also has Back.
struct MacStackPage: ViewModifier {
    @Environment(\.macTopBar) private var topBar

    func body(content: Content) -> some View {
        content
            .appHideScrollEdgeEffects(for: .top)
            .onPreferenceChange(MacTopBarTitleKey.self) { title in
                MainActor.assumeIsolated {
                    guard let topBar, topBar.title != title else { return }
                    topBar.title = title
                }
            }
    }
}

/// A page's actions, in the toolbar while the page is on top. The toolbar
/// leaves them out while Now Playing covers the page.
struct MacPageToolbar<Items: View>: ViewModifier {
    @ViewBuilder let items: () -> Items

    @Environment(\.macTopBar) private var topBar
    @State private var id = UUID()

    func body(content: Content) -> some View {
        // Built here, so a change to what they show rebuilds them.
        content.background {
            MacTopBarPublisher(topBar: topBar) { [id] topBar, owner in
                topBar.setActions(AnyView(items().macTopBarControlStyle()), for: id, owner: owner)
            } remove: { [id] topBar, owner in
                topBar.removeActions(for: id, owner: owner)
            }
        }
    }
}

/// The field that narrows what a page lists, at the trailing end of the
/// toolbar.
struct MacFilterField: ViewModifier {
    @Binding var text: String
    let prompt: String
    var onSubmit: (() -> Void)?

    @Environment(\.macTopBar) private var topBar

    func body(content: Content) -> some View {
        let filter = MacTopBarFilter(text: $text, prompt: prompt, onSubmit: onSubmit)
        return content.background {
            MacTopBarPublisher(topBar: topBar) { topBar, owner in
                topBar.setFilter(filter, owner: owner)
            } remove: { topBar, owner in
                topBar.removeFilter(owner: owner)
            }
        }
    }
}

/// Hands the page's toolbar content to its top bar each time the page
/// updates, and takes it back when the page goes.
///
/// The top bar changes on the next turn of the main queue, outside the
/// page's update: SwiftUI tracks what `updateNSView` reads, so reading and
/// changing the top bar there would invalidate the page's own graph and
/// update it again, forever.
private struct MacTopBarPublisher: NSViewRepresentable {
    let topBar: MacTopBar?
    /// Called with the publisher's own token, which says what it put up.
    let publish: @MainActor (MacTopBar, UUID) -> Void
    let remove: @MainActor (MacTopBar, UUID) -> Void

    final class Coordinator {
        let owner = UUID()
        weak var topBar: MacTopBar?
        var remove: (@MainActor (MacTopBar, UUID) -> Void)?
    }

    func makeCoordinator() -> Coordinator { Coordinator() }

    func makeNSView(context: Context) -> NSView { MacPassThroughView() }

    func updateNSView(_ view: NSView, context: Context) {
        let coordinator = context.coordinator
        let previous = coordinator.topBar
        let owner = coordinator.owner
        let topBar = topBar
        let publish = publish
        let remove = remove
        coordinator.topBar = topBar
        coordinator.remove = remove
        DispatchQueue.main.async {
            if let previous, previous !== topBar { remove(previous, owner) }
            if let topBar { publish(topBar, owner) }
        }
    }

    static func dismantleNSView(_ view: NSView, coordinator: Coordinator) {
        guard let topBar = coordinator.topBar, let remove = coordinator.remove else { return }
        let owner = coordinator.owner
        DispatchQueue.main.async { remove(topBar, owner) }
    }
}

/// A view that takes no clicks.
final class MacPassThroughView: NSView {
    override func hitTest(_ point: NSPoint) -> NSView? { nil }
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

    /// The title of a page whose header names it, shown once that scrolls
    /// under the toolbar.
    func macInlinePageTitle(_ title: String, isVisible: Bool) -> some View {
        preference(
            key: MacTopBarTitleKey.self,
            value: MacTopBarTitle(text: title, isVisible: isVisible, revealsOnScroll: true)
        )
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
