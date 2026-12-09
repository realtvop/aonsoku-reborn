import AonsokuKit
import AppKit
import SwiftUI

/// The signed-in Mac window, laid out as a landscape iPad: the sidebar, each
/// section's own stack with Back in the toolbar, and the player bar floating
/// over the content, which opens into the full-window player.
final class MacShellController: NSViewController, MacWindowChrome {
    /// Where the selected section is saved, restored as the shell opens.
    static let sectionStorageKey = "mac.sidebar.section"

    private let shell: MacShellEnvironment
    private let state = MacShellState()
    private let split: MacSplitController
    private let sidebar: MacSidebarController
    private let detail: MacDetailController
    private let player: MacPlayerView
    private let shellToolbar: MacShellToolbar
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
        detail = MacDetailController(shell: shell, state: state)
        split = MacSplitController(sidebar: sidebar, detail: detail)
        player = MacPlayerView(shell: shell)
        shellToolbar = MacShellToolbar(shell: shell, state: state, splitView: split.splitView)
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
        shellToolbar.windowControlsView.controlledWindow = window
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
        (view.window as? MacMainWindow)?.cancelHandler = nil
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
        shellToolbar.isFullScreen = isFullScreen
        if !isFullScreen { shellToolbar.windowControlsView.windowDidExitFullScreen(window) }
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
/// section changes, with its top page's items in the toolbar.
final class MacDetailController: NSViewController {
    private let shell: MacShellEnvironment
    private let state: MacShellState
    private var stack: MacStackController?
    private let scrollEdge = MacScrollEdgeView()
    /// The page whose scroll edge shows, and the title it showed.
    private var scrollEdgePage: ObjectIdentifier?
    private var scrollEdgeTitle: MacTopBarTitle?
    private weak var topPage: MacPage?
    /// The top page's content has moved under the toolbar's strip.
    private var pageIsScrolled = false
    private var scrollObserver: NSObjectProtocol?
    private var lastMinX: CGFloat?
    /// The column moved, as the sidebar resizes.
    var onColumnMove: (() -> Void)?

    init(shell: MacShellEnvironment, state: MacShellState) {
        self.shell = shell
        self.state = state
        super.init(nibName: nil, bundle: nil)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) is not supported")
    }

    override func loadView() {
        let view = MacThemeColorView(frame: NSRect(x: 0, y: 0, width: 900, height: 600))
        view.color = .theme(.page)
        scrollEdge.frame = CGRect(
            x: 0, y: view.bounds.height - MacScrollEdgeView.height,
            width: view.bounds.width, height: MacScrollEdgeView.height
        )
        scrollEdge.autoresizingMask = [.width, .minYMargin]
        view.addSubview(scrollEdge)
        self.view = view
    }

    override func viewDidLoad() {
        super.viewDidLoad()
        let router = shell.context.router
        observe { [weak self] in
            let section = router.section
            DispatchQueue.main.async { [weak self] in self?.show(section) }
        }
        let state = state
        observe { [weak self] in
            let topBar = state.topBar
            let title = topBar.map { $0.hidesTitle ? MacTopBarTitle() : $0.title } ?? MacTopBarTitle()
            self?.updateScrollEdge(page: topBar.map(ObjectIdentifier.init), title: title)
        }
        // Any page's scroll view: the pages are SwiftUI, which builds and
        // replaces them as it likes.
        scrollObserver = NotificationCenter.default.addObserver(
            forName: NSView.boundsDidChangeNotification, object: nil, queue: nil
        ) { [weak self] notification in
            guard Thread.isMainThread, let clip = notification.object as? NSClipView else { return }
            MainActor.assumeIsolated { self?.clipDidScroll(clip) }
        }
    }

    deinit {
        MainActor.assumeIsolated {
            if let scrollObserver { NotificationCenter.default.removeObserver(scrollObserver) }
        }
    }

    /// Fades in behind the title once the page's content scrolls under it,
    /// or with the title of a page whose header scrolled away, and changes
    /// at once with the page.
    private func updateScrollEdge(page: ObjectIdentifier?, title: MacTopBarTitle) {
        let animated = page == scrollEdgePage && title.text == scrollEdgeTitle?.text
        scrollEdgePage = page
        scrollEdgeTitle = title
        showScrollEdge(animated: animated)
    }

    private func showScrollEdge(animated: Bool) {
        let title = scrollEdgeTitle ?? MacTopBarTitle()
        let shown = !title.text.isEmpty && title.isVisible && (title.revealsOnScroll || pageIsScrolled)
        scrollEdge.setShown(shown, animated: animated)
    }

    private func topPageChanged(_ page: MacPage) {
        topPage = page
        pageIsScrolled = Self.pageScrollView(in: page.view).map(Self.isScrolled) ?? false
        state.topBar = page.topBar
        // A page shown again may lay its list out a moment later.
        DispatchQueue.main.async { [weak self, weak page] in
            guard let self, let page, page === self.topPage else { return }
            self.setPageScrolled(Self.pageScrollView(in: page.view).map(Self.isScrolled) ?? false)
        }
    }

