import AonsokuKit
import AppKit

/// The menu bar: the app, File, Edit, View, Playback, Window and Help
/// menus with their shortcuts. iPadOS (`AppCommandsState`) and the
/// Electron app (`electron/main/core/menu.ts`) lay out the same menus. The app's own items are titled through
/// the Localizer and retitled when the language changes; the system's items
/// keep the system's titles. AppKit asks `validateMenuItem(_:)` as a menu
/// opens and before a key equivalent acts, so titles, check marks and
/// enablement always follow the stores.
@MainActor
final class MacMainMenu: NSObject, NSMenuItemValidation, NSMenuDelegate {
    private let context: AppContext
    private let presentation: NowPlayingState
    private weak var delegate: MacAppDelegate?
    /// Items and menus titled by the Localizer, with their keys.
    private var localized: [(item: NSMenuItem, key: String)] = []
    private var localizedMenus: [(menu: NSMenu, key: String)] = []
    private weak var librarySyncCancel: NSMenuItem?
    private weak var sleepTimerCancel: NSMenuItem?
    private weak var sleepTimerCancelSeparator: NSMenuItem?
    private weak var fileMenu: NSMenu?
    private weak var sleepTimerMenu: NSMenu?

    init(context: AppContext, presentation: NowPlayingState, delegate: MacAppDelegate) {
        self.context = context
        self.presentation = presentation
        self.delegate = delegate
        super.init()
        let menuBar = MacMenuBar(title: AppInfo.name)
        menuBar.addItem(submenuItem(appMenu()))
        menuBar.addItem(submenuItem(makeFileMenu()))
        menuBar.addItem(submenuItem(editMenu()))
        menuBar.addItem(submenuItem(viewMenu()))
        menuBar.addItem(submenuItem(playbackMenu()))
        let window = windowMenu()
        menuBar.addItem(submenuItem(window))
        let help = helpMenu()
        menuBar.addItem(submenuItem(help))
        NSApp.mainMenu = menuBar
        NSApp.windowsMenu = window
        NSApp.helpMenu = help
        let t = context.t
        observe { [weak self] in
            // Reads the language, so a change retitles the menus.
            _ = t.language
            self?.retitle()
        }
    }

    // MARK: Menus

