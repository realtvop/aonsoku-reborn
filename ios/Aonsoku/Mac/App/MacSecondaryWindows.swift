import AonsokuKit
import AppKit
import Perception
import SwiftUI

// MARK: - Settings

/// The Settings window (⌘,): a toolbar-tabbed window of the system-styled
/// panes, which stay SwiftUI for now. General, Appearance, Playback and
/// Lyrics are always there; Server, Storage, Cross-Device and Companion
/// Server while someone is signed in. The last pane chosen comes back
/// (`mac.settings.tab`), and `Router.openSettings(_:)` selects the pane a
/// page asks for, opening the Cache Manager for `.cacheManager`.
final class MacSettingsWindowController: NSWindowController, NSWindowDelegate {
    init(context: AppContext) {
        let tabs = MacSettingsTabsController(context: context)
        let window = NSWindow(contentViewController: tabs)
        window.identifier = NSUserInterfaceItemIdentifier(MacWindowID.settings)
        window.styleMask = [.titled, .closable, .miniaturizable, .resizable]
        window.toolbarStyle = .preference
        window.isReleasedWhenClosed = false
        window.isExcludedFromWindowsMenu = true
        window.tabbingMode = .disallowed
        // Bounded by the panes' width range, so a wide frame cannot leave
        // the capped panes centered between empty margins.
        window.contentMinSize = NSSize(width: 600, height: 460)
        window.contentMaxSize = NSSize(width: 760, height: CGFloat.greatestFiniteMagnitude)
        window.setContentSize(NSSize(width: 640, height: 560))
        window.center()
        window.setFrameAutosaveName("AonsokuSettingsWindow")
        super.init(window: window)
        window.delegate = self
        ThemeRuntime.shared.apply(to: window)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) is not supported")
    }
}

/// The tabs of the macOS Settings window. Account-scoped tabs are shown
/// only while the user is signed in.
enum MacSettingsTab: String, Hashable, CaseIterable {
    case general
    case appearance
    case playback
    case lyrics
    case server
    case storage
    case crossDevice
    case companion

    var requiresAccount: Bool {
        switch self {
        case .server, .storage, .crossDevice, .companion: true
        case .general, .appearance, .playback, .lyrics: false
        }
    }

    var titleKey: String {
        switch self {
        case .general: "settings.desktop.general.group"
        case .appearance: "settings.options.appearance"
        case .playback: "shortcuts.playback.label"
        case .lyrics: "settings.audio.lyrics.group"
        case .server: "settings.options.server"
        case .storage: "native.mac.settings.storage"
        case .crossDevice: "settings.options.cross-device"
        case .companion: "companion.settings.title"
        }
    }

    var symbol: String {
        switch self {
        case .general: "gearshape"
        case .appearance: "paintbrush"
        case .playback: "play.circle"
        case .lyrics: "quote.bubble"
        case .server: "server.rack"
        case .storage: "internaldrive"
        case .crossDevice: "hifispeaker.and.homepod"
        case .companion: "externaldrive.connected.to.line.below"
        }
    }

    init(_ page: SettingsPage) {
        self = switch page {
        case .general, .language, .about: .general
        case .appearance: .appearance
        case .playback: .playback
        case .lyrics: .lyrics
        case .server: .server
        case .storage, .cacheManager: .storage
        case .crossDevice: .crossDevice
        }
    }
}

/// What the Storage pane shares with the window: whether the Cache Manager
/// sheet is up, which a request for `.cacheManager` opens.
@MainActor
@Perceptible
final class MacSettingsState {
    var isShowingCacheManager = false
}

private final class MacSettingsTabsController: NSTabViewController {
    private static let storageKey = "mac.settings.tab"

    private let context: AppContext
    private let state = MacSettingsState()
    private var panes: [MacSettingsTab: NSTabViewItem] = [:]
    private var isUpdatingTabs = false

