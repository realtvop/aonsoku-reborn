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
                MacDebugView(app: app)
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
                        windowReference.attach(to: window)
                        configureChrome(window, showsSignedInShell: showsSignedInShell)
                        // Saved in the user's defaults, so the frame comes
                        // back even when the system does not restore windows.
                        if window.frameAutosaveName.isEmpty {
                            window.setFrameAutosaveName("AonsokuMainWindow")
                        }
                    }
                }
                .onReceive(NotificationCenter.default.publisher(for: NSWindow.willEnterFullScreenNotification)) {
                    guard let window = mainWindow(from: $0) else { return }
                    windowReference.captureWindowedButtonOffsets(in: window)
                }
                .onReceive(NotificationCenter.default.publisher(for: NSWindow.didEnterFullScreenNotification)) {
                    guard let window = mainWindow(from: $0) else { return }
                    configureChrome(window, showsSignedInShell: showsSignedInShell)
                }
                .onReceive(NotificationCenter.default.publisher(for: NSWindow.didExitFullScreenNotification)) {
                    guard let window = mainWindow(from: $0) else { return }
                    configureChrome(window, showsSignedInShell: showsSignedInShell)
                    windowReference.finishFullScreenExit()
                }
                .onReceive(NotificationCenter.default.publisher(for: NSWindow.didUpdateNotification)) {
                    guard let window = mainWindow(from: $0), showsSignedInShell,
                          window.styleMask.contains(.fullScreen) else { return }
                    // AppKit can attach the detached titlebar after the first
                    // window update, or rebuild it while fullscreen.
                    windowReference.showFullScreenControls(in: window)
                }
                .onAppear {
                    // The Dock brings the window back after it was closed.
                    MacAppDelegate.openMainWindow = { openWindow(id: MacWindowID.main) }
                    router.aboutWindowOpener = { openWindow(id: MacWindowID.about) }
                }
                .environment(presentation)
                .appEnvironment(app, router: router)
        }
    }

    private func mainWindow(from notification: Notification) -> NSWindow? {
        guard let window = notification.object as? NSWindow,
              window === windowReference.window else { return nil }
        return window
    }

    private func configureChrome(_ window: NSWindow, showsSignedInShell: Bool) {
        let isFullScreen = window.styleMask.contains(.fullScreen)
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
        let isTransparent = showsSignedInShell || !isFullScreen
        if window.titlebarAppearsTransparent != isTransparent {
            window.titlebarAppearsTransparent = isTransparent
        }
        if window.toolbarStyle != .unified {
            window.toolbarStyle = .unified
        }
        if let toolbar = window.toolbar {
            if toolbar.showsBaselineSeparator { toolbar.showsBaselineSeparator = false }
        } else if !isFullScreen {
            // The signed-in toolbar can be empty. A unified toolbar still
            // sets the native windowed traffic lights' concentric position.
            let toolbar = NSToolbar(identifier: "AonsokuMainWindowToolbar")
            toolbar.displayMode = .iconOnly
            toolbar.showsBaselineSeparator = false
            toolbar.allowsUserCustomization = false
            window.toolbar = toolbar
        }
        MacTitlebarPassThrough.setEnabled(showsSignedInShell, for: window)
        if isFullScreen && showsSignedInShell {
            windowReference.showFullScreenControls(in: window)
        } else {
            windowReference.hideFullScreenControls()
            if !isFullScreen {
                for kind in MainWindowReference.buttonTypes {
                    if let button = window.standardWindowButton(kind), button.isHidden {
                        button.isHidden = false
                    }
                }
            }
        }
    }
}

private final class MainWindowReference: NSObject {
    static let buttonTypes: [NSWindow.ButtonType] = [.closeButton, .miniaturizeButton, .zoomButton]

    private(set) weak var window: NSWindow?
    private var windowedButtonOffsets = [CGFloat]()
    private var fullScreenControls: FullScreenWindowControls?
    private var suppressedTitlebar: SuppressedFullScreenTitlebar?
    private var actionAfterFullScreenExit: NSWindow.ButtonType?

    func attach(to window: NSWindow) {
        guard self.window !== window else { return }
        if let previousWindow = self.window {
            MacTitlebarPassThrough.setEnabled(false, for: previousWindow)
        }
        hideFullScreenControls()
        windowedButtonOffsets.removeAll()
        actionAfterFullScreenExit = nil
        self.window = window
    }

    func captureWindowedButtonOffsets(in window: NSWindow) {
        let offsets = Self.buttonTypes.compactMap { kind -> CGFloat? in
            guard let button = window.standardWindowButton(kind), button.window === window else { return nil }
            return button.convert(button.bounds, to: nil).minX
        }
        if offsets.count == Self.buttonTypes.count {
            windowedButtonOffsets = offsets
        }
    }

