import AonsokuKit
import AppKit
import Perception
import SwiftUI

/// The macOS entry point. The iOS entry point (`AonsokuApp`) stays iOS-only;
/// both build the same `AppModel` over `AppServices.shared` and wrap the
/// shared screens in the same environment.
@main
struct AonsokuMacApp: App {
    @NSApplicationDelegateAdaptor(MacAppDelegate.self) private var appDelegate
    @State private var app: AppModel
    @State private var router: Router
    @State private var presentation: PlayerPresentationState
    @StateObject private var commandState: MacCommandState

    init() {
        // Before any view asks for a heading font.
        BrandFont.registerBundledFonts()
        #if DEBUG
        if MacSnapshotDriver.options != nil {
            KeychainManager.debugServiceSuffix = "snapshot.\(UUID().uuidString)"
        }
        #endif
        let services = AppServices.shared
        services.lifecycle.didFinishLaunching()
        let model = AppModel(services: services)
        model.start()
        let router = Router(style: .sidebar)
        _app = State(initialValue: model)
        let presentation = PlayerPresentationState()
        _router = State(initialValue: router)
        _presentation = State(initialValue: presentation)
        _commandState = StateObject(
            wrappedValue: MacCommandState(app: model, router: router, presentation: presentation)
        )
        MacAppDelegate.app = model
        MacAppDelegate.router = router
        #if DEBUG
        MacSnapshotDriver.startIfRequested(app: model, router: router, presentation: presentation)
        #endif
    }

    var body: some Scene {
        Window("Aonsoku", id: MacWindowID.main) {
            MacAppRoot(app: app, router: router, presentation: presentation)
        }
        .defaultSize(width: 1200, height: 780)
        .windowToolbarStyle(.unified)
        .windowToolbarLabelStyle(fixed: .iconOnly)
        .commands {
            MacCommands(app: app, router: router, presentation: presentation, state: commandState)
        }

        Settings {
            MacSettingsSceneRoot(app: app, router: router) {
                MacSettingsView()
            }
        }
        // Bounded by the panes' width range, so a wider saved frame cannot
        // leave the capped panes centered between empty margins.
        .windowResizability(.contentSize)

        Window(app.localizer("native.mac.menu.about"), id: MacWindowID.about) {
            MacSettingsSceneRoot(app: app, router: router) {
                MacAboutView()
            }
        }
        .windowResizability(.contentSize)
        .restorationBehavior(.disabled)
        // Opened from the Aonsoku and Help menus, not listed in Window.
        .commandsRemoved()

        Window(app.localizer("native.mac.debug.title"), id: MacWindowID.debug) {
            MacSceneRoot(app: app, router: router) {
                MacDebugView()
            }
        }
        .defaultSize(width: 760, height: 560)
        .commandsRemoved()
    }
}

/// Window identifiers shared by the scenes, the commands, the app delegate
/// and the DEBUG snapshot driver.
enum MacWindowID {
    static let main = "main"
    static let about = "about"
    static let debug = "debug"
}

/// The main window's content, inside the app environment. The environment
/// is applied last so the theme and toast modifiers can read the stores, and
/// in a view body so a language change re-renders it.
private struct MacAppRoot: View {
    let app: AppModel
    let router: Router
    let presentation: PlayerPresentationState

    @Environment(\.openWindow) private var openWindow
    @State private var isFullScreen = false
    @State private var windowReference = MainWindowReference()

