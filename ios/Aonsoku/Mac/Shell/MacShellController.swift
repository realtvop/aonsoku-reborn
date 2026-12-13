import AonsokuKit
import AppKit
import SwiftUI

/// The signed-in Mac window: the SwiftUI shell (`MacMainView`), its sidebar
/// and section stacks, with the AppKit player over it, whose floating bar
/// opens into the full-window player. The shell's toolbar and page titles
/// are the window's, bridged by SwiftUI. The player covers them as it rises.
///
/// The toolbar is clear. It shows the window's own blur
/// (`titlebarAppearsTransparent` off) once a titled page scrolls under it,
/// and over any page but Home while the pointer is over it; the section
/// stacks report the scrolling and give it the even edge (`MacStackPage`).
final class MacShellController: NSViewController, MacWindowChrome {
    /// Where the selected section is saved, restored as the shell opens.
    static let sectionStorageKey = "mac.sidebar.section"

    private let shell: MacShellEnvironment
    private let sidebar = MacSidebarVisibility()
    private let player: MacPlayerView
    private let toolbarClip = MacToolbarClip()
    private var playerOverlapsToolbar = false
    /// Follows the pointer over the toolbar's strip.
    private let toolbarHover = MacToolbarHoverTracker()
    private var isToolbarHovered = false
    private var isPageScrolled = false
    private var isHomeRoot = false
    private var titleObservation: NSKeyValueObservation?
    private var context: AppContext { shell.context }
    /// SwiftUI's split view, followed as the sidebar resizes.
    private weak var splitView: NSSplitView?
    private var splitObserver: NSObjectProtocol?
    private weak var pageView: NSView?
    private weak var coveredResponder: NSView?
    private var coveredSelection: NSRange?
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
        player = MacPlayerView(shell: shell)
        super.init(nibName: nil, bundle: nil)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) is not supported")
    }

    override func loadView() {
        let view = MacShellRootView(frame: NSRect(origin: .zero, size: MacMainWindowController.defaultSize))
        let page = NSHostingController(rootView: AnyView(shell.hosted(MacMainView(sidebar: sidebar) { [weak self] in
            // Reported while the split view lays out its columns.
            DispatchQueue.main.async { [weak self] in self?.publishPlacement() }
        })))
        page.sceneBridgingOptions = [.toolbars, .title]
        page.sizingOptions = []
        addChild(page)
        pageView = page.view
        page.view.frame = view.bounds
        page.view.autoresizingMask = [.width, .height]
        view.addSubview(page.view)
        player.frame = view.bounds
        player.autoresizingMask = [.width, .height]
        player.onWindowCoveredChange = { [weak self] covered in
            self?.setPageHidden(covered)
        }
        player.onToolbarExposureChange = { [weak self] height, opacity in
            self?.updateToolbarClip(exposedHeight: height, opacity: opacity)
        }
        view.addSubview(player)
        view.player = player
        toolbarHover.onHoverChange = { [weak self] isHovered in
            self?.isToolbarHovered = isHovered
            self?.applyToolbarBlur()
        }
        toolbarHover.attach(to: view)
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
        observe { [weak self] in
            let isHomeRoot = router.section == .home && router.sectionPaths[.home, default: []].isEmpty
            DispatchQueue.main.async { [weak self] in
                guard let self, self.isHomeRoot != isHomeRoot else { return }
                self.isHomeRoot = isHomeRoot
                self.applyToolbarBlur()
            }
        }
        let chrome = shell.chrome
        observe { [weak self] in
            let isScrolled = chrome.isPageScrolled
            DispatchQueue.main.async { [weak self] in
                guard let self, self.isPageScrolled != isScrolled else { return }
                self.isPageScrolled = isScrolled
                self.applyToolbarBlur()
            }
        }
        observe {
            let items = context.pinned.items
            Task { _ = items; await context.pinned.refresh() }
        }
    }

    override func viewDidAppear() {
        super.viewDidAppear()
        guard let window = view.window else { return }
        let playlists = context.playlists
        Task { await playlists.loadIfNeeded() }
        (window as? MacMainWindow)?.cancelHandler = { [weak self] in self?.cancelOperation() ?? false }
        publishPlacement()
        if titleObservation == nil {
            // The title SwiftUI bridges from the page on top.
            titleObservation = window.observe(\.title) { [weak self] _, _ in
                DispatchQueue.main.async { [weak self] in self?.applyToolbarBlur() }
            }
        }
        refreshToolbar(in: window)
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
        toolbarClip.restore()
        playerOverlapsToolbar = false
        windowObservers.forEach(NotificationCenter.default.removeObserver)
        windowObservers.removeAll()
        titleObservation?.invalidate()
        titleObservation = nil
        splitObserver.map(NotificationCenter.default.removeObserver)
        splitObserver = nil
        splitView = nil
        if let window = view.window {
            (window as? MacMainWindow)?.cancelHandler = nil
        }
        shell.presentation.dock = nil
        shell.presentation.panel = nil
    }

    override func viewDidLayout() {
        super.viewDidLayout()
        publishPlacement()
    }

    // MARK: Window chrome

    /// SwiftUI bridges the shell's toolbar and title into the window.
    var windowToolbar: NSToolbar? { nil }

    var isSidebarHidden: Bool { sidebar.isHidden }

    func toggleSidebar() {
        sidebar.toggle()
    }

    func windowDidChangeFullScreen(_ window: NSWindow) {
        refreshToolbar(in: window)
    }

    // AppKit can reattach the toolbar when reopening or switching Spaces.
    private func refreshToolbar(in window: NSWindow) {
        if peek({ context.router.isNowPlayingPresented }) {
            updateToolbarClip(exposedHeight: 0, opacity: 1)
        }
        applyToolbarBlur(in: window)
    }

    private func updateToolbarClip(exposedHeight: CGFloat, opacity: CGFloat) {
        let overlaps = exposedHeight < MacToolbarLayout.height || opacity < 1
        guard overlaps || playerOverlapsToolbar, let window = viewIfLoaded?.window else { return }
        if overlaps != playerOverlapsToolbar {
            playerOverlapsToolbar = overlaps
            applyToolbarBlur(in: window)
        }
        if overlaps {
            toolbarClip.update(in: window, exposedHeight: exposedHeight, opacity: opacity)
        } else {
            toolbarClip.restore()
        }
    }

    private func applyToolbarBlur(in window: NSWindow? = nil) {
        guard let window = window ?? view.window else { return }
        let isTitled = !window.title.isEmpty
        let blurs = !playerOverlapsToolbar && !isHomeRoot && ((isTitled && isPageScrolled) || isToolbarHovered)
        if window.titlebarAppearsTransparent == blurs { window.titlebarAppearsTransparent = !blurs }
    }

    // MARK: Player

    /// The floating bar sits in the detail column, over the window's bottom
    /// edge (`MacPlayerBarPlacement`).
    private func publishPlacement() {
        guard view.window != nil, player.bounds.width > 0, let columnLeading = columnLeading() else { return }
        guard let frame = MacPlayerBarPlacement.frame(in: player.bounds, columnLeading: columnLeading) else { return }
        let dock = PlayerDockLayout(frame: frame)
        let presentation = shell.presentation
        if peek({ presentation.dock }) != dock { presentation.dock = dock }
    }

    /// Where the detail column starts in the player: past SwiftUI's sidebar
    /// column. The column's own frame can reach under the sidebar.
    private func columnLeading() -> CGFloat? {
        if splitView?.window == nil {
            splitObserver.map(NotificationCenter.default.removeObserver)
            splitObserver = nil
            splitView = Self.sidebarSplitView(under: view)
            if let splitView {
                splitObserver = NotificationCenter.default.addObserver(
                    forName: NSSplitView.didResizeSubviewsNotification, object: splitView, queue: .main
                ) { [weak self] _ in
                    MainActor.assumeIsolated { self?.publishPlacement() }
                }
            }
        }
        guard let controller = splitView?.delegate as? NSSplitViewController,
              let sidebar = controller.splitViewItems.first(where: { $0.behavior == .sidebar }) else { return nil }
        if sidebar.isCollapsed { return player.bounds.minX }
        guard sidebar.viewController.isViewLoaded else { return nil }
        let column = sidebar.viewController.view
        return column.convert(column.bounds, to: player).maxX
    }

    private static func sidebarSplitView(under root: NSView) -> NSSplitView? {
        if let split = root as? NSSplitView, let controller = split.delegate as? NSSplitViewController,
           controller.splitViewItems.contains(where: { $0.behavior == .sidebar }) {
            return split
        }
        for subview in root.subviews {
            if let split = sidebarSplitView(under: subview) { return split }
        }
        return nil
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
            coveredSelection = (coveredResponder as? NSTextField)?.currentEditor()?.selectedRange
            window.makeFirstResponder(nil)
        } else {
            setPageHidden(false)
            defer {
                coveredResponder = nil
                coveredSelection = nil
            }
            guard let responder = coveredResponder, responder.window === window,
                  !responder.isHiddenOrHasHiddenAncestor, window.makeFirstResponder(responder) else { return }
            // Making a search field first responder selects its entire query.
            if let selection = coveredSelection, let editor = (responder as? NSTextField)?.currentEditor(),
               NSMaxRange(selection) <= editor.string.utf16.count {
                editor.selectedRange = selection
            }
        }
    }

    /// Hides the covered SwiftUI shell once the open player covers the
    /// window so hidden tracking areas, cursor rects and drops stay inert,
    /// and reveals it again before closing animates.
    private func setPageHidden(_ hidden: Bool) {
        let shouldHide = hidden && peek { context.router.isNowPlayingPresented }
        guard let pageView, pageView.isHidden != shouldHide else { return }
        pageView.isHidden = shouldHide
        if let window = view.window {
            window.invalidateCursorRects(for: pageView)
            window.invalidateCursorRects(for: view)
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

/// What the shell shares with the player's hosted views: the app
/// environment, the player's presentation and the iPad chrome the shared
/// pages read.
@MainActor
struct MacShellEnvironment {
    let context: AppContext
    let presentation: NowPlayingState
    let chrome: PadNavigationChromeState

    func hosted<Content: View>(_ content: Content) -> some View {
        HostedRoot(
            content: content
                .environment(chrome)
                .environment(\.horizontalSizeClass, .regular),
            context: context
        )
    }
}

// MARK: - Root view

/// The window's content: the SwiftUI shell and the player over it. While Now
/// Playing covers the window, VoiceOver sees the player and its close button.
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

/// Whether the pointer is over the toolbar's strip, the window's top
/// `MacToolbarLayout.height` points, decided from the pointer's place in
/// the window alone. Every move, entry and exit over the window's content
/// asks again, so the titlebar re-laying out as the blur toggles cannot
/// change the answer. Leaving the window clears it.
private final class MacToolbarHoverTracker: NSObject {
    var onHoverChange: ((Bool) -> Void)?
    private weak var view: NSView?
    private var isHovered = false

    func attach(to view: NSView) {
        self.view = view
        view.addTrackingArea(NSTrackingArea(
            rect: .zero,
            options: [.mouseMoved, .mouseEnteredAndExited, .activeAlways, .inVisibleRect],
            owner: self
        ))
    }

    // The tracking area sends a responder's selectors.
    @objc(mouseMoved:) func mouseMoved(with event: NSEvent) { update() }
    @objc(mouseEntered:) func mouseEntered(with event: NSEvent) { update() }
    @objc(mouseExited:) func mouseExited(with event: NSEvent) { update() }

    private func update() {
        let hovered = isPointerOverToolbar()
        guard hovered != isHovered else { return }
        isHovered = hovered
        onHoverChange?(hovered)
    }

    private func isPointerOverToolbar() -> Bool {
        guard let window = view?.window, window.isVisible else { return false }
        let point = window.mouseLocationOutsideOfEventStream
        let size = window.frame.size
        guard point.x >= 0, point.x <= size.width, point.y <= size.height,
              point.y > size.height - MacToolbarLayout.height else { return false }
        // Not under another window. In full screen the toolbar is a window
        // of its own.
        if window.styleMask.contains(.fullScreen) { return true }
        return NSWindow.windowNumber(at: NSEvent.mouseLocation, belowWindowWithWindowNumber: 0) == window.windowNumber
    }
}

/// AppKit draws the unified toolbar above the content view. Clip its visible
/// portion to the same edge as the player's surface, leaving window controls alone.
@MainActor
private final class MacToolbarClip {
    private let mask = CALayer()
    private weak var toolbarView: NSView?

    func update(in window: NSWindow, exposedHeight: CGFloat, opacity: CGFloat) {
        if toolbarView?.window == nil {
            restore()
            guard let titlebar = window.standardWindowButton(.closeButton)?.superview,
                  let item = window.toolbar?.visibleItems?.compactMap(\.view).first else { return }
            var ancestor: NSView? = item
            while let view = ancestor, view.superview !== titlebar { ancestor = view.superview }
            guard let ancestor, let layer = ancestor.layer, layer.mask == nil else { return }
            toolbarView = ancestor
            mask.backgroundColor = NSColor.black.cgColor
            layer.mask = mask
        }
        guard let toolbarView else { return }
        let bounds = toolbarView.bounds
        let height = min(max(exposedHeight, 0), bounds.height)
        let y = toolbarView.isFlipped ? bounds.minY : bounds.maxY - height
        mask.frame = CGRect(x: bounds.minX, y: y, width: bounds.width, height: height)
        mask.opacity = Float(opacity)
        // A masked title still intercepts clicks on the chevron below it.
        let hidden = height <= 0.5 || opacity <= 0.01
        if toolbarView.isHidden != hidden { toolbarView.isHidden = hidden }
    }

    func restore() {
        guard let toolbarView else { return }
        if toolbarView.layer?.mask === mask { toolbarView.layer?.mask = nil }
        toolbarView.isHidden = false
        self.toolbarView = nil
    }
}