    func showFullScreenControls(in window: NSWindow) {
        // AppKit moves the entire titlebar into a separate window, even
        // with a transparent titlebar on the main window. Use its close
        // button to identify the overlay without relying on its class name.
        if let overlay = window.standardWindowButton(.closeButton)?.window,
           overlay !== window, let frameView = overlay.contentView?.superview {
            if suppressedTitlebar?.window !== overlay || suppressedTitlebar?.frameView !== frameView {
                suppressedTitlebar?.restore()
                suppressedTitlebar = SuppressedFullScreenTitlebar(window: overlay, frameView: frameView)
            }
            suppressedTitlebar?.suppress()
        }

        guard let frameView = window.contentView?.superview,
              fullScreenControls?.superview !== frameView else { return }
        let controls = fullScreenControls ?? makeFullScreenControls()
        controls.removeFromSuperview()
        frameView.addSubview(controls, positioned: .above, relativeTo: nil)
        NSLayoutConstraint.activate([
            controls.leftAnchor.constraint(equalTo: frameView.leftAnchor),
            controls.topAnchor.constraint(equalTo: frameView.topAnchor),
            controls.widthAnchor.constraint(equalToConstant: MacToolbarLayout.windowControlsClearance),
            controls.heightAnchor.constraint(equalToConstant: MacToolbarLayout.height),
        ])
        fullScreenControls = controls
    }

    func hideFullScreenControls() {
        fullScreenControls?.removeFromSuperview()
        fullScreenControls = nil
        suppressedTitlebar?.restore()
        suppressedTitlebar = nil
    }

    private func makeFullScreenControls() -> FullScreenWindowControls {
        let controls = FullScreenWindowControls()
        controls.translatesAutoresizingMaskIntoConstraints = false
        // A restored fullscreen window may arrive before a windowed frame
        // can be sampled. Use the unified toolbar's default offsets then.
        let offsets = windowedButtonOffsets.isEmpty ? [19, 42, 65] : windowedButtonOffsets
        let actions = [#selector(closeWindow), #selector(miniaturizeWindow), #selector(exitFullScreen)]
        let style: NSWindow.StyleMask = [.titled, .closable, .miniaturizable, .resizable]
        for (index, kind) in Self.buttonTypes.enumerated() {
            guard let button = NSWindow.standardWindowButton(kind, for: style) else { continue }
            let size = button.frame.size
            button.setFrameOrigin(NSPoint(x: offsets[index], y: (MacToolbarLayout.height - size.height) / 2))
            button.target = self
            button.action = actions[index]
            controls.addSubview(button)
        }
        return controls
    }

    @objc private func closeWindow() {
        exitNativeFullScreen(then: .closeButton)
    }

    @objc private func miniaturizeWindow() {
        exitNativeFullScreen(then: .miniaturizeButton)
    }

    @objc private func exitFullScreen() {
        exitNativeFullScreen(then: nil)
    }

    private func exitNativeFullScreen(then action: NSWindow.ButtonType?) {
        guard let window, window.attachedSheet == nil, window.styleMask.contains(.fullScreen) else { return }
        actionAfterFullScreenExit = action
        window.toggleFullScreen(nil)
    }

    func finishFullScreenExit() {
        let action = actionAfterFullScreenExit
        actionAfterFullScreenExit = nil
        if action == .closeButton {
            window?.performClose(nil)
        } else if action == .miniaturizeButton {
            window?.performMiniaturize(nil)
        }
    }
}

/// Uses native AppKit widgets and lets the rest of the strip hit SwiftUI.
private final class FullScreenWindowControls: NSView {
    override func hitTest(_ point: NSPoint) -> NSView? {
        let hit = super.hitTest(point)
        return hit === self ? nil : hit
    }
}

/// Keep the native titlebar hierarchy available for AppKit's fullscreen
/// transition. Only its detached host is hidden, so it can reattach on exit.
private final class SuppressedFullScreenTitlebar {
    private(set) weak var window: NSWindow?
    private(set) weak var frameView: NSView?
    private let wasOpaque: Bool
    private let backgroundColor: NSColor?
    private let hadShadow: Bool
    private let ignoredMouseEvents: Bool
    private let frameWasHidden: Bool

    init(window: NSWindow, frameView: NSView) {
        self.window = window
        self.frameView = frameView
        wasOpaque = window.isOpaque
        backgroundColor = window.backgroundColor
        hadShadow = window.hasShadow
        ignoredMouseEvents = window.ignoresMouseEvents
        frameWasHidden = frameView.isHidden
    }

    func suppress() {
        guard let window, let frameView, frameView.window === window else { return }
        if window.isOpaque { window.isOpaque = false }
        if window.backgroundColor != .clear { window.backgroundColor = .clear }
        if window.hasShadow { window.hasShadow = false }
        if !window.ignoresMouseEvents { window.ignoresMouseEvents = true }
        if !frameView.isHidden { frameView.isHidden = true }
    }

    func restore() {
        window?.isOpaque = wasOpaque
        window?.backgroundColor = backgroundColor
        window?.hasShadow = hadShadow
        window?.ignoresMouseEvents = ignoredMouseEvents
        frameView?.isHidden = frameWasHidden
    }
}

/// Lets clicks, hovers and drags in the transparent top strip reach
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
        let buttons: [NSView] = MainWindowReference.buttonTypes.compactMap {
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