    var body: some View {
        WithPerceptionTracking {
            let showsSignedInShell = app.session.isSignedIn && !app.isAwaitingAccountDecision
            RootView { MacMainView() }
                .frame(minWidth: 860, minHeight: 560)
                .windowToolbarFullScreenVisibility(.onHover)
                .macDesktopMigration()
                .themeRoot()
                .toastHost(app)
                .background {
                    HostWindowReader { window in
                        windowReference.window = window
                        let fullScreen = window.styleMask.contains(.fullScreen)
                        configureChrome(
                            window,
                            isFullScreen: fullScreen,
                            enablesTitlebarPassThrough: showsSignedInShell
                        )
                        // Saved in the user's defaults, so the frame comes
                        // back even when the system does not restore windows.
                        if window.frameAutosaveName.isEmpty {
                            window.setFrameAutosaveName("AonsokuMainWindow")
                        }
                        if fullScreen != isFullScreen {
                            Task { @MainActor in isFullScreen = window.styleMask.contains(.fullScreen) }
                        }
                    }
                }
                .onReceive(NotificationCenter.default.publisher(for: NSWindow.willEnterFullScreenNotification)) {
                    guard let window = mainWindow(from: $0) else { return }
                    isFullScreen = true
                    configureChrome(window, isFullScreen: true, enablesTitlebarPassThrough: showsSignedInShell)
                }
                .onReceive(NotificationCenter.default.publisher(for: NSWindow.didEnterFullScreenNotification)) {
                    guard let window = mainWindow(from: $0) else { return }
                    isFullScreen = true
                    configureChrome(window, isFullScreen: true, enablesTitlebarPassThrough: showsSignedInShell)
                }
                .onReceive(NotificationCenter.default.publisher(for: NSWindow.willExitFullScreenNotification)) {
                    guard let window = mainWindow(from: $0) else { return }
                    isFullScreen = false
                    configureChrome(window, isFullScreen: false, enablesTitlebarPassThrough: showsSignedInShell)
                }
                .onReceive(NotificationCenter.default.publisher(for: NSWindow.didExitFullScreenNotification)) {
                    guard let window = mainWindow(from: $0) else { return }
                    let fullScreen = window.styleMask.contains(.fullScreen)
                    isFullScreen = fullScreen
                    configureChrome(window, isFullScreen: fullScreen, enablesTitlebarPassThrough: showsSignedInShell)
                }
                .onAppear {
                    // The Dock brings the window back after it was closed.
                    MacAppDelegate.openMainWindow = { openWindow(id: MacWindowID.main) }
                    router.aboutWindowOpener = { openWindow(id: MacWindowID.about) }
                }
                .environment(\.macWindowFullScreen, isFullScreen)
                .environment(presentation)
                .appEnvironment(app, router: router)
        }
    }

    private func mainWindow(from notification: Notification) -> NSWindow? {
        guard let window = notification.object as? NSWindow,
              window === windowReference.window else { return nil }
        return window
    }

    private func configureChrome(
        _ window: NSWindow,
        isFullScreen: Bool,
        enablesTitlebarPassThrough: Bool
    ) {
        if !window.styleMask.contains(.titled) {
            window.styleMask.insert(.titled)
        }
        if !window.styleMask.contains(.fullSizeContentView) {
            window.styleMask.insert(.fullSizeContentView)
        }
        if window.titleVisibility != .hidden {
            window.titleVisibility = .hidden
        }
        if window.titlebarSeparatorStyle != .none {
            window.titlebarSeparatorStyle = .none
        }
        if isFullScreen {
            if let existing = window.toolbar {
                windowReference.windowedToolbar = existing
            }
            if window.titlebarAppearsTransparent {
                window.titlebarAppearsTransparent = false
            }
            if window.toolbarStyle != .unifiedCompact {
                window.toolbarStyle = .unifiedCompact
            }
            if window.toolbar != nil {
                window.toolbar = nil
            }
            MacTitlebarPassThrough.setEnabled(false, for: window)
        } else {
            // An empty `.unified` toolbar puts the traffic lights in their
            // standard concentric sidebar position; pass-through keeps the
            // SwiftUI top bar beneath it clickable.
            if !window.titlebarAppearsTransparent {
                window.titlebarAppearsTransparent = true
            }
            if window.toolbarStyle != .unified {
                window.toolbarStyle = .unified
            }
            if let existing = window.toolbar {
                windowReference.windowedToolbar = existing
                if existing.showsBaselineSeparator {
                    existing.showsBaselineSeparator = false
                }
            } else {
                let toolbar = windowReference.windowedToolbar ?? windowReference.makeBlankToolbar()
                windowReference.windowedToolbar = toolbar
                window.toolbar = toolbar
            }
            for buttonType in [NSWindow.ButtonType.closeButton, .miniaturizeButton, .zoomButton] {
                if let button = window.standardWindowButton(buttonType), button.isHidden {
                    button.isHidden = false
                }
            }
            MacTitlebarPassThrough.setEnabled(enablesTitlebarPassThrough, for: window)
        }
    }
}

private final class MainWindowReference {
    weak var window: NSWindow?
    var windowedToolbar: NSToolbar?

