import AonsokuKit
import AppKit
import SwiftUI

/// The signed-in Mac window, laid out as a landscape iPad: the sidebar, each
/// section's own stack with Back in its page's top bar, and the player bar
/// floating over the content, which opens into the full-window player.
final class MacShellController: NSViewController, MacWindowChrome {
    /// Where the selected section is saved, restored as the shell opens.
    static let sectionStorageKey = "mac.sidebar.section"

    private let shell: MacShellEnvironment
    private let split: MacSplitController
    private let sidebar: MacSidebarController
    private let detail: MacDetailController
    private let player: MacPlayerView
    private let shellToolbar: MacShellToolbar
    private let fullScreenTitlebar = MacFullScreenTitlebar()
    /// Over Now Playing, the chevron that closes it.
    private let closeBar: MacCloseBarHost
    private var context: AppContext { shell.context }
    private weak var coveredResponder: NSView?
    private var playbackStarts: Int?
    private var wasCovered = false
    private var windowObservers: [NSObjectProtocol] = []

    init(context: AppContext, presentation: NowPlayingState) {
        let shell = MacShellEnvironment(
            context: context,
            presentation: presentation,
            chrome: PadNavigationChromeState()
        )
        self.shell = shell
        if let stored = UserDefaults.standard.string(forKey: Self.sectionStorageKey),
           let section = SidebarSection(storageKey: stored) {
            context.router.section = section
        }
        sidebar = MacSidebarController(context: context)
        detail = MacDetailController(shell: shell)
        split = MacSplitController(sidebar: sidebar, detail: detail)
        player = MacPlayerView(shell: shell)
        shellToolbar = MacShellToolbar(splitView: split.splitView)
        closeBar = MacCloseBarHost(rootView: AnyView(shell.hosted(MacCloseNowPlayingBar())))
        closeBar.sceneBridgingOptions = []
        super.init(nibName: nil, bundle: nil)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) is not supported")
    }

    override func loadView() {
        let view = MacShellRootView(frame: NSRect(origin: .zero, size: MacMainWindowController.defaultSize))
        addChild(split)
        split.view.frame = view.bounds
        split.view.autoresizingMask = [.width, .height]
        view.addSubview(split.view)
        player.frame = view.bounds
        player.autoresizingMask = [.width, .height]
        view.addSubview(player)
        view.player = player
        closeBar.frame = view.bounds
        closeBar.autoresizingMask = [.width, .height]
        view.addSubview(closeBar)
        self.view = view
    }

    override func viewDidLoad() {
        super.viewDidLoad()
        let context = context
        let router = context.router
        observe { [weak self] in
            let section = router.section
            DispatchQueue.main.async { [weak self] in
                guard self != nil else { return }
                UserDefaults.standard.set(section.storageKey, forKey: Self.sectionStorageKey)
            }
        }
        observe { [weak self] in
            let ids = context.playlists.playlists.map(\.id)
            let isLoaded = context.playlists.phase == .loaded
            DispatchQueue.main.async { [weak self] in
                guard self != nil else { return }
                // A playlist deleted from its own page leaves its section.
                if case let .playlist(id) = peek({ router.section }), id != Playlist.favoritesID,
                   isLoaded, !ids.contains(id) {
                    router.select(section: .home)
                }
            }
        }
        observe { [weak self] in
            let starts = context.player.playbackStarts
            DispatchQueue.main.async { [weak self] in self?.playbackStarted(starts) }
        }
        observe { [weak self] in
            let isCovered = router.isNowPlayingPresented
            DispatchQueue.main.async { [weak self] in self?.coverChanged(isCovered) }
        }
        observe {
            let items = context.pinned.items
            Task { _ = items; await context.pinned.refresh() }
        }
        detail.onColumnMove = { [weak self] in self?.publishPlacement() }
    }

    override func viewDidAppear() {
        super.viewDidAppear()
        guard let window = view.window else { return }
        let playlists = context.playlists
        Task { await playlists.loadIfNeeded() }
        fullScreenTitlebar.controls.controlledWindow = window
        (window as? MacMainWindow)?.cancelHandler = { [weak self] in self?.cancelOperation() ?? false }
        publishPlacement()
        guard windowObservers.isEmpty else { return }
        let center = NotificationCenter.default
        for name in [NSWindow.didResizeNotification, NSWindow.didEndLiveResizeNotification] {
            windowObservers.append(center.addObserver(forName: name, object: window, queue: .main) { [weak self] _ in
                MainActor.assumeIsolated { self?.publishPlacement() }
            })
        }
    }

    override func viewWillDisappear() {
        super.viewWillDisappear()
        windowObservers.forEach(NotificationCenter.default.removeObserver)
        windowObservers.removeAll()
        if let window = view.window {
            (window as? MacMainWindow)?.cancelHandler = nil
            MacTitlebarPassThrough.set(nil, for: window)
            fullScreenTitlebar.update(window, isFullScreen: false)
        }
        shell.presentation.dock = nil
        shell.presentation.panel = nil
    }

    override func viewDidLayout() {
        super.viewDidLayout()
        publishPlacement()
    }

    // MARK: Window chrome

    var windowToolbar: NSToolbar { shellToolbar.toolbar }

    func windowDidChangeFullScreen(_ window: NSWindow) {
        let isFullScreen = window.styleMask.contains(.fullScreen)
        if !window.titlebarAppearsTransparent { window.titlebarAppearsTransparent = true }
        MacTitlebarPassThrough.set({ [weak self] point in self?.stripPassesThrough(at: point) ?? false }, for: window)
        fullScreenTitlebar.update(window, isFullScreen: isFullScreen)
        if !isFullScreen { fullScreenTitlebar.controls.windowDidExitFullScreen(window) }
    }

    /// The strip over the detail column is its page's top bar, and the
    /// whole strip is Now Playing's while it covers the window; over the
    /// sidebar the titlebar moves and zooms the window.
    private func stripPassesThrough(at point: NSPoint) -> Bool {
        wasCovered || point.x >= detail.view.convert(detail.view.bounds, to: nil).minX
    }

    // MARK: Player

    /// The floating bar sits in the detail column, over the window's bottom
    /// edge (`MacPlayerBarPlacement`).
    private func publishPlacement() {
        guard view.window != nil, player.bounds.width > 0 else { return }
        let leading = detail.view.convert(detail.view.bounds, to: player).minX
        guard let frame = MacPlayerBarPlacement.frame(in: player.bounds, columnLeading: leading) else { return }
        let dock = PlayerDockLayout(frame: frame)
        let presentation = shell.presentation
        if peek({ presentation.dock }) != dock { presentation.dock = dock }
    }

    private func playbackStarted(_ starts: Int) {
        defer { playbackStarts = starts }
        guard let previous = playbackStarts, previous != starts else { return }
        let context = context
        let opens = peek { context.settings.settings.playback.autoOpenNowPlaying && context.router.topLayer == .root }
        if opens { context.router.presentNowPlaying() }
    }

    /// The covered page's fields and lists give up the keyboard, and the one
    /// that had it takes it back when the page shows.
    private func coverChanged(_ isCovered: Bool) {
        guard isCovered != wasCovered, let window = view.window else { return }
        wasCovered = isCovered
        (view as? MacShellRootView)?.isCovered = isCovered
        closeBar.isCovered = isCovered
        if isCovered {
            coveredResponder = Self.view(holding: window)
            window.makeFirstResponder(nil)
        } else if let responder = coveredResponder, responder.window === window,
                  !responder.isHiddenOrHasHiddenAncestor {
            window.makeFirstResponder(responder)
        }
    }

    /// The view holding `window`'s keyboard: a text field rather than the
    /// window's shared field editor that edits it.
    private static func view(holding window: NSWindow) -> NSView? {
        let responder = window.firstResponder
        if let editor = responder as? NSText, editor.isFieldEditor {
            return editor.delegate as? NSView
        }
        return (responder as? NSView).flatMap { $0.window === window ? $0 : nil }
    }

    /// Esc closes Now Playing, unless a sheet or a text field takes it.
    private func cancelOperation() -> Bool {
        guard let window = view.window, window.attachedSheet == nil, !(window.firstResponder is NSText) else {
            return false
        }
        let router = context.router
        guard peek({ router.isNowPlayingPresented }) else { return false }
        router.isNowPlayingPresented = false
        return true
    }
}

