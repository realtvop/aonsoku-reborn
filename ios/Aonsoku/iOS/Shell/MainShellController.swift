import AonsokuKit
import SwiftUI
import UIKit

/// What the legacy shells (before iOS 26) show, read from the stores on
/// each update.
struct LegacyShellConfiguration {
    let selectedTab: AppTab
    let libraryLayout: ContentSettings
    let playlists: [Playlist]
    let showsDiscovery: Bool
    let language: AppLanguage
    let hasBottomInset: Bool
    let sidebarLayoutRevision: Int
}

/// A shell before iOS 26.
@MainActor
protocol LegacyShell: AnyObject {
    var controller: UIViewController { get }
    var onNeedsUpdate: (() -> Void)? { get set }
    func update(from configuration: LegacyShellConfiguration)
}

/// The signed-in interface: a shell of tabs or, before iOS 26 on an iPad in
/// a regular window, a split view with a sidebar; and the player over it.
/// Each tab keeps its own stack, which follows the router's path for it.
final class MainShellController: UIViewController {
    private let environment: ShellEnvironment
    private var context: AppContext { environment.context }
    private var router: Router { environment.router }

    private var shell: UIViewController?
    /// iOS 26 and later.
    private var tabShell: AnyObject?
    /// Before iOS 26.
    private var legacyShell: LegacyShell?
    private var legacyShellIsSplit = false
    private let player: NowPlayingContainerController
    private var lastSizeClass: UIUserInterfaceSizeClass?
    private var lastPlaybackStarts: Int?
    private var lastCompanionConfigured: Bool?
    private var isPresentingNowPlaying = false

    init(context: AppContext) {
        let environment = ShellEnvironment(context: context)
        self.environment = environment
        player = NowPlayingContainerController(context: context, state: environment.nowPlaying)
        super.init(nibName: nil, bundle: nil)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    private var isPad: Bool { UIDevice.current.userInterfaceIdiom == .pad }

    private var sizeClass: UIUserInterfaceSizeClass {
        // A large iPhone on its side is regular width, but keeps its shell.
        if !isPad, traitCollection.verticalSizeClass == .compact { return .compact }
        let sizeClass = traitCollection.horizontalSizeClass
        return sizeClass == .unspecified ? (view.bounds.width >= 700 ? .regular : .compact) : sizeClass
    }

    /// iPad in a regular window floats its own player bar over the content
    /// column, as Apple Music does, instead of the mini player.
    private var usesPadBar: Bool { isPad && sizeClass == .regular }

    override func viewDidLoad() {
        super.viewDidLoad()
        view.backgroundColor = .theme(.page)
        lastSizeClass = sizeClass
        sizeClassDidChange()
        installShell()

        addChild(player)
        player.view.frame = view.bounds
        player.view.autoresizingMask = [.flexibleWidth, .flexibleHeight]
        view.addSubview(player.view)
        player.didMove(toParent: self)

        let playlists = context.playlists
        Task { await playlists.loadIfNeeded() }
        observe { [weak self] in self?.followStores() }
        // A link's push and a Back button's pop start with the tap.
        router.addPathFollower { [weak self] in
            guard let self else { return false }
            NavigationSignposts.measure("Shell follows the tap") { self.updateShell() }
            return true
        }
    }

    override func viewWillLayoutSubviews() {
        super.viewWillLayoutSubviews()
        let sizeClass = sizeClass
        guard sizeClass != lastSizeClass else { return }
        lastSizeClass = sizeClass
        sizeClassDidChange()
        installShell()
        followStores()
    }

    override func viewDidLayoutSubviews() {
        super.viewDidLayoutSubviews()
        guard #available(iOS 26, macOS 26, *), isPad, let window = view.window else { return }
        // Read the window-wide region, before the tab shell adds its sidebar inset.
        let insets = view.edgeInsets(for: .safeArea(cornerAdaptation: .horizontal))
        let region = view.convert(view.bounds.inset(by: insets), to: window)
        let edges = region.minX...region.maxX
        if environment.padChrome.titleSafeEdges != edges {
            environment.padChrome.titleSafeEdges = edges
        }
    }

    override func viewWillAppear(_ animated: Bool) {
        super.viewWillAppear(animated)
        // The window's phase so far; the scene reports its changes.
        let phase: ScenePhase = switch view.window?.windowScene?.activationState {
        case .foregroundActive: .active
        case .background: .background
        default: .inactive
        }
        sceneDidChange(to: phase)
    }

    /// The shell under the open player stays the iPhone's while the phone is
    /// on its side, where large ones report a regular width.
    override func willTransition(
        to newCollection: UITraitCollection, with coordinator: UIViewControllerTransitionCoordinator
    ) {
        if !isPad {
            if newCollection.verticalSizeClass == .compact {
                setShellIsCompact(true)
            } else {
                coordinator.animate(alongsideTransition: nil) { [weak self] _ in
                    guard let self, self.traitCollection.verticalSizeClass != .compact else { return }
                    self.setShellIsCompact(false)
                }
            }
        }
        super.willTransition(to: newCollection, with: coordinator)
    }

    private func setShellIsCompact(_ isCompact: Bool) {
        guard let shell else { return }
        if #available(iOS 17, *) {
            if isCompact {
                shell.traitOverrides.horizontalSizeClass = .compact
            } else {
                shell.traitOverrides.remove(UITraitHorizontalSizeClass.self)
            }
        } else {
            setOverrideTraitCollection(
                isCompact ? UITraitCollection(horizontalSizeClass: .compact) : nil, forChild: shell
            )
        }
    }