    func makeBlankToolbar() -> NSToolbar {
        let toolbar = NSToolbar(identifier: "AonsokuMainWindowToolbar")
        toolbar.displayMode = .iconOnly
        toolbar.showsBaselineSeparator = false
        toolbar.allowsUserCustomization = false
        return toolbar
    }
}

/// Lets clicks, hovers and drags in the transparent windowed top strip reach
/// SwiftUI's unified top bar instead of being swallowed by AppKit's blank
/// toolbar container, while keeping the three traffic lights and their hover
/// group interactive.
private enum MacTitlebarPassThrough {
    private static let enabledWindows = NSHashTable<NSWindow>.weakObjects()
    private static var installedClasses: Set<ObjectIdentifier> = []

    static func setEnabled(_ enabled: Bool, for window: NSWindow) {
        if enabled {
            if !enabledWindows.contains(window) {
                enabledWindows.add(window)
            }
            guard let container = titlebarContainer(in: window) else { return }
            installIfNeeded(on: type(of: container))
        } else {
            enabledWindows.remove(window)
        }
    }

    static func shouldFilter(_ view: NSView) -> NSWindow? {
        guard let window = view.window, enabledWindows.contains(window) else { return nil }
        return window
    }

    static func allowsTitlebarHit(
        _ hit: NSView,
        at pointInSuperview: NSPoint,
        in container: NSView,
        window: NSWindow
    ) -> Bool {
        let buttons: [NSView] = [NSWindow.ButtonType.closeButton, .miniaturizeButton, .zoomButton].compactMap {
            guard let button = window.standardWindowButton($0), !button.isHidden else { return nil }
            return button
        }
        guard !buttons.isEmpty else { return false }
        if buttons.contains(where: { hit === $0 || hit.isDescendant(of: $0) }) {
            return true
        }
        let pointInContainer = container.convert(pointInSuperview, from: container.superview)
        let trafficLightRect = buttons.reduce(into: CGRect.null) { rect, button in
            rect = rect.union(button.convert(button.bounds, to: container))
        }
        return trafficLightRect.contains(pointInContainer)
    }

    private static func titlebarContainer(in window: NSWindow) -> NSView? {
        guard let closeButton = window.standardWindowButton(.closeButton),
              let themeFrame = window.contentView?.superview
        else { return nil }
        var current: NSView? = closeButton
        while let view = current {
            if view.superview === themeFrame,
               view !== closeButton,
               view !== window.contentView,
               !(view is NSControl) {
                return view
            }
            current = view.superview
        }
        return nil
    }

    private static func installIfNeeded(on type: AnyClass) {
        let identifier = ObjectIdentifier(type)
        guard !installedClasses.contains(identifier) else { return }
        let originalSelector = #selector(NSView.hitTest(_:))
        let replacementSelector = #selector(NSView.aonsoku_titlebarHitTest(_:))
        guard let originalMethod = class_getInstanceMethod(type, originalSelector),
              let replacementMethod = class_getInstanceMethod(NSView.self, replacementSelector)
        else { return }
        let originalIMP = method_getImplementation(originalMethod)
        let replacementIMP = method_getImplementation(replacementMethod)
        guard originalIMP != replacementIMP else {
            installedClasses.insert(identifier)
            return
        }
        let originalTypes = method_getTypeEncoding(originalMethod)
        let replacementTypes = method_getTypeEncoding(replacementMethod)
        class_replaceMethod(type, replacementSelector, originalIMP, originalTypes)
        class_replaceMethod(type, originalSelector, replacementIMP, replacementTypes)
        installedClasses.insert(identifier)
    }
}

extension NSView {
    @objc fileprivate dynamic func aonsoku_titlebarHitTest(_ point: NSPoint) -> NSView? {
        guard let hit = aonsoku_titlebarHitTest(point) else { return nil }
        guard let window = MacTitlebarPassThrough.shouldFilter(self) else { return hit }
        return MacTitlebarPassThrough.allowsTitlebarHit(hit, at: point, in: self, window: window) ? hit : nil
    }
}

/// The content of the Debug window, in the same environment and theme as
/// the main window.
private struct MacSceneRoot<Content: View>: View {
    let app: AppModel
    let router: Router
    @ViewBuilder let content: Content

