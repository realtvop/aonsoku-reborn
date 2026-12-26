import AonsokuKit
import UIKit

extension Notification.Name {
    /// Shows or hides the iPad sidebar (View ▸ Show Sidebar).
    static let togglePadSidebar = Notification.Name("github.realtvop.aonsoku.togglePadSidebar")
    /// Opens the native player debug panel (shake, or the menu).
    static let openDebugPanel = Notification.Name("github.realtvop.aonsoku.openDebugPanel")
}

/// The menu bar and hardware keyboard shortcuts on iPadOS (and the keyboard
/// shortcuts on iPhone). It lays out the menus the Mac app (`MacMainMenu`)
/// and the Electron app have: the app, File, View, Playback, Window and
/// Help. The app delegate, the end of every responder chain, carries the
/// actions; this builds the menus, says which commands are enabled and keeps
/// their titles and checkmarks current. Now Playing, Lyrics and Queue belong
/// to a window: its `MainShellController` carries them.
@MainActor
final class AppCommandsState {
    private static let volumeStep: Double = 0.1
    private static let seekStep: TimeInterval = 10

    private var app: AppModel!
    private var router: Router!
    private let menuIdentifier = UIMenu.Identifier("github.realtvop.aonsoku.playback")
    private let navigationIdentifier = UIMenu.Identifier("github.realtvop.aonsoku.navigation")
    private let newItemIdentifier = UIMenu.Identifier("github.realtvop.aonsoku.newItem")

    func start(app: AppModel, router: Router) {
        self.app = app
        self.router = router
        // Titles come from the language; rebuild the menus when it changes.
        var language: AppLanguage?
        observe { [weak self] in
            guard let self else { return }
            let current = self.app.localizer.language
            defer { language = current }
            guard language != nil, language != current else { return }
            UIMenuSystem.main.setNeedsRebuild()
        }
        .store(in: observationBag)
        // Enablement, titles and checkmarks follow the player and the session.
        observe { [weak self] in
            guard let self else { return }
            let app = self.app!
            let player = app.player
            _ = (isSignedIn, player.hasMedia, player.isRadio, player.isPlaying, player.isShuffleActive)
            _ = (player.repeatMode, player.sleepTimer, player.currentSong?.id, self.router.isSidebarShown)
            _ = (app.sync.isSyncing, app.network.isOnline, self.router.currentPath.count)
            _ = (self.router.isNowPlayingPresented, isCurrentSongFavorite, AppDelegate.shared.floatingLyrics.isOpen)
            UIMenuSystem.main.setNeedsRevalidate()
        }
        .store(in: observationBag)
    }

    private let observationBag = ObservationBag()

    private var isSignedIn: Bool {
        app.session.isSignedIn && !app.isAwaitingAccountDecision
    }

    private var isCurrentSongFavorite: Bool {
        guard let song = app.player.currentSong else { return false }
        return app.favorites.isFavorite(.song, id: song.id)
    }

    private func t(_ key: String, _ args: [String: String] = [:]) -> String {
        app.localizer.t(key, args)
    }

    // MARK: Building