// MARK: - Split view

/// The sidebar and the detail column. The sidebar is 200 to 320 points wide
/// and never collapses: there is no toggle, and neither the divider nor a
/// narrower window hides it.
final class MacSplitController: NSSplitViewController {
    init(sidebar: MacSidebarController, detail: MacDetailController) {
        super.init(nibName: nil, bundle: nil)
        let sidebarItem = NSSplitViewItem(sidebarWithViewController: sidebar)
        sidebarItem.minimumThickness = MacSidebarController.widths.lowerBound
        sidebarItem.maximumThickness = MacSidebarController.widths.upperBound
        sidebarItem.canCollapse = false
        sidebarItem.canCollapseFromWindowResize = false
        sidebarItem.allowsFullHeightLayout = true
        sidebarItem.titlebarSeparatorStyle = .none
        sidebarItem.holdingPriority = NSLayoutConstraint.Priority(260)
        let detailItem = NSSplitViewItem(viewController: detail)
        detailItem.allowsFullHeightLayout = true
        detailItem.titlebarSeparatorStyle = .none
        detailItem.minimumThickness = 400
        addSplitViewItem(sidebarItem)
        addSplitViewItem(detailItem)
        splitView.isVertical = true
        splitView.dividerStyle = .thin
        splitView.autosaveName = "AonsokuMainSplitView"
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) is not supported")
    }

    override func toggleSidebar(_ sender: Any?) {}

    override func validateUserInterfaceItem(_ item: any NSValidatedUserInterfaceItem) -> Bool {
        if item.action == #selector(toggleSidebar(_:)) { return false }
        return super.validateUserInterfaceItem(item)
    }

    override func splitView(_ splitView: NSSplitView, canCollapseSubview subview: NSView) -> Bool {
        false
    }
}