    init(context: AppContext) {
        self.context = context
        super.init(nibName: nil, bundle: nil)
        tabStyle = .toolbar
        // Panes switch at once, as the SwiftUI Settings window's did.
        transitionOptions = [.allowUserInteraction]
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) is not supported")
    }

    override func viewDidLoad() {
        super.viewDidLoad()
        let context = context
        observe { [weak self] in
            let isSignedIn = context.session.isSignedIn
            DispatchQueue.main.async { [weak self] in self?.showTabs(signedIn: isSignedIn) }
        }
        observe { [weak self] in
            let t = context.t
            let titles = Dictionary(uniqueKeysWithValues: MacSettingsTab.allCases.map { ($0, t($0.titleKey)) })
            self?.retitle(titles)
        }
        observe { [weak self] in
            _ = context.router.settingsNavigationID
            DispatchQueue.main.async { [weak self] in self?.applyRequestedPage() }
        }
    }

    private var selectedTab: MacSettingsTab? {
        guard selectedTabViewItemIndex >= 0, tabViewItems.indices.contains(selectedTabViewItemIndex) else { return nil }
        return (tabViewItems[selectedTabViewItemIndex].identifier as? String).flatMap(MacSettingsTab.init(rawValue:))
    }

    private func showTabs(signedIn: Bool) {
        let wanted = MacSettingsTab.allCases.filter { signedIn || !$0.requiresAccount }
        let shown = tabViewItems.compactMap { ($0.identifier as? String).flatMap(MacSettingsTab.init(rawValue:)) }
        guard wanted != shown else { return }
        let stored = UserDefaults.standard.string(forKey: Self.storageKey).flatMap(MacSettingsTab.init(rawValue:))
        let selection = selectedTab ?? stored ?? .general
        isUpdatingTabs = true
        for item in tabViewItems where !wanted.contains(tab(of: item)) {
            removeTabViewItem(item)
        }
        for (index, tab) in wanted.enumerated() where !tabViewItems.contains(where: { self.tab(of: $0) == tab }) {
            insertTabViewItem(pane(for: tab), at: index)
        }
        if !signedIn { state.isShowingCacheManager = false }
        isUpdatingTabs = false
        select(wanted.contains(selection) ? selection : .general)
    }

    private func tab(of item: NSTabViewItem) -> MacSettingsTab {
        (item.identifier as? String).flatMap(MacSettingsTab.init(rawValue:)) ?? .general
    }

    private func pane(for tab: MacSettingsTab) -> NSTabViewItem {
        if let item = panes[tab] { return item }
        let item = NSTabViewItem(viewController: paneController(for: tab))
        item.identifier = tab.rawValue
        let title = peek { context.t(tab.titleKey) }
        item.label = title
        // The window takes the selected pane's title.
        item.viewController?.title = title
        item.image = NSImage(systemSymbolName: tab.symbol, accessibilityDescription: title)
        panes[tab] = item
        return item
    }

    private func paneController(for tab: MacSettingsTab) -> NSViewController {
        switch tab {
        case .general: MacSettingsPane(MacGeneralSettingsTab(), context: context)
        case .appearance: MacSettingsPane(MacAppearanceSettingsTab(), context: context)
        case .playback: MacSettingsPane(MacPlaybackSettingsTab(), context: context)
        case .lyrics: MacSettingsPane(MacLyricsSettingsTab(), context: context)
        case .server: MacSettingsPane(MacServerSettingsTab(), context: context)
        case .storage:
            MacSettingsPane(MacStoragePane(state: state), context: context)
        case .crossDevice: MacSettingsPane(MacCrossDeviceSettingsTab(), context: context)
        case .companion: MacSettingsPane(MacCompanionSettingsTab(), context: context)
        }
    }

    private func retitle(_ titles: [MacSettingsTab: String]) {
        for (tab, item) in panes {
            guard let title = titles[tab] else { continue }
            item.label = title
            item.viewController?.title = title
        }
    }

    private func select(_ tab: MacSettingsTab) {
        guard let index = tabViewItems.firstIndex(where: { self.tab(of: $0) == tab }) else { return }
        if selectedTabViewItemIndex != index { selectedTabViewItemIndex = index }
    }

    override func tabView(_ tabView: NSTabView, didSelect tabViewItem: NSTabViewItem?) {
        super.tabView(tabView, didSelect: tabViewItem)
        guard !isUpdatingTabs, let tabViewItem else { return }
        UserDefaults.standard.set(tab(of: tabViewItem).rawValue, forKey: Self.storageKey)
    }

    private func applyRequestedPage() {
        let router = context.router
        guard let page = router.settingsPage else { return }
        let signedIn = context.session.isSignedIn
        let target = MacSettingsTab(page)
        showTabs(signedIn: signedIn)
        select(target.requiresAccount && !signedIn ? .general : target)
        if page == .cacheManager, signedIn {
            state.isShowingCacheManager = true
        }
        router.settingsPage = nil
    }
}

