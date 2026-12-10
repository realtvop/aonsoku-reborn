import AonsokuKit
import UIKit

extension Notification.Name {
    /// Shows or hides the iPad sidebar (View ▸ Show Sidebar).
    static let togglePadSidebar = Notification.Name("github.realtvop.aonsoku.togglePadSidebar")
    /// Opens the native player debug panel (shake, or the menu).
    static let openDebugPanel = Notification.Name("github.realtvop.aonsoku.openDebugPanel")
}

/// The menu bar and hardware keyboard shortcuts on iPadOS (and the keyboard
/// shortcuts on iPhone). The app delegate, the end of every responder
/// chain, carries the actions; this builds the menus, says which commands
/// are enabled and keeps their titles and checkmarks current.
@MainActor
final class AppCommandsState {
    private static let volumeStep: Double = 0.05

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
            let player = self.app.player
            _ = (isSignedIn, player.hasMedia, player.isRadio, player.isPlaying, player.isShuffleActive)
            _ = (player.repeatMode, self.router.isSidebarShown)
            UIMenuSystem.main.setNeedsRevalidate()
        }
        .store(in: observationBag)
    }

    private let observationBag = ObservationBag()

    private var isSignedIn: Bool {
        app.session.isSignedIn && !app.isAwaitingAccountDecision
    }

    private func t(_ key: String) -> String {
        app.localizer.t(key)
    }

    // MARK: Building

    func build(with builder: UIMenuBuilder) {
        guard app != nil else { return }
        builder.replaceChildren(ofMenu: .about) { _ in
            [UICommand(title: t("menu.about"), action: #selector(AppDelegate.showAbout(_:)))]
        }
        builder.replaceChildren(ofMenu: .preferences) { _ in
            [UIKeyCommand(
                title: t("settings.label"), action: #selector(AppDelegate.showSettings(_:)),
                input: ",", modifierFlags: .command
            )]
        }

        let create = UIKeyCommand(
            title: t("options.playlist.create"), action: #selector(AppDelegate.createPlaylist(_:)),
            input: "n", modifierFlags: .command
        )
        if #available(iOS 26, *) {
            builder.remove(menu: .newItem)
        } else {
            builder.remove(menu: .newScene)
        }
        builder.insertChild(
            UIMenu(identifier: newItemIdentifier, options: .displayInline, children: [create]),
            atStartOfMenu: .file
        )

        var sidebar: [UIMenuElement] = []
        if UIDevice.current.userInterfaceIdiom == .pad {
            sidebar.append(UIMenu(options: .displayInline, children: [
                UIKeyCommand(
                    title: sidebarTitle, action: #selector(AppDelegate.togglePadSidebar(_:)),
                    input: "s", modifierFlags: [.command, .alternate]
                ),
            ]))
        }
        sidebar.append(UIMenu(options: .displayInline, children: [
            UIKeyCommand(
                title: t("sidebar.home"), action: #selector(AppDelegate.showHome(_:)),
                input: "1", modifierFlags: .command
            ),
            UIKeyCommand(
                title: t("sidebar.library"), action: #selector(AppDelegate.showLibrary(_:)),
                input: "2", modifierFlags: .command
            ),
            UIKeyCommand(
                title: t("sidebar.miniSearch"), action: #selector(AppDelegate.showSearch(_:)),
                input: "f", modifierFlags: .command
            ),
        ]))
        let navigation = UIMenu(identifier: navigationIdentifier, options: .displayInline, children: sidebar)
        if builder.menu(for: .sidebar) != nil {
            builder.replace(menu: .sidebar, with: navigation)
        } else {
            builder.insertChild(navigation, atStartOfMenu: .view)
        }

        let player = app.player
        let playback = UIMenu(title: t("shortcuts.playback.label"), identifier: menuIdentifier, children: [
            UIMenu(options: .displayInline, children: [
                UIKeyCommand(
                    title: playTitle(isPlaying: player.isPlaying), action: #selector(AppDelegate.togglePlayPause(_:)),
                    input: " ", modifierFlags: []
                ),
                UIKeyCommand(
                    title: t("shortcuts.playback.previous"), action: #selector(AppDelegate.playPrevious(_:)),
                    input: UIKeyCommand.inputLeftArrow, modifierFlags: .command
                ),
                UIKeyCommand(
                    title: t("shortcuts.playback.next"), action: #selector(AppDelegate.playNext(_:)),
                    input: UIKeyCommand.inputRightArrow, modifierFlags: .command
                ),
            ]),
            UIMenu(options: .displayInline, children: [
                UIKeyCommand(
                    title: t("shortcuts.playback.shuffle"), action: #selector(AppDelegate.toggleShuffle(_:)),
                    input: "s", modifierFlags: .command
                ),
                UIKeyCommand(
                    title: repeatTitle(for: player.repeatMode), action: #selector(AppDelegate.cycleRepeat(_:)),
                    input: "r", modifierFlags: .command
                ),
            ]),
            UIMenu(options: .displayInline, children: [
                UIKeyCommand(
                    title: t("shortcuts.playback.raiseVolume"), action: #selector(AppDelegate.raiseVolume(_:)),
                    input: UIKeyCommand.inputUpArrow, modifierFlags: .command
                ),
                UIKeyCommand(
                    title: t("shortcuts.playback.lowerVolume"), action: #selector(AppDelegate.lowerVolume(_:)),
                    input: UIKeyCommand.inputDownArrow, modifierFlags: .command
                ),
            ]),
        ])
        builder.insertSibling(playback, afterMenu: .view)

        // Native Player Debug sits in Help, as on the Mac, and takes no
        // shortcut: iPadOS keeps ⌥⌘D for the Dock.
        builder.replaceChildren(ofMenu: .help) { _ in
            [
                UICommand(title: "GitHub", action: #selector(AppDelegate.openRepository(_:))),
                UIMenu(options: .displayInline, children: [
                    UICommand(title: "Native Player Debug…", action: #selector(AppDelegate.showPlayerDebug(_:))),
                ]),
            ]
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
        case #selector(AppDelegate.togglePlayPause(_:)), #selector(AppDelegate.playPrevious(_:)),
             #selector(AppDelegate.playNext(_:)):
            return hasMedia
        case #selector(AppDelegate.toggleShuffle(_:)), #selector(AppDelegate.cycleRepeat(_:)):
            return hasMedia && !player.isRadio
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
        case #selector(AppDelegate.togglePlayPause(_:)):
            command.title = playTitle(isPlaying: player.isPlaying)
        case #selector(AppDelegate.toggleShuffle(_:)):
            command.state = player.isShuffleActive ? .on : .off
        case #selector(AppDelegate.cycleRepeat(_:)):
            command.title = repeatTitle(for: player.repeatMode)
        default:
            break
        }
    }

    func perform(_ action: Selector) {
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
        case #selector(AppDelegate.showPlayerDebug(_:)):
            NotificationCenter.default.post(name: .openDebugPanel, object: nil)
        case #selector(AppDelegate.togglePlayPause(_:)): player.togglePlayPause()
        case #selector(AppDelegate.playPrevious(_:)): player.previous()
        case #selector(AppDelegate.playNext(_:)): player.next()
        case #selector(AppDelegate.toggleShuffle(_:)): player.toggleShuffle()
        case #selector(AppDelegate.cycleRepeat(_:)): player.cycleRepeat()
        case #selector(AppDelegate.raiseVolume(_:)): player.setVolume(min(1, player.volume + Self.volumeStep))
        case #selector(AppDelegate.lowerVolume(_:)): player.setVolume(max(0, player.volume - Self.volumeStep))
        case #selector(AppDelegate.openRepository(_:)): UIApplication.shared.open(AppInfo.repositoryURL)
        default: break
        }
    }

    private var sidebarTitle: String {
        router.isSidebarShown ? t("sidebar.collapse") : t("sidebar.expand")
    }

    private func playTitle(isPlaying: Bool) -> String {
        isPlaying ? t("player.tooltips.pause") : t("player.tooltips.play")
    }

    private func repeatTitle(for mode: AudioRepeatMode) -> String {
        switch mode {
        case .off: t("player.tooltips.repeat.enable")
        case .all: t("player.tooltips.repeat.enableOne")
        case .one: t("player.tooltips.repeat.disable")
        }
    }
}