    func build(with builder: UIMenuBuilder) {
        guard app != nil else { return }
        builder.replaceChildren(ofMenu: .about) { _ in
            [UICommand(title: t("native.mac.menu.about"), action: #selector(AppDelegate.showAbout(_:)))]
        }
        builder.replaceChildren(ofMenu: .preferences) { _ in
            [UIKeyCommand(
                title: t("settings.label"), action: #selector(AppDelegate.showSettings(_:)),
                input: ",", modifierFlags: .command
            )]
        }

        let create = UIKeyCommand(
            title: t("native.mac.menu.newPlaylist"), action: #selector(AppDelegate.createPlaylist(_:)),
            input: "n", modifierFlags: .command
        )
        if #available(iOS 26, *) {
            builder.remove(menu: .newItem)
        } else {
            builder.remove(menu: .newScene)
        }
        let sync = inline([
            UICommand(title: t("settings.storage.sync.syncNow"), action: #selector(AppDelegate.syncNow(_:))),
            UICommand(title: t("settings.storage.sync.cancel"), action: #selector(AppDelegate.cancelSync(_:))),
        ])
        builder.insertChild(
            UIMenu(identifier: newItemIdentifier, options: .displayInline, children: [create, sync]),
            atStartOfMenu: .file
        )

        // View: where to go, then the player's pages.
        var view: [UIMenuElement] = []
        if UIDevice.current.userInterfaceIdiom == .pad {
            view.append(inline([
                UIKeyCommand(
                    title: sidebarTitle, action: #selector(AppDelegate.togglePadSidebar(_:)),
                    input: "s", modifierFlags: [.command, .control]
                ),
            ]))
        }
        view.append(inline([
            key("sidebar.home", #selector(AppDelegate.showHome(_:)), "1"),
            key("sidebar.library", #selector(AppDelegate.showLibrary(_:)), "2"),
            key("sidebar.miniSearch", #selector(AppDelegate.showSearch(_:)), "f"),
        ]))
        view.append(inline([key("navigation.back", #selector(AppDelegate.goBack(_:)), "[")]))
        view.append(inline([
            UIKeyCommand(
                title: nowPlayingTitle, action: #selector(MainShellController.toggleNowPlaying(_:)),
                input: "i", modifierFlags: [.command, .control]
            ),
            key("fullscreen.lyrics", #selector(MainShellController.toggleLyrics(_:)), "l", [.command, .alternate]),
            key("fullscreen.queue", #selector(MainShellController.toggleQueue(_:)), "u", [.command, .alternate]),
            UIKeyCommand(
                title: floatingLyricsTitle, action: #selector(AppDelegate.toggleFloatingLyrics(_:)),
                input: "l", modifierFlags: [.command, .shift]
            ),
        ]))
        let navigation = UIMenu(identifier: navigationIdentifier, options: .displayInline, children: view)
        if builder.menu(for: .sidebar) != nil {
            builder.replace(menu: .sidebar, with: navigation)
        } else {
            builder.insertChild(navigation, atStartOfMenu: .view)
        }

        let player = app.player
        let repeatModes: [(String, AudioRepeatMode)] = [
            ("native.mac.menu.repeatOff", .off), ("native.mac.menu.repeatAll", .all),
            ("native.mac.menu.repeatOne", .one),
        ]
        let repeatMenu = UIMenu(title: t("shortcuts.playback.repeat"), children: repeatModes.map { key, mode in
            UICommand(
                title: t(key), action: #selector(AppDelegate.setRepeatMode(_:)),
                propertyList: Self.repeatModeValue(mode)
            )
        })
        let sleepTimer = UIMenu(title: t("native.mac.menu.sleepTimer"), children: [
            inline(SleepTimerState.presetMinutes.map { minutes in
                UICommand(
                    title: t("native.mac.menu.sleepTimerMinutes", ["count": String(minutes)]),
                    action: #selector(AppDelegate.setSleepTimer(_:)), propertyList: minutes
                )
            } + [UICommand(
                title: t("native.mac.menu.sleepTimerEndOfSong"),
                action: #selector(AppDelegate.toggleSleepTimerEndOfSong(_:))
            )]),
            inline([UICommand(
                title: t("native.mac.menu.sleepTimerCancel"), action: #selector(AppDelegate.cancelSleepTimer(_:))
            )]),
        ])
        let playback = UIMenu(title: t("shortcuts.playback.label"), identifier: menuIdentifier, children: [
            inline([
                UIKeyCommand(
                    title: playTitle(isPlaying: player.isPlaying), action: #selector(AppDelegate.togglePlayPause(_:)),
                    input: " ", modifierFlags: []
                ),
                key("player.tooltips.next", #selector(AppDelegate.playNext(_:)), UIKeyCommand.inputRightArrow),
                key("player.tooltips.previous", #selector(AppDelegate.playPrevious(_:)), UIKeyCommand.inputLeftArrow),
            ]),
            inline([
                key(
                    "native.mac.menu.seekForward", #selector(AppDelegate.seekForward(_:)),
                    UIKeyCommand.inputRightArrow, [.command, .alternate]
                ),
                key(
                    "native.mac.menu.seekBackward", #selector(AppDelegate.seekBackward(_:)),
                    UIKeyCommand.inputLeftArrow, [.command, .alternate]
                ),
            ]),
            inline([
                key("native.mac.menu.increaseVolume", #selector(AppDelegate.raiseVolume(_:)), UIKeyCommand.inputUpArrow),
                key("native.mac.menu.decreaseVolume", #selector(AppDelegate.lowerVolume(_:)), UIKeyCommand.inputDownArrow),
            ]),
            inline([
                key("shortcuts.playback.shuffle", #selector(AppDelegate.toggleShuffle(_:)), "s"),
                repeatMenu,
                // Command-R steps through the repeat modes.
                UIKeyCommand(
                    title: t("shortcuts.playback.repeat"), action: #selector(AppDelegate.cycleRepeat(_:)),
                    input: "r", modifierFlags: .command, attributes: .hidden
                ),
            ]),
            inline([
                key("native.mac.menu.goToCurrentSong", #selector(AppDelegate.goToCurrentSong(_:)), "l"),
                UICommand(title: likeTitle, action: #selector(AppDelegate.toggleLike(_:))),
                sleepTimer,
            ]),
        ])
        builder.insertSibling(playback, afterMenu: .view)

        if UIDevice.current.userInterfaceIdiom == .pad {
            builder.insertChild(
                inline([UICommand(title: t("native.mac.menu.debug"), action: #selector(AppDelegate.showPlayerDebug(_:)))]),
                atEndOfMenu: .window
            )
        }

        builder.replaceChildren(ofMenu: .help) { _ in
            [UICommand(title: t("native.mac.menu.website"), action: #selector(AppDelegate.openRepository(_:)))]
        }
    }

    private func inline(_ children: [UIMenuElement]) -> UIMenu {
        UIMenu(options: .displayInline, children: children)
    }

    private func key(
        _ title: String, _ action: Selector, _ input: String,
        _ modifiers: UIKeyModifierFlags = .command
    ) -> UIKeyCommand {
        UIKeyCommand(title: t(title), action: action, input: input, modifierFlags: modifiers)
    }

    private static func repeatModeValue(_ mode: AudioRepeatMode) -> String {
        switch mode {
        case .off: "off"
        case .all: "all"
        case .one: "one"
        }
    }

    // MARK: State

    /// Whether the command for `action` can run now; nil for actions that
    /// are not the app's commands.
    func isEnabled(_ action: Selector) -> Bool? {
        guard app != nil else { return nil }
        let player = app.player
        let hasMedia = isSignedIn && player.hasMedia
        switch action {
        case #selector(AppDelegate.showAbout(_:)), #selector(AppDelegate.showSettings(_:)),
             #selector(AppDelegate.createPlaylist(_:)), #selector(AppDelegate.togglePadSidebar(_:)),
             #selector(AppDelegate.showHome(_:)), #selector(AppDelegate.showLibrary(_:)),
             #selector(AppDelegate.showSearch(_:)), #selector(AppDelegate.raiseVolume(_:)),
             #selector(AppDelegate.lowerVolume(_:)):
            return isSignedIn
        case #selector(AppDelegate.goBack(_:)):
            return isSignedIn && !router.isNowPlayingPresented && !router.currentPath.isEmpty
        case #selector(AppDelegate.togglePlayPause(_:)), #selector(AppDelegate.playPrevious(_:)),
             #selector(AppDelegate.playNext(_:)), #selector(AppDelegate.setSleepTimer(_:)),
             #selector(AppDelegate.toggleSleepTimerEndOfSong(_:)):
            return hasMedia
        case #selector(AppDelegate.seekForward(_:)), #selector(AppDelegate.seekBackward(_:)):
            return hasMedia && !player.isRadio && player.clock.duration > 0
        case #selector(AppDelegate.toggleShuffle(_:)), #selector(AppDelegate.setRepeatMode(_:)),
             #selector(AppDelegate.cycleRepeat(_:)):
            return hasMedia && !player.isRadio
        case #selector(AppDelegate.toggleFloatingLyrics(_:)):
            return AppDelegate.shared.floatingLyrics.isOpen || (hasMedia && FloatingLyricsController.isSupported)
        case #selector(AppDelegate.goToCurrentSong(_:)):
            return isSignedIn && player.currentSong?.albumId != nil
        case #selector(AppDelegate.toggleLike(_:)):
            // A Companion preview is not a library song: it has no favorite.
            return isSignedIn && player.currentSong.map { !$0.isCompanionPreview } ?? false
        case #selector(AppDelegate.cancelSleepTimer(_:)):
            return player.sleepTimer.isActive
        case #selector(AppDelegate.syncNow(_:)):
            return isSignedIn && !app.sync.isSyncing && app.network.isOnline
        case #selector(AppDelegate.cancelSync(_:)):
            return app.sync.isSyncing
        case #selector(AppDelegate.showPlayerDebug(_:)), #selector(AppDelegate.openRepository(_:)):
            return true
        default:
            return nil
        }
    }

    func validate(_ command: UICommand) {
        guard app != nil else { return }
        let player = app.player
        switch command.action {
        case #selector(AppDelegate.togglePadSidebar(_:)):
            command.title = sidebarTitle
        case #selector(AppDelegate.toggleFloatingLyrics(_:)):
            command.title = floatingLyricsTitle
        case #selector(AppDelegate.togglePlayPause(_:)):
            command.title = playTitle(isPlaying: player.isPlaying)
        case #selector(AppDelegate.toggleShuffle(_:)):
            command.state = player.isShuffleActive ? .on : .off
        case #selector(AppDelegate.setRepeatMode(_:)):
            let isCurrent = command.propertyList as? String == Self.repeatModeValue(player.repeatMode)
            command.state = isCurrent ? .on : .off
        case #selector(AppDelegate.toggleLike(_:)):
            command.title = likeTitle
        case #selector(AppDelegate.toggleSleepTimerEndOfSong(_:)):
            command.state = player.sleepTimer == .endOfTrack ? .on : .off
        default:
            break
        }
    }

    func perform(_ action: Selector, sender: Any? = nil) {
        guard isEnabled(action) == true else { return }
        let player = app.player
        switch action {
        case #selector(AppDelegate.showAbout(_:)): router.openSettings(.about)
        case #selector(AppDelegate.showSettings(_:)): router.openSettings()
        case #selector(AppDelegate.createPlaylist(_:)): router.present(.createPlaylist(songs: []))
        case #selector(AppDelegate.togglePadSidebar(_:)):
            NotificationCenter.default.post(name: .togglePadSidebar, object: nil)
        case #selector(AppDelegate.showHome(_:)): router.select(.home)
        case #selector(AppDelegate.showLibrary(_:)): router.select(.library)
        case #selector(AppDelegate.showSearch(_:)): router.select(.search)
        case #selector(AppDelegate.goBack(_:)):
            router.popPath(of: router.selectedTab, toDepth: router.currentPath.count - 1)
        case #selector(AppDelegate.showPlayerDebug(_:)):
            NotificationCenter.default.post(name: .openDebugPanel, object: nil)
        case #selector(AppDelegate.toggleFloatingLyrics(_:)): AppDelegate.shared.floatingLyrics.toggle()
        case #selector(AppDelegate.togglePlayPause(_:)): player.togglePlayPause()
        case #selector(AppDelegate.playPrevious(_:)): player.previous()
        case #selector(AppDelegate.playNext(_:)): player.next()
        case #selector(AppDelegate.seekForward(_:)): seek(by: Self.seekStep)
        case #selector(AppDelegate.seekBackward(_:)): seek(by: -Self.seekStep)
        case #selector(AppDelegate.toggleShuffle(_:)): player.toggleShuffle()
        case #selector(AppDelegate.cycleRepeat(_:)): player.cycleRepeat()
        case #selector(AppDelegate.setRepeatMode(_:)):
            let value = (sender as? UICommand)?.propertyList as? String
            guard let mode = [AudioRepeatMode.off, .all, .one].first(where: { Self.repeatModeValue($0) == value })
            else { return }
            player.setRepeatMode(mode)
        case #selector(AppDelegate.raiseVolume(_:)): player.setVolume(min(1, player.volume + Self.volumeStep))
        case #selector(AppDelegate.lowerVolume(_:)): player.setVolume(max(0, player.volume - Self.volumeStep))
        case #selector(AppDelegate.goToCurrentSong(_:)):
            guard let albumId = player.currentSong?.albumId else { return }
            router.navigate(to: .album(id: albumId, preview: nil))
        case #selector(AppDelegate.toggleLike(_:)):
            Task { await player.toggleFavoriteCurrent() }
        case #selector(AppDelegate.setSleepTimer(_:)):
            guard let minutes = (sender as? UICommand)?.propertyList as? Int else { return }
            player.setSleepTimer(minutes: minutes)
        case #selector(AppDelegate.toggleSleepTimerEndOfSong(_:)):
            if player.sleepTimer == .endOfTrack {
                player.cancelSleepTimer()
            } else {
                player.setSleepTimerEndOfTrack()
            }
        case #selector(AppDelegate.cancelSleepTimer(_:)): player.cancelSleepTimer()
        case #selector(AppDelegate.syncNow(_:)): app.sync.syncNow()
        case #selector(AppDelegate.cancelSync(_:)): app.sync.cancel()
        case #selector(AppDelegate.openRepository(_:)): UIApplication.shared.open(AppInfo.repositoryURL)
        default: break
        }
    }

    private func seek(by seconds: TimeInterval) {
        let player = app.player
        let clock = player.clock
        player.seek(to: min(max(clock.position() + seconds, 0), clock.duration))
    }

    private var likeTitle: String {
        t(isCurrentSongFavorite ? "options.unlike" : "options.like")
    }

    private var nowPlayingTitle: String {
        t(router.isNowPlayingPresented ? "native.mac.player.hideNowPlaying" : "native.mac.player.showNowPlaying")
    }

    private var floatingLyricsTitle: String {
        t(AppDelegate.shared.floatingLyrics.isOpen ? "native.floatingLyrics.hide" : "native.floatingLyrics.show")
    }

    private var sidebarTitle: String {
        router.isSidebarShown ? t("sidebar.collapse") : t("sidebar.expand")
    }

    private func playTitle(isPlaying: Bool) -> String {
        isPlaying ? t("player.tooltips.pause") : t("player.tooltips.play")
    }
}