    private func appMenu() -> NSMenu {
        let menu = NSMenu(title: AppInfo.name)
        menu.addItem(item("native.mac.menu.about", #selector(showAbout)))
        menu.addItem(.separator())
        menu.addItem(systemItem("Settings…", #selector(showSettings), key: ",", target: self))
        menu.addItem(.separator())
        let services = NSMenu(title: MacSystemMenuText.text("Services"))
        let servicesItem = NSMenuItem(title: services.title, action: nil, keyEquivalent: "")
        servicesItem.submenu = services
        menu.addItem(servicesItem)
        NSApp.servicesMenu = services
        menu.addItem(.separator())
        menu.addItem(systemItem("Hide %@", #selector(NSApplication.hide(_:)), key: "h", target: NSApp))
        menu.addItem(systemItem(
            "Hide Others", #selector(NSApplication.hideOtherApplications(_:)),
            key: "h", modifiers: [.command, .option], target: NSApp
        ))
        menu.addItem(systemItem("Show All", #selector(NSApplication.unhideAllApplications(_:)), target: NSApp))
        menu.addItem(.separator())
        menu.addItem(systemItem("Quit %@", #selector(NSApplication.terminate(_:)), key: "q", target: NSApp))
        return menu
    }

    private func makeFileMenu() -> NSMenu {
        let menu = NSMenu(title: MacSystemMenuText.text("File"))
        menu.delegate = self
        menu.addItem(item("native.mac.menu.newPlaylist", #selector(newPlaylist), key: "n"))
        menu.addItem(.separator())
        menu.addItem(item("settings.storage.sync.syncNow", #selector(syncNow)))
        let cancel = item("settings.storage.sync.cancel", #selector(cancelSync))
        menu.addItem(cancel)
        librarySyncCancel = cancel
        fileMenu = menu
        menu.addItem(.separator())
        menu.addItem(systemItem("Close", #selector(NSWindow.performClose(_:)), key: "w", target: nil))
        return menu
    }

    private func editMenu() -> NSMenu {
        let menu = NSMenu(title: MacSystemMenuText.text("Edit"))
        menu.addItem(systemItem("Undo", Selector(("undo:")), key: "z", target: nil))
        menu.addItem(systemItem("Redo", Selector(("redo:")), key: "z", modifiers: [.command, .shift], target: nil))
        menu.addItem(.separator())
        menu.addItem(systemItem("Cut", #selector(NSText.cut(_:)), key: "x", target: nil))
        menu.addItem(systemItem("Copy", #selector(NSText.copy(_:)), key: "c", target: nil))
        menu.addItem(systemItem("Paste", #selector(NSText.paste(_:)), key: "v", target: nil))
        menu.addItem(systemItem(
            "Paste and Match Style", #selector(NSTextView.pasteAsPlainText(_:)),
            key: "v", modifiers: [.command, .option, .shift], target: nil
        ))
        menu.addItem(systemItem("Delete", #selector(NSText.delete(_:)), target: nil))
        menu.addItem(systemItem("Select All", #selector(NSText.selectAll(_:)), key: "a", target: nil))
        return menu
    }

    private func viewMenu() -> NSMenu {
        let menu = NSMenu(title: MacSystemMenuText.text("View"))
        menu.addItem(item("sidebar.home", #selector(showHome), key: "1"))
        menu.addItem(item("sidebar.library", #selector(showLibrary), key: "2"))
        menu.addItem(item("sidebar.search", #selector(focusSearch), key: "f"))
        menu.addItem(.separator())
        menu.addItem(item("navigation.back", #selector(goBack), key: "["))
        menu.addItem(item("native.mac.navigation.forward", #selector(goForward), key: "]"))
        menu.addItem(.separator())
        menu.addItem(item(
            "native.mac.sidebar.show", #selector(toggleSidebar), key: "s", modifiers: [.command, .option]
        ))
        menu.addItem(item(
            "native.mac.player.showNowPlaying", #selector(toggleNowPlaying),
            key: "i", modifiers: [.command, .control]
        ))
        menu.addItem(item("fullscreen.lyrics", #selector(toggleLyrics), key: "l", modifiers: [.command, .option]))
        menu.addItem(item("fullscreen.queue", #selector(toggleQueue), key: "u", modifiers: [.command, .option]))
        menu.addItem(item(
            "native.floatingLyrics.show", #selector(toggleFloatingLyrics), key: "l", modifiers: [.command, .shift]
        ))
        menu.addItem(.separator())
        let fullScreen = NSMenuItem(
            title: MacSystemMenuText.appKitText("Enter Full Screen"),
            action: #selector(NSWindow.toggleFullScreen(_:)),
            keyEquivalent: "f"
        )
        fullScreen.keyEquivalentModifierMask = [.command, .control]
        menu.addItem(fullScreen)
        return menu
    }

    private func playbackMenu() -> NSMenu {
        let menu = NSMenu(title: "")
        localizedMenus.append((menu, "shortcuts.playback.label"))
        menu.addItem(item("player.tooltips.play", #selector(togglePlayPause), key: " ", modifiers: []))
        menu.addItem(item("player.tooltips.next", #selector(nextTrack), key: MacKey.right))
        menu.addItem(item("player.tooltips.previous", #selector(previousTrack), key: MacKey.left))
        menu.addItem(.separator())
        menu.addItem(item(
            "native.mac.menu.seekForward", #selector(seekForward), key: MacKey.right, modifiers: [.command, .option]
        ))
        menu.addItem(item(
            "native.mac.menu.seekBackward", #selector(seekBackward), key: MacKey.left, modifiers: [.command, .option]
        ))
        menu.addItem(.separator())
        menu.addItem(item("native.mac.menu.increaseVolume", #selector(volumeUp), key: MacKey.up))
        menu.addItem(item("native.mac.menu.decreaseVolume", #selector(volumeDown), key: MacKey.down))
        menu.addItem(.separator())
        menu.addItem(item("shortcuts.playback.shuffle", #selector(toggleShuffle), key: "s"))
        let repeatMenu = NSMenu(title: "")
        for (key, mode) in [
            ("native.mac.menu.repeatOff", AudioRepeatMode.off),
            ("native.mac.menu.repeatAll", .all),
            ("native.mac.menu.repeatOne", .one),
        ] {
            let modeItem = item(key, #selector(setRepeatMode(_:)))
            modeItem.representedObject = mode
            repeatMenu.addItem(modeItem)
        }
        let repeatItem = item("shortcuts.playback.repeat", #selector(submenuEnablement(_:)))
        repeatItem.submenu = repeatMenu
        menu.addItem(repeatItem)
        // Command-R steps through the modes, as on the web and the iPad.
        let cycleRepeat = item("shortcuts.playback.repeat", #selector(cycleRepeat), key: "r")
        cycleRepeat.isHidden = true
        cycleRepeat.allowsKeyEquivalentWhenHidden = true
        menu.addItem(cycleRepeat)
        menu.addItem(.separator())
        menu.addItem(item("native.mac.menu.goToCurrentSong", #selector(goToCurrentSong), key: "l"))
        menu.addItem(item("options.like", #selector(toggleLike)))
        let sleepMenu = NSMenu(title: "")
        sleepMenu.delegate = self
        sleepTimerMenu = sleepMenu
        for minutes in SleepTimerState.presetMinutes {
            let minutesItem = NSMenuItem(title: "", action: #selector(setSleepTimer(_:)), keyEquivalent: "")
            minutesItem.target = self
            minutesItem.tag = minutes
            sleepMenu.addItem(minutesItem)
        }
        sleepMenu.addItem(item("native.mac.menu.sleepTimerEndOfSong", #selector(toggleSleepTimerEndOfSong)))
        let separator = NSMenuItem.separator()
        sleepMenu.addItem(separator)
        sleepTimerCancelSeparator = separator
        let cancel = item("native.mac.menu.sleepTimerCancel", #selector(cancelSleepTimer))
        sleepMenu.addItem(cancel)
        sleepTimerCancel = cancel
        let sleepItem = item("native.mac.menu.sleepTimer", #selector(submenuEnablement(_:)))
        sleepItem.submenu = sleepMenu
        menu.addItem(sleepItem)
        return menu
    }

    private func windowMenu() -> NSMenu {
        let menu = NSMenu(title: MacSystemMenuText.text("Window"))
        menu.addItem(systemItem("Minimize", #selector(NSWindow.performMiniaturize(_:)), key: "m", target: nil))
        menu.addItem(systemItem("Zoom", #selector(NSWindow.performZoom(_:)), target: nil))
        menu.addItem(.separator())
        // The main window's item and the debug window's: the window list
        // leaves every window out, and About has its item in the Aonsoku menu.
        let main = NSMenuItem(title: AppInfo.name, action: #selector(showMainWindow), keyEquivalent: "")
        main.target = self
        menu.addItem(main)
        menu.addItem(item("native.mac.menu.debug", #selector(showDebug)))
        menu.addItem(.separator())
        menu.addItem(systemItem("Bring All to Front", #selector(NSApplication.arrangeInFront(_:)), target: nil))
        return menu
    }

    private func helpMenu() -> NSMenu {
        let menu = NSMenu(title: MacSystemMenuText.text("Help"))
        menu.addItem(item("native.mac.menu.website", #selector(openWebsite)))
        return menu
    }

    // MARK: Building

    private func submenuItem(_ menu: NSMenu) -> NSMenuItem {
        let item = NSMenuItem(title: menu.title, action: nil, keyEquivalent: "")
        item.submenu = menu
        return item
    }

    /// One of the app's items, titled by the Localizer.
    private func item(
        _ key: String,
        _ action: Selector,
        key keyEquivalent: String = "",
        modifiers: NSEvent.ModifierFlags = .command
    ) -> NSMenuItem {
        let item = NSMenuItem(title: "", action: action, keyEquivalent: keyEquivalent)
        item.keyEquivalentModifierMask = keyEquivalent.isEmpty ? [] : modifiers
        item.target = self
        localized.append((item, key))
        return item
    }

    /// One of the system's items, with the system's title.
    private func systemItem(
        _ key: String,
        _ action: Selector,
        key keyEquivalent: String = "",
        modifiers: NSEvent.ModifierFlags = .command,
        target: AnyObject? = nil
    ) -> NSMenuItem {
        let title = key.contains("%@") ? MacSystemMenuText.text(key, AppInfo.name) : MacSystemMenuText.text(key)
        let item = NSMenuItem(title: title, action: action, keyEquivalent: keyEquivalent)
        item.keyEquivalentModifierMask = keyEquivalent.isEmpty ? [] : modifiers
        item.target = target
        return item
    }

    private func retitle() {
        let t = context.t
        for (item, key) in localized { item.title = t(key) }
        for (menu, key) in localizedMenus {
            let title = t(key)
            menu.title = title
            if let owner = menu.supermenu?.items.first(where: { $0.submenu === menu }) {
                owner.title = title
            }
        }
        if let sleepTimerMenu {
            for item in sleepTimerMenu.items where item.action == #selector(setSleepTimer(_:)) {
                item.title = t("native.mac.menu.sleepTimerMinutes", ["count": String(item.tag)])
            }
        }
    }

    // MARK: Validation

    private var mainWindowIsFront: Bool {
        guard let window = delegate?.mainWindow, window.isVisible else { return false }
        return NSApp.keyWindow === window && window.attachedSheet == nil
    }

    private var mainShell: MacShellController? {
        let root = delegate?.mainWindow?.contentViewController as? MacRootViewController
        return root?.chrome as? MacShellController
    }

    func validateMenuItem(_ menuItem: NSMenuItem) -> Bool {
        guard let action = menuItem.action else { return true }
        let t = context.t
        let app = context.app
        let router = context.router
        let player = context.player
        return peek { () -> Bool in
            let hasMedia = player.hasMedia
            let isRadio = player.isRadio
            switch action {
            case #selector(newPlaylist), #selector(focusSearch), #selector(showHome), #selector(showLibrary):
                return app.session.isSignedIn
            case #selector(toggleNowPlaying):
                let isPresented = router.isNowPlayingPresented
                menuItem.title = t(isPresented ? "native.mac.player.hideNowPlaying" : "native.mac.player.showNowPlaying")
                return hasMedia || isPresented
            case #selector(toggleLyrics), #selector(toggleQueue):
                let target: NowPlayingPanel = action == #selector(toggleLyrics) ? .lyrics : .queue
                menuItem.state = router.isNowPlayingPresented && presentation.panel == target ? .on : .off
                return hasMedia && !isRadio
            case #selector(toggleFloatingLyrics):
                let isOpen = delegate?.floatingLyrics.isOpen == true
                menuItem.title = t(isOpen ? "native.floatingLyrics.hide" : "native.floatingLyrics.show")
                return hasMedia || isOpen
            case #selector(goToCurrentSong):
                return mainWindowIsFront && player.currentSong?.albumId != nil
            case #selector(goBack):
                return mainWindowIsFront && !router.isNowPlayingPresented && router.canGoBack
            case #selector(goForward):
                return mainWindowIsFront && !router.isNowPlayingPresented && router.canGoForward
            case #selector(toggleSidebar):
                let shell = mainShell
                let isVisible = shell?.isSidebarHidden == false
                menuItem.title = t(isVisible ? "native.mac.sidebar.hide" : "native.mac.sidebar.show")
                return mainWindowIsFront && shell != nil && !router.isNowPlayingPresented
            case #selector(togglePlayPause):
                menuItem.title = t(player.isPlaying ? "player.tooltips.pause" : "player.tooltips.play")
                return hasMedia
            case #selector(nextTrack), #selector(previousTrack):
                return hasMedia
            case #selector(seekForward), #selector(seekBackward):
                return hasMedia && !isRadio && player.clock.duration > 0
            case #selector(cycleRepeat):
                return hasMedia && !isRadio
            case #selector(toggleShuffle):
                menuItem.state = player.isShuffleActive ? .on : .off
                return hasMedia && !isRadio
            case #selector(setRepeatMode(_:)):
                menuItem.state = menuItem.representedObject as? AudioRepeatMode == player.repeatMode ? .on : .off
                return hasMedia && !isRadio
            case #selector(submenuEnablement(_:)):
                return hasMedia && (menuItem.submenu === sleepTimerMenu || !isRadio)
            case #selector(toggleLike):
                let song = player.currentSong
                let isFavorite = song.map { app.favorites.isFavorite(.song, id: $0.id) } ?? false
                menuItem.title = t(isFavorite ? "options.unlike" : "options.like")
                // A Companion preview is not a library song: it has no favorite.
                return song.map { !$0.isCompanionPreview } ?? false
            case #selector(toggleSleepTimerEndOfSong):
                menuItem.state = player.sleepTimer == .endOfTrack ? .on : .off
                return hasMedia
            case #selector(setSleepTimer(_:)), #selector(cancelSleepTimer):
                return hasMedia
            case #selector(syncNow):
                return app.session.isSignedIn && !app.sync.isSyncing && app.network.isOnline
            default:
                return true
            }
        }
    }

    /// Shows Cancel in the File menu while a sync runs, and Cancel Timer
    /// while the sleep timer runs.
    func menuNeedsUpdate(_ menu: NSMenu) {
        let player = context.player
        let sync = context.sync
        peek {
            if menu === fileMenu {
                librarySyncCancel?.isHidden = !sync.isSyncing
            } else if menu === sleepTimerMenu {
                let isActive = player.sleepTimer.isActive
                sleepTimerCancel?.isHidden = !isActive
                sleepTimerCancelSeparator?.isHidden = !isActive
            }
        }
    }

    // MARK: App

    @objc private func showAbout() { delegate?.showAbout() }
    @objc private func showSettings() { delegate?.showSettings() }
    @objc private func showMainWindow() { delegate?.showMainWindow() }
    @objc private func showDebug() { delegate?.showDebug() }
    @objc private func openWebsite() { NSWorkspace.shared.open(AppInfo.repositoryURL) }

    @objc private func newPlaylist() {
        delegate?.showMainWindow()
        context.router.present(.createPlaylist(songs: []))
    }

    // MARK: View

    @objc private func showHome() {
        delegate?.showMainWindow()
        context.router.select(section: .home)
    }

    /// Library is the first library row the sidebar shows.
    @objc private func showLibrary() {
        delegate?.showMainWindow()
        let content = context.settings.settings.content
        context.router.select(section: content.visibleLibraryCategories.first?.section ?? .home)
    }

    @objc private func focusSearch() {
        delegate?.showMainWindow()
        context.router.focusSearch()
    }

    @objc private func toggleNowPlaying() {
        let router = context.router
        if router.isNowPlayingPresented {
            router.isNowPlayingPresented = false
        } else {
            router.presentNowPlaying()
        }
    }

    @objc private func toggleLyrics() { togglePanel(.lyrics) }
    @objc private func toggleQueue() { togglePanel(.queue) }
    @objc private func toggleFloatingLyrics() { delegate?.floatingLyrics.toggle() }

    /// Shows `target` in Now Playing; switched off, returns to the cover.
    private func togglePanel(_ target: NowPlayingPanel) {
        let router = context.router
        if router.isNowPlayingPresented, presentation.panel == target {
            presentation.select(nil)
            return
        }
        presentation.select(target)
        router.presentNowPlaying()
    }

    @objc private func goToCurrentSong() {
        guard let albumId = context.player.currentSong?.albumId else { return }
        context.router.navigate(to: .album(id: albumId, preview: nil))
    }

    @objc private func goBack() { context.router.goBack() }
    @objc private func goForward() { context.router.goForward() }

    @objc private func toggleSidebar() {
        guard mainWindowIsFront, !peek({ context.router.isNowPlayingPresented }) else { return }
        mainShell?.toggleSidebar()
    }

    // MARK: Playback

    @objc private func togglePlayPause() { context.player.togglePlayPause() }
    @objc private func nextTrack() { context.player.next() }
    @objc private func previousTrack() { context.player.previous() }
    @objc private func seekForward() { seek(by: 10) }
    @objc private func seekBackward() { seek(by: -10) }

    private func seek(by seconds: TimeInterval) {
        let player = context.player
        let clock = player.clock
        player.seek(to: min(max(clock.position() + seconds, 0), clock.duration))
    }

    @objc private func volumeUp() {
        let player = context.player
        player.setVolume(min(player.volume + 0.1, 1))
    }

    @objc private func volumeDown() {
        let player = context.player
        player.setVolume(max(player.volume - 0.1, 0))
    }

    @objc private func toggleShuffle() { context.player.toggleShuffle() }
    @objc private func cycleRepeat() { context.player.cycleRepeat() }

    @objc private func setRepeatMode(_ sender: NSMenuItem) {
        guard let mode = sender.representedObject as? AudioRepeatMode else { return }
        context.player.setRepeatMode(mode)
    }

    /// Only validated: the item opens its submenu.
    @objc private func submenuEnablement(_ sender: NSMenuItem) {}

    @objc private func toggleLike() {
        let player = context.player
        Task { await player.toggleFavoriteCurrent() }
    }

    @objc private func setSleepTimer(_ sender: NSMenuItem) {
        context.player.setSleepTimer(minutes: sender.tag)
    }

    @objc private func toggleSleepTimerEndOfSong() {
        let player = context.player
        if player.sleepTimer == .endOfTrack {
            player.cancelSleepTimer()
        } else {
            player.setSleepTimerEndOfTrack()
        }
    }

    @objc private func cancelSleepTimer() { context.player.cancelSleepTimer() }

    // MARK: Sync

    @objc private func syncNow() { context.sync.syncNow() }
    @objc private func cancelSync() { context.sync.cancel() }
}

/// The main menu. While a text view has the keyboard, Space and Command
/// with an arrow edit its text (a space, line and document moves) instead
/// of acting as Playback shortcuts; sheets and panels keep Space for their
/// buttons. Declining the key equivalent sends the key on to the first
/// responder.
final class MacMenuBar: NSMenu {
    override func performKeyEquivalent(with event: NSEvent) -> Bool {
        if Self.belongsToResponder(event) { return false }
        return super.performKeyEquivalent(with: event)
    }

    static func belongsToResponder(_ event: NSEvent) -> Bool {
        guard event.type == .keyDown, let window = NSApp.keyWindow else { return false }
        let flags = event.modifierFlags.intersection([.command, .option, .control, .shift])
        let isSpace = event.keyCode == 49 && flags.isEmpty
        let isCommandArrow = MacKey.arrowKeyCodes.contains(event.keyCode)
            && flags.contains(.command) && !flags.contains(.control)
        guard isSpace || isCommandArrow else { return false }
        if window.firstResponder is NSText { return true }
        if isSpace, window.sheetParent != nil || window.attachedSheet != nil || window is NSPanel { return true }
        return false
    }
}

/// Key equivalents of the arrow keys.
enum MacKey {
    static let left = String(Character(UnicodeScalar(NSLeftArrowFunctionKey)!))
    static let right = String(Character(UnicodeScalar(NSRightArrowFunctionKey)!))
    static let up = String(Character(UnicodeScalar(NSUpArrowFunctionKey)!))
    static let down = String(Character(UnicodeScalar(NSDownArrowFunctionKey)!))
    static let arrowKeyCodes: Set<UInt16> = [123, 124, 125, 126]
}

/// Titles of the system's menu items, in the system's language, as the
/// menus SwiftUI built had them.
enum MacSystemMenuText {
    private static let swiftUI = Bundle(identifier: "com.apple.SwiftUI")
    private static let appKit = Bundle(for: NSApplication.self)

    static func text(_ key: String, _ arguments: CVarArg...) -> String {
        let format = swiftUI?.localizedString(forKey: key, value: key, table: "MainMenu") ?? key
        return arguments.isEmpty ? format : String(format: format, arguments: arguments)
    }

    static func appKitText(_ key: String) -> String {
        appKit.localizedString(forKey: key, value: key, table: "MenuCommands")
    }
}
