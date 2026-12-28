import AonsokuKit
import AppKit
import OSLog

/// Window identifiers of the main, About, Native Player Debug and floating
/// lyrics windows,
/// shared by the window controllers and the DEBUG snapshot driver.
enum MacWindowID {
    static let main = "main"
    static let settings = "settings"
    static let about = "about"
    static let debug = "debug"
    static let floatingLyrics = "floatingLyrics"
}

/// The macOS entry point: an AppKit application over the same `AppModel`
/// and `AppServices.shared` as iOS. It keeps the app and playback running
/// when the main window closes, brings the window back from the Dock, gives
/// the Dock menu what plays with the transport, and forwards activation to
/// `AppLifecycleService` without the background semantics of iOS: a Mac app
/// keeps playing and drawing behind other apps, so resigning never goes to
/// `didEnterBackground`. Termination shuts the audio service down.
@main
final class MacAppDelegate: NSObject, NSApplicationDelegate {
    /// The running delegate; `NSApplication` holds its delegate weakly.
    private(set) static var shared: MacAppDelegate!

    private(set) var context: AppContext!
    private(set) var presentation: NowPlayingState!
    private(set) var floatingLyrics: MacFloatingLyrics!
    private var mainMenu: MacMainMenu?
    private var toasts: MacToastPresenter?
    private var mainWindowController: MacMainWindowController?
    private var settingsWindowController: MacSettingsWindowController?
    private var aboutWindowController: MacAboutWindowController?
    private var debugWindowController: MacDebugWindowController?
    private let handoffLogger = Logger(subsystem: "github.realtvop.aonsoku", category: "MacHandoff")
    private var handoffLaunchPending = false

    static func main() {
        let delegate = MacAppDelegate()
        shared = delegate
        NSApplication.shared.delegate = delegate
        _ = NSApplicationMain(CommandLine.argc, CommandLine.unsafeArgv)
    }

    // MARK: Launch

    func applicationWillFinishLaunching(_ notification: Notification) {
        handoffLogger.info("applicationWillFinishLaunching pid=\(ProcessInfo.processInfo.processIdentifier, privacy: .public)")
        // Before any view asks for a heading font.
        BrandFont.registerBundledFonts()
        #if DEBUG
        if MacSnapshotDriver.options != nil {
            KeychainManager.debugServiceSuffix = "snapshot.\(UUID().uuidString)"
        }
        #endif
        let services = AppServices.shared
        services.lifecycle.didFinishLaunching()
        let app = AppModel(services: services)
        app.start()
        let router = Router(style: .sidebar)
        let context = AppContext(app: app, router: router)
        self.context = context
        app.appleHandoff.onRestored = { [weak router] in
            let before = router?.isNowPlayingPresented ?? false
            NSLog("[MacHandoff] onRestored called nowPlayingBefore=%@", String(before))
            router?.presentNowPlaying()
            let after = router?.isNowPlayingPresented ?? false
            NSLog("[MacHandoff] onRestored presentNowPlaying completed nowPlayingAfter=%@", String(after))
        }
        presentation = NowPlayingState()
        floatingLyrics = MacFloatingLyrics(context: context)
        ThemeRuntime.shared.bind(to: app.settings)
        router.settingsWindowOpener = { [weak self] in self?.showSettings() }
        router.aboutWindowOpener = { [weak self] in self?.showAbout() }

        NSWindow.allowsAutomaticWindowTabbing = false
        mainMenu = MacMainMenu(context: context, presentation: presentation, delegate: self)
        toasts = MacToastPresenter(context: context)
        #if DEBUG
        MacSnapshotDriver.startIfRequested(app: app, router: router, presentation: presentation)
        #endif
    }

    func applicationDidFinishLaunching(_ notification: Notification) {
        handoffLogger.info("applicationDidFinishLaunching mainWindowControllerBefore=\(self.mainWindowController != nil, privacy: .public)")
        showMainWindow()
        handoffLogger.info("applicationDidFinishLaunching mainWindowControllerAfter=\(self.mainWindowController != nil, privacy: .public)")
    }

    func application(
        _ application: NSApplication,
        continue userActivity: NSUserActivity,
        restorationHandler: @escaping ([any NSUserActivityRestoring]) -> Void
    ) -> Bool {
        let hasWindowController = mainWindowController != nil
        let hasVisibleWindow = mainWindowController?.window?.isVisible ?? false
        handoffLogger.info("continueUserActivity callback type=\(userActivity.activityType, privacy: .public) hasWindowController=\(hasWindowController, privacy: .public) hasVisibleWindow=\(hasVisibleWindow, privacy: .public) appState=\(NSApp.isActive, privacy: .public)")
        Task { @MainActor [weak self] in
            guard let self, let context else { return }
            let opensPlayer = self.handoffLaunchPending || self.mainWindowController == nil
            self.handoffLaunchPending = false
            handoffLogger.info("continueUserActivity task opensPlayer=\(opensPlayer, privacy: .public) mainWindowController=\(self.mainWindowController != nil, privacy: .public)")
            showMainWindow()
            let accepted = await context.app.appleHandoff.receive(userActivity, opensPlayer: opensPlayer)
            handoffLogger.info("continueUserActivity receive completed accepted=\(accepted, privacy: .public) nowPlaying=\(context.router.isNowPlayingPresented, privacy: .public)")
        }
        return true
    }