/// The Storage pane over the window's Cache Manager state.
private struct MacStoragePane: View {
    let state: MacSettingsState

    var body: some View {
        MacStorageSettingsTab(isShowingCacheManager: Binding(
            get: { state.isShowingCacheManager },
            set: { state.isShowingCacheManager = $0 }
        ))
    }
}

/// A pane of the Settings window, or the About window's content: the app
/// environment and the theme for the window's appearance, without the
/// theme's tint, so system controls keep the app's AccentColor.
final class MacSettingsPane<Content: View>: NSHostingController<MacSettingsRoot<Content>> {
    init(_ content: Content, context: AppContext, sizesToContent: Bool = false) {
        super.init(rootView: MacSettingsRoot(content: content, context: context))
        sizingOptions = sizesToContent ? [.preferredContentSize] : []
        sceneBridgingOptions = []
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) is not supported")
    }
}

struct MacSettingsRoot<Content: View>: View {
    let content: Content
    let context: AppContext

    @Environment(\.colorScheme) private var colorScheme

    var body: some View {
        content
            .environment(\.themeContext, ThemeContext(
                theme: ThemeRuntime.shared.selection.theme(dark: colorScheme == .dark)
            ))
            .appEnvironment(context.app, router: context.router)
    }
}

// MARK: - About

/// The About window (Aonsoku ▸ About Aonsoku), as tall and wide as its
/// content.
final class MacAboutWindowController: NSWindowController {
    init(context: AppContext) {
        let content = MacSettingsPane(MacAboutView(), context: context, sizesToContent: true)
        let window = NSWindow(contentViewController: content)
        window.identifier = NSUserInterfaceItemIdentifier(MacWindowID.about)
        window.styleMask = [.titled, .closable]
        window.isReleasedWhenClosed = false
        window.isRestorable = false
        window.isExcludedFromWindowsMenu = true
        window.tabbingMode = .disallowed
        window.center()
        super.init(window: window)
        ThemeRuntime.shared.apply(to: window)
        let t = context.t
        observe { [weak window] in
            window?.title = t("native.mac.menu.about")
        }
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) is not supported")
    }
}

// MARK: - Native Player Debug

/// Help ▸ Native Player Debug…, the Mac's counterpart of the iOS shake
/// panel, in the app's theme.
final class MacDebugWindowController: NSWindowController {
    init(context: AppContext) {
        let content = MacHostedPage(MacDebugView(app: context.app), context: context)
        let window = NSWindow(contentViewController: content)
        window.identifier = NSUserInterfaceItemIdentifier(MacWindowID.debug)
        window.styleMask = [.titled, .closable, .miniaturizable, .resizable]
        window.isReleasedWhenClosed = false
        window.isExcludedFromWindowsMenu = true
        window.tabbingMode = .disallowed
        window.setContentSize(NSSize(width: 760, height: 560))
        window.center()
        super.init(window: window)
        ThemeRuntime.shared.apply(to: window)
        let t = context.t
        observe { [weak window] in
            window?.title = t("native.mac.debug.title")
        }
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) is not supported")
    }
}