    private func clipDidScroll(_ clip: NSClipView) {
        guard let page = topPage, clip.window === view.window,
              let scrollView = clip.superview as? NSScrollView,
              scrollView.isDescendant(of: page.view),
              Self.isPageScroll(scrollView, in: page.view) else { return }
        setPageScrolled(Self.isScrolled(scrollView))
    }

    private func setPageScrolled(_ scrolled: Bool) {
        guard scrolled != pageIsScrolled else { return }
        pageIsScrolled = scrolled
        showScrollEdge(animated: true)
    }

    /// The page's own list: as tall as the page, under the toolbar's strip.
    private static func isPageScroll(_ scrollView: NSScrollView, in page: NSView) -> Bool {
        guard !scrollView.isHiddenOrHasHiddenAncestor else { return false }
        let frame = scrollView.convert(scrollView.bounds, to: page)
        let top = page.isFlipped ? frame.minY : page.bounds.maxY - frame.maxY
        return top < 1 && frame.width >= page.bounds.width / 2
    }

    private static func pageScrollView(in page: NSView) -> NSScrollView? {
        var found: NSScrollView?
        var area: CGFloat = 0
        func visit(_ view: NSView) {
            if let scrollView = view as? NSScrollView, isPageScroll(scrollView, in: page) {
                let size = scrollView.bounds.width * scrollView.bounds.height
                if size > area {
                    found = scrollView
                    area = size
                }
            }
            view.subviews.forEach(visit)
        }
        visit(page)
        return found
    }

    /// Its content's top has moved past the top of the visible area.
    private static func isScrolled(_ scrollView: NSScrollView) -> Bool {
        let clip = scrollView.contentView
        guard let document = scrollView.documentView else { return false }
        let offset = clip.isFlipped ? clip.bounds.minY : document.frame.maxY - clip.bounds.maxY
        return offset + scrollView.contentInsets.top > 1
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
        stack.onTopPageChange = { [weak self] page in self?.topPageChanged(page) }
        addChild(stack)
        stack.view.frame = view.bounds
        stack.view.autoresizingMask = [.width, .height]
        view.addSubview(stack.view, positioned: .below, relativeTo: scrollEdge)
        self.stack = stack
    }
}

/// The blur behind the toolbar's strip once a page's content scrolls under
/// its title, as a scrolled macOS 26 toolbar blurs its edge: the pages hide
/// the system's scroll edge. Tinted with the page's color, it fades out
/// below the strip, and never takes the mouse.
final class MacScrollEdgeView: NSVisualEffectView {
    static let height: CGFloat = MacToolbarLayout.height + 20
    private static let fadeLocations: [NSNumber] = [0, 0.5, 1]
    private let tint = MacThemeColorView()
    private let tintMask = CAGradientLayer()
    private var isShown = false

    override init(frame: NSRect) {
        super.init(frame: frame)
        material = .headerView
        blendingMode = .withinWindow
        state = .active
        maskImage = Self.fade
        tint.color = .theme(.page)
        tint.alphaValue = 0.6
        tintMask.colors = [NSColor.clear.cgColor, NSColor.black.cgColor, NSColor.black.cgColor]
        tintMask.locations = Self.fadeLocations
        tintMask.startPoint = CGPoint(x: 0.5, y: 0)
        tintMask.endPoint = CGPoint(x: 0.5, y: 1)
        tint.layer?.mask = tintMask
        addSubview(tint)
        alphaValue = 0
        isHidden = true
    }

    override func layout() {
        super.layout()
        tint.frame = bounds
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        tintMask.frame = tint.bounds
        CATransaction.commit()
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) is not supported")
    }

    /// Opaque over the strip's top, clear at the bottom of the view.
    private static let fade: NSImage = {
        let image = NSImage(size: NSSize(width: 1, height: height), flipped: false) { rect in
            let gradient = NSGradient(
                colors: [.clear, .black, .black],
                atLocations: fadeLocations.map { CGFloat($0.doubleValue) },
                colorSpace: .deviceRGB
            )
            gradient?.draw(in: rect, angle: 90)
            return true
        }
        image.resizingMode = .stretch
        return image
    }()

    func setShown(_ shown: Bool, animated: Bool) {
        guard shown != isShown else { return }
        isShown = shown
        let alpha: CGFloat = shown ? 1 : 0
        guard animated else {
            layer?.removeAllAnimations()
            alphaValue = alpha
            isHidden = !shown
            return
        }
        // Hidden while clear, so the window does not blur behind it.
        isHidden = false
        NSAnimationContext.runAnimationGroup { context in
            context.duration = 0.2
            animator().alphaValue = alpha
        } completionHandler: { [weak self] in
            guard let self, !self.isShown else { return }
            self.isHidden = true
        }
    }

    override func hitTest(_ point: NSPoint) -> NSView? { nil }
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