    var body: some View {
        WithPerceptionTracking {
            content
                .themeRoot()
                .appEnvironment(app, router: router)
        }
    }
}

/// The content of the Settings and About windows: keeps system controls on the
/// app's native AccentColor instead of overriding tint with web theme colors.
private struct MacSettingsSceneRoot<Content: View>: View {
    let app: AppModel
    let router: Router
    @ViewBuilder let content: Content

    @Environment(\.colorScheme) private var systemScheme

    var body: some View {
        WithPerceptionTracking {
            let appearance = app.settings.settings.appearance
            let preferred: ColorScheme? = switch appearance.themeMode {
            case .light: .light
            case .dark: .dark
            case .system: nil
            }
            let scheme = preferred ?? systemScheme
            let theme = scheme == .dark ? appearance.darkTheme : appearance.lightTheme
            content
                .environment(\.themeContext, ThemeContext(theme: theme))
                .preferredColorScheme(preferred)
                .appEnvironment(app, router: router)
        }
    }
}

/// Process-level hooks SwiftUI does not expose on macOS. Closing the window
/// neither stops playback nor quits; the Dock icon brings the window back
/// and its menu has the transport. Activation reaches `AppLifecycleService`
/// without the background semantics of iOS: a Mac app keeps playing and
/// drawing while another app is in front, so resigning only saves the
/// playback state, and termination flushes it.
final class MacAppDelegate: NSObject, NSApplicationDelegate {
    /// The app's model, for the Dock menu, activation and key routing.
    static var app: AppModel?
    static var router: Router?
    /// Opens (or brings forward) the main window.
    static var openMainWindow: (() -> Void)?

    func applicationDidFinishLaunching(_ notification: Notification) {
        SyncScheduler.register()
        if let app = Self.app, let router = Self.router {
            MacKeyRouting.install(player: app.player, router: router)
        }
    }

    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool {
        false
    }

    func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows flag: Bool) -> Bool {
        guard !flag, let openMainWindow = Self.openMainWindow else { return true }
        openMainWindow()
        return false
    }

    func applicationDidBecomeActive(_ notification: Notification) {
        AppServices.shared.lifecycle.didBecomeActive()
        Self.app?.didBecomeActive()
    }

    func applicationDidResignActive(_ notification: Notification) {
        AppServices.shared.lifecycle.didResignActive()
    }

    func applicationWillTerminate(_ notification: Notification) {
        AppServices.shared.lifecycle.willTerminate()
    }

    /// What plays, Play/Pause, Next, Previous and Like.
    func applicationDockMenu(_ sender: NSApplication) -> NSMenu? {
        guard let app = Self.app, app.player.hasMedia else { return nil }
        let t = app.localizer
        let player = app.player
        let menu = NSMenu()
        let nowPlaying = NSMenuItem(title: NowPlayingText.title(player, t), action: nil, keyEquivalent: "")
        nowPlaying.isEnabled = false
        menu.addItem(nowPlaying)
        if let subtitle = NowPlayingText.subtitle(player, t) {
            let item = NSMenuItem(title: subtitle, action: nil, keyEquivalent: "")
            item.isEnabled = false
            menu.addItem(item)
        }
        menu.addItem(.separator())
        menu.addItem(item(t(player.isPlaying ? "player.tooltips.pause" : "player.tooltips.play"), #selector(togglePlayPause)))
        menu.addItem(item(t("player.tooltips.next"), #selector(next)))
        menu.addItem(item(t("player.tooltips.previous"), #selector(previous)))
        if let song = player.currentSong {
            menu.addItem(.separator())
            let isFavorite = app.favorites.isFavorite(.song, id: song.id)
            menu.addItem(item(t(isFavorite ? "options.unlike" : "options.like"), #selector(toggleLike)))
        }
        return menu
    }

    private func item(_ title: String, _ action: Selector) -> NSMenuItem {
        let item = NSMenuItem(title: title, action: action, keyEquivalent: "")
        item.target = self
        return item
    }

    @objc private func togglePlayPause() { Self.app?.player.togglePlayPause() }
    @objc private func next() { Self.app?.player.next() }
    @objc private func previous() { Self.app?.player.previous() }
    @objc private func toggleLike() {
        guard let player = Self.app?.player else { return }
        Task { await player.toggleFavoriteCurrent() }
    }
}