    override func viewSafeAreaInsetsDidChange() {
        super.viewSafeAreaInsetsDidChange()
        let windowState = environment.windowState
        let hasBottomInset = view.safeAreaInsets.bottom > 0
        guard windowState.scenePhase != .background, windowState.hasBottomInset != hasBottomInset else { return }
        windowState.hasBottomInset = hasBottomInset
    }

    /// The open player's light status bar, otherwise the shell's.
    override var childForStatusBarStyle: UIViewController? { isPresentingNowPlaying ? player : shell }
    override var childForStatusBarHidden: UIViewController? { shell }
    override var childForHomeIndicatorAutoHidden: UIViewController? { shell }

    /// The window became active, inactive or went to the background.
    func sceneDidChange(to phase: ScenePhase) {
        if environment.windowState.scenePhase != phase {
            environment.windowState.scenePhase = phase
        }
    }

    // MARK: Size classes

    private func sizeClassDidChange() {
        guard isPad else { return }
        let padChrome = environment.padChrome
        if sizeClass == .compact {
            // The tab bar before iOS 26 has no Discovery tab.
            let hasDiscoveryTab = if #available(iOS 26, *) { true } else { false }
            router.adaptSelectionForCompact(
                preferences: context.services.preferences, hasDiscoveryTab: hasDiscoveryTab
            )
        }
        // The tab shell publishes its own layout on iOS 26.
        if #available(iOS 26, *) { return }
        let isPadRegular = sizeClass == .regular
        if padChrome.isPadRegular != isPadRegular { padChrome.isPadRegular = isPadRegular }
        if !isPadRegular {
            if padChrome.isSidebarShown { padChrome.isSidebarShown = false }
            if router.isSidebarShown { router.isSidebarShown = false }
        }
    }

    // MARK: Shells