/// The detail column: the selected section's stack, replaced as the
/// section changes. Each page draws its own top bar.
final class MacDetailController: NSViewController {
    private let shell: MacShellEnvironment
    private var stack: MacStackController?
    private var lastMinX: CGFloat?
    /// The column moved, as the sidebar resizes.
    var onColumnMove: (() -> Void)?

    init(shell: MacShellEnvironment) {
        self.shell = shell
        super.init(nibName: nil, bundle: nil)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) is not supported")
    }

    override func loadView() {
        let view = MacThemeColorView(frame: NSRect(x: 0, y: 0, width: 900, height: 600))
        view.color = .theme(.page)
        self.view = view
    }

    override func viewDidLoad() {
        super.viewDidLoad()
        let router = shell.context.router
        observe { [weak self] in
            let section = router.section
            DispatchQueue.main.async { [weak self] in self?.show(section) }
        }
    }

    override func viewDidLayout() {
        super.viewDidLayout()
        MacTopStrip.apply(to: view)
        let minX = view.frame.minX
        if minX != lastMinX {
            lastMinX = minX
            onColumnMove?()
        }
    }

    private func show(_ section: SidebarSection) {
        guard stack?.section != section else { return }
        if let stack {
            stack.view.removeFromSuperview()
            stack.removeFromParent()
        }
        let stack = MacStackController(section: section, shell: shell)
        addChild(stack)
        stack.view.frame = view.bounds
        stack.view.autoresizingMask = [.width, .height]
        view.addSubview(stack.view)
        self.stack = stack
    }
}

// MARK: - Root view

/// The window's content: the split view and the player over it. While Now
/// Playing covers the window, VoiceOver sees only the player.
private final class MacShellRootView: NSView {
    weak var player: NSView?
    var isCovered = false {
        didSet {
            guard isCovered != oldValue else { return }
            NSAccessibility.post(element: self, notification: .layoutChanged)
        }
    }

    override func accessibilityChildren() -> [Any]? {
        if isCovered, let player { return [player] }
        return super.accessibilityChildren()
    }
}

/// Hosts the chevron that closes Now Playing, in the strip, and takes no
/// clicks while the window shows its pages.
private final class MacCloseBarHost: NSHostingView<AnyView> {
    var isCovered = false

    required init(rootView: AnyView) {
        super.init(rootView: rootView)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) is not supported")
    }

    override func hitTest(_ point: NSPoint) -> NSView? {
        guard isCovered, let superview else { return nil }
        let local = convert(point, from: superview)
        let fromTop = isFlipped ? local.y : bounds.height - local.y
        guard fromTop <= MacToolbarLayout.height else { return nil }
        return super.hitTest(point)
    }
}