    func application(
        _ application: NSApplication,
        willContinueUserActivityWithType userActivityType: String
    ) -> Bool {
        let matches = userActivityType == AppleHandoffService.activityType
        handoffLaunchPending = matches
        handoffLogger.info("willContinueUserActivity type=\(userActivityType, privacy: .public) matchesPlayer=\(matches, privacy: .public) mainWindowController=\(self.mainWindowController != nil, privacy: .public)")
        return false
    }

    func application(
        _ application: NSApplication,
        didFailToContinueUserActivityWithType userActivityType: String,
        error: any Error
    ) {
        handoffLaunchPending = false
        handoffLogger.error("didFailToContinueUserActivity type=\(userActivityType, privacy: .public)")
    }

    func applicationSupportsSecureRestorableState(_ app: NSApplication) -> Bool {
        true
    }

    // MARK: Windows

    /// The main window, created once and reopened rather than duplicated.
    var mainWindow: NSWindow? { mainWindowController?.window }

    /// Opens the main window, or brings it forward.
    func showMainWindow() {
        handoffLogger.info("showMainWindow before controller=\(self.mainWindowController != nil, privacy: .public) visible=\(self.mainWindowController?.window?.isVisible ?? false, privacy: .public)")
        let controller = mainWindowController ?? MacMainWindowController(context: context, presentation: presentation)
        mainWindowController = controller
        controller.showWindow(nil)
        controller.window?.makeKeyAndOrderFront(nil)
        handoffLogger.info("showMainWindow after visible=\(controller.window?.isVisible ?? false, privacy: .public) key=\(controller.window?.isKeyWindow ?? false, privacy: .public)")
    }

    func showSettings() {
        let controller = settingsWindowController ?? MacSettingsWindowController(context: context)
        settingsWindowController = controller
        controller.showWindow(nil)
        controller.window?.makeKeyAndOrderFront(nil)
    }

    func showAbout() {
        let controller = aboutWindowController ?? MacAboutWindowController(context: context)
        aboutWindowController = controller
        controller.showWindow(nil)
        controller.window?.makeKeyAndOrderFront(nil)
    }

    func showDebug() {
        let controller = debugWindowController ?? MacDebugWindowController(context: context)
        debugWindowController = controller
        controller.showWindow(nil)
        controller.window?.makeKeyAndOrderFront(nil)
    }

    // MARK: App

    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool {
        false
    }

    func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows flag: Bool) -> Bool {
        // The floating lyrics alone are no window to come back to.
        let hasWindow = sender.windows.contains { $0.isVisible && !($0 is NSPanel) }
        guard !flag || (floatingLyrics.isOpen && !hasWindow) else { return true }
        showMainWindow()
        return false
    }

    func applicationDidBecomeActive(_ notification: Notification) {
        handoffLogger.info("applicationDidBecomeActive mainWindowController=\(self.mainWindowController != nil, privacy: .public) visible=\(self.mainWindowController?.window?.isVisible ?? false, privacy: .public) nowPlaying=\(self.context?.router.isNowPlayingPresented ?? false, privacy: .public)")
        AppServices.shared.lifecycle.didBecomeActive()
        context?.app.didBecomeActive()
    }

    func applicationWillTerminate(_ notification: Notification) {
        AppServices.shared.lifecycle.willTerminate()
    }

    // MARK: Dock

    /// What plays, Play/Pause, Next, Previous and Like.
    func applicationDockMenu(_ sender: NSApplication) -> NSMenu? {
        guard let app = context?.app, app.player.hasMedia else { return nil }
        let t = app.localizer
        let player = app.player
        let menu = NSMenu()
        let nowPlaying = NSMenuItem(title: PlayerTitles.title(player, t), action: nil, keyEquivalent: "")
        nowPlaying.isEnabled = false
        menu.addItem(nowPlaying)
        if let subtitle = PlayerTitles.subtitle(player, t) {
            let item = NSMenuItem(title: subtitle, action: nil, keyEquivalent: "")
            item.isEnabled = false
            menu.addItem(item)
        }
        menu.addItem(.separator())
        menu.addItem(dockItem(t(player.isPlaying ? "player.tooltips.pause" : "player.tooltips.play"), #selector(togglePlayPause)))
        menu.addItem(dockItem(t("player.tooltips.next"), #selector(next)))
        menu.addItem(dockItem(t("player.tooltips.previous"), #selector(previous)))
        // A Companion preview is not a library song: it has no favorite.
        if let song = player.currentSong, !song.isCompanionPreview {
            menu.addItem(.separator())
            let isFavorite = app.favorites.isFavorite(.song, id: song.id)
            menu.addItem(dockItem(t(isFavorite ? "options.unlike" : "options.like"), #selector(toggleLike)))
        }
        return menu
    }

    private func dockItem(_ title: String, _ action: Selector) -> NSMenuItem {
        let item = NSMenuItem(title: title, action: action, keyEquivalent: "")
        item.target = self
        return item
    }

    @objc private func togglePlayPause() { context?.player.togglePlayPause() }
    @objc private func next() { context?.player.next() }
    @objc private func previous() { context?.player.previous() }
    @objc private func toggleLike() {
        guard let player = context?.player else { return }
        Task { await player.toggleFavoriteCurrent() }
    }
}