    /// Shows the shell for this system and window: the tab shell from
    /// iOS 26, before it the split view in a regular iPad window and the
    /// tab bar elsewhere.
    private func installShell() {
        let next: UIViewController
        if #available(iOS 26, *) {
            guard tabShell == nil else { return }
            let tabShell = TabShellController(environment: environment, configuration: tabConfiguration())
            tabShell.onNeedsUpdate = { [weak self] in self?.updateShell() }
            self.tabShell = tabShell
            next = tabShell.controller
        } else {
            let wantsSplit = usesPadBar
            if legacyShell != nil, legacyShellIsSplit == wantsSplit { return }
            let legacy: LegacyShell = wantsSplit
                ? LegacySplitShell(environment: environment)
                : LegacyTabShell(environment: environment)
            legacy.onNeedsUpdate = { [weak self] in self?.updateShell() }
            legacyShell = legacy
            legacyShellIsSplit = wantsSplit
            next = legacy.controller
        }
        if let shell {
            shell.willMove(toParent: nil)
            shell.view.removeFromSuperview()
            shell.removeFromParent()
        }
        shell = next
        addChild(next)
        next.view.isUserInteractionEnabled = !isPresentingNowPlaying
        next.view.accessibilityElementsHidden = isPresentingNowPlaying
        next.view.frame = view.bounds
        next.view.autoresizingMask = [.flexibleWidth, .flexibleHeight]
        if player.isViewLoaded, player.view.superview === view {
            view.insertSubview(next.view, belowSubview: player.view)
        } else {
            view.addSubview(next.view)
        }
        next.didMove(toParent: self)
        setNeedsStatusBarAppearanceUpdate()
    }

    /// Follows the stores: the shell and what the window does for it.
    private func followStores() {
        let settings = context.settings.settings
        let companionConfigured = context.companion.isConfigured
        router.sidebarDestinations = sidebarDestinations(settings: settings, showsDiscovery: companionConfigured)

        // Discovery leaves the sidebar with its server.
        if let last = lastCompanionConfigured, last, !companionConfigured, router.selectedTab == .discovery {
            router.select(.home)
        }
        lastCompanionConfigured = companionConfigured

        let starts = context.player.playbackStarts
        if let last = lastPlaybackStarts, last != starts,
           settings.playback.autoOpenNowPlaying, router.topLayer == .root {
            router.presentNowPlaying()
        }
        lastPlaybackStarts = starts

        // Now Playing covers the shell: it takes no touches and hides from
        // VoiceOver.
        let presented = router.isNowPlayingPresented
        if presented != isPresentingNowPlaying {
            isPresentingNowPlaying = presented
            shell?.view.isUserInteractionEnabled = !presented
            shell?.view.accessibilityElementsHidden = presented
            setNeedsStatusBarAppearanceUpdate()
        }
        NavigationSignposts.measure("Shell follows the stores") { updateShell() }
    }

    /// Library categories a link opens as their sidebar tab. Playlist links
    /// and categories the user hid push onto the current stack instead.
    private func sidebarDestinations(settings: AppSettings, showsDiscovery: Bool) -> Set<AppTab> {
        guard usesPadBar else { return [] }
        var destinations = Set(settings.content.visibleLibraryCategories.map(\.tab))
        if showsDiscovery { destinations.insert(.discovery) }
        return destinations
    }

    private func updateShell() {
        if #available(iOS 26, *), let tabShell = tabShell as? TabShellController {
            tabShell.update(from: tabConfiguration())
        } else if let legacyShell {
            let settings = context.settings.settings
            legacyShell.update(from: LegacyShellConfiguration(
                selectedTab: router.selectedTab,
                libraryLayout: settings.content,
                playlists: sidebarPlaylists,
                showsDiscovery: context.companion.isConfigured,
                language: context.t.language,
                hasBottomInset: environment.windowState.hasBottomInset,
                sidebarLayoutRevision: environment.padChrome.sidebarLayoutRevision
            ))
        }
    }

    @available(iOS 26, *)
    private func tabConfiguration() -> TabShellConfiguration {
        let padChrome = environment.padChrome
        return TabShellConfiguration(
            selectedTab: router.selectedTab,
            currentPageTitle: currentPageTitle,
            isCompact: sizeClass == .compact,
            usesPadBar: usesPadBar,
            libraryLayout: context.settings.settings.content,
            playlists: sidebarPlaylists,
            showsDiscovery: context.companion.isConfigured,
            language: context.t.language,
            hasBottomInset: environment.windowState.hasBottomInset,
            sidebarLayoutRevision: padChrome.sidebarLayoutRevision
        )
    }

    private var sidebarPlaylists: [Playlist] {
        [Playlist.favoritesSummary(favorites: context.favorites, t: context.t)] + context.playlists.playlists
    }

    /// The top bar's title tab: the page open on the selected tab.
    private var currentPageTitle: String? {
        guard usesPadBar, let route = router.currentPath.last else { return nil }
        return environment.padChrome.pageTitle(for: route) ?? route.padPageTitle(context.t, playlists: sidebarPlaylists)
    }

    // MARK: Menu commands

    // The View menu's Now Playing, Lyrics and Queue (`AppCommandsState`):
    // they act on this window's player.

    @objc func toggleNowPlaying(_ sender: Any?) {
        if router.isNowPlayingPresented {
            router.isNowPlayingPresented = false
        } else {
            router.presentNowPlaying()
        }
    }

    @objc func toggleLyrics(_ sender: Any?) { togglePanel(.lyrics) }
    @objc func toggleQueue(_ sender: Any?) { togglePanel(.queue) }

    /// Shows `target` in Now Playing; switched off, returns to the cover.
    private func togglePanel(_ target: NowPlayingPanel) {
        let state = environment.nowPlaying
        if router.isNowPlayingPresented, state.panel == target {
            state.select(nil)
            return
        }
        state.select(target)
        router.presentNowPlaying()
    }

    override func canPerformAction(_ action: Selector, withSender sender: Any?) -> Bool {
        let player = context.player
        switch action {
        case #selector(toggleNowPlaying(_:)):
            return player.hasMedia || router.isNowPlayingPresented
        case #selector(toggleLyrics(_:)), #selector(toggleQueue(_:)):
            return player.hasMedia && !player.isRadio
        default:
            return super.canPerformAction(action, withSender: sender)
        }
    }

    override func validate(_ command: UICommand) {
        super.validate(command)
        let isPresented = router.isNowPlayingPresented
        let panel = environment.nowPlaying.panel
        switch command.action {
        case #selector(toggleNowPlaying(_:)):
            command.title = context.t(isPresented ? "native.mac.player.hideNowPlaying" : "native.mac.player.showNowPlaying")
        case #selector(toggleLyrics(_:)):
            command.state = isPresented && panel == .lyrics ? .on : .off
        case #selector(toggleQueue(_:)):
            command.state = isPresented && panel == .queue ? .on : .off
        default:
            break
        }
    }
}
