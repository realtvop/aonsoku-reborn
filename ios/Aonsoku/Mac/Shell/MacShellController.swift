import AonsokuKit
import AppKit
import SwiftUI

/// The signed-in Mac window: the SwiftUI shell (`MacMainView`), its sidebar
/// and section stacks, with the AppKit player over it, whose floating bar
/// opens into the full-window player. Over Now Playing the strip holds the
/// chevron that closes it.
final class MacShellController: NSViewController, MacWindowChrome {
    /// Where the selected section is saved, restored as the shell opens.
    static let sectionStorageKey = "mac.sidebar.section"

    private let shell: MacShellEnvironment
    private let player: MacPlayerView
    private let fullScreenTitlebar = MacFullScreenTitlebar()
    private lazy var toolbar = MacEmptyToolbar.make(identifier: "AonsokuMainWindowToolbar")
    /// Over Now Playing, the chevron that closes it.
    private let closeBar: MacCloseBarHost
    private var context: AppContext { shell.context }
    /// SwiftUI's split view, followed as the sidebar resizes.
    private weak var splitView: NSSplitView?
    private var splitObserver: NSObjectProtocol?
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
        player = MacPlayerView(shell: shell)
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
        let page = NSHostingController(rootView: AnyView(shell.hosted(MacMainView { [weak self] in
            // Reported while the split view lays out its columns.
            DispatchQueue.main.async { [weak self] in self?.publishPlacement() }
        })))
        page.sceneBridgingOptions = []
        page.sizingOptions = []
        addChild(page)
        page.view.frame = view.bounds
        page.view.autoresizingMask = [.width, .height]
        view.addSubview(page.view)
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
        splitObserver.map(NotificationCenter.default.removeObserver)
        splitObserver = nil
        splitView = nil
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

    var windowToolbar: NSToolbar { toolbar }

    /// The whole strip is the SwiftUI shell's: the pages' top bars and the
    /// sidebar's drag strip, or Now Playing's chevron. The traffic lights
    /// keep their clicks.
    func windowDidChangeFullScreen(_ window: NSWindow) {
        let isFullScreen = window.styleMask.contains(.fullScreen)
        if !window.titlebarAppearsTransparent { window.titlebarAppearsTransparent = true }
        MacTitlebarPassThrough.set({ _ in true }, for: window)
        fullScreenTitlebar.update(window, isFullScreen: isFullScreen)
        if !isFullScreen { fullScreenTitlebar.controls.windowDidExitFullScreen(window) }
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
              let sidebar = controller.splitViewItems.first(where: { $0.behavior == .sidebar }),
              !sidebar.isCollapsed, sidebar.viewController.isViewLoaded else { return nil }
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

// MARK: - Titlebar

/// The close, minimize and exit-full-screen buttons a full-screen window
/// shows at the sidebar's top, where the windowed traffic lights are: the
/// shell hides AppKit's detached titlebar, whose own show only with the
/// menu bar. Closing and minimizing leave full screen first. The rest of
/// the strip goes to the window.
final class MacFullScreenWindowControls: NSView {
    private static let kinds: [NSWindow.ButtonType] = [.closeButton, .miniaturizeButton, .zoomButton]
    private var actionAfterExit: NSWindow.ButtonType?
    /// The window they control.
    weak var controlledWindow: NSWindow?

    override init(frame: NSRect) {
        super.init(frame: frame)
        let style: NSWindow.StyleMask = [.titled, .closable, .miniaturizable, .resizable]
        let actions = [#selector(closeClicked), #selector(miniaturizeClicked), #selector(zoomClicked)]
        var buttons: [NSView] = []
        for (index, kind) in Self.kinds.enumerated() {
            guard let button = NSWindow.standardWindowButton(kind, for: style) else { continue }
            button.target = self
            button.action = actions[index]
            buttons.append(button)
        }
        let stack = NSStackView(views: buttons)
        stack.orientation = .horizontal
        stack.spacing = 9
        stack.translatesAutoresizingMaskIntoConstraints = false
        addSubview(stack)
        NSLayoutConstraint.activate([
            stack.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 4),
            stack.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -4),
            stack.centerYAnchor.constraint(equalTo: centerYAnchor),
            heightAnchor.constraint(equalToConstant: 28),
        ])
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) is not supported")
    }

    override func hitTest(_ point: NSPoint) -> NSView? {
        let hit = super.hitTest(point)
        return hit === self ? nil : hit
    }

    @objc private func closeClicked() { exitFullScreen(then: .closeButton) }
    @objc private func miniaturizeClicked() { exitFullScreen(then: .miniaturizeButton) }
    @objc private func zoomClicked() { exitFullScreen(then: nil) }

    private func exitFullScreen(then action: NSWindow.ButtonType?) {
        guard let window = controlledWindow, window.attachedSheet == nil,
              window.styleMask.contains(.fullScreen) else { return }
        actionAfterExit = action
        window.toggleFullScreen(nil)
    }

    /// Closes or minimizes the window once it left full screen, as asked.
    func windowDidExitFullScreen(_ window: NSWindow) {
        let action = actionAfterExit
        actionAfterExit = nil
        if action == .closeButton {
            window.performClose(nil)
        } else if action == .miniaturizeButton {
            window.performMiniaturize(nil)
        }
    }
}

/// Lets clicks, hovers and drags in the transparent strip reach the SwiftUI
/// top bars under AppKit's titlebar, which would take them for itself,
/// wherever the window's filter says so. The traffic lights keep theirs.
@MainActor
enum MacTitlebarPassThrough {
    private final class Filter {
        let passesThrough: (NSPoint) -> Bool
        init(_ passesThrough: @escaping (NSPoint) -> Bool) { self.passesThrough = passesThrough }
    }

    private static let filters = NSMapTable<NSWindow, Filter>.weakToStrongObjects()
    private static var installedClasses: Set<ObjectIdentifier> = []

    /// `passesThrough` gets a point in the window's coordinates; nil gives
    /// the whole titlebar back to AppKit.
    static func set(_ passesThrough: ((NSPoint) -> Bool)?, for window: NSWindow) {
        guard let passesThrough else {
            filters.removeObject(forKey: window)
            return
        }
        filters.setObject(Filter(passesThrough), forKey: window)
        if let container = titlebarContainer(in: window) { installIfNeeded(on: type(of: container)) }
    }

    fileprivate static func filteredHit(_ hit: NSView, at point: NSPoint, in container: NSView) -> NSView? {
        guard let window = container.window, let filter = filters.object(forKey: window) else { return hit }
        let buttons = [NSWindow.ButtonType.closeButton, .miniaturizeButton, .zoomButton].compactMap { kind in
            window.standardWindowButton(kind).flatMap { $0.isHidden ? nil : $0 }
        }
        if buttons.contains(where: { hit === $0 || hit.isDescendant(of: $0) }) { return hit }
        let inContainer = container.convert(point, from: container.superview)
        let lights = buttons.reduce(CGRect.null) { $0.union($1.convert($1.bounds, to: container)) }
        if lights.contains(inContainer) { return hit }
        return filter.passesThrough(container.convert(inContainer, to: nil)) ? nil : hit
    }

    /// The theme frame's subview that holds the traffic lights.
    private static func titlebarContainer(in window: NSWindow) -> NSView? {
        guard let closeButton = window.standardWindowButton(.closeButton),
              let themeFrame = window.contentView?.superview else { return nil }
        var current: NSView? = closeButton
        while let view = current {
            if view.superview === themeFrame, view !== window.contentView, !(view is NSControl) {
                return view
            }
            current = view.superview
        }
        return nil
    }

    private static func installIfNeeded(on type: AnyClass) {
        let identifier = ObjectIdentifier(type)
        guard !installedClasses.contains(identifier) else { return }
        installedClasses.insert(identifier)
        let originalSelector = #selector(NSView.hitTest(_:))
        let replacementSelector = #selector(NSView.aonsoku_titlebarHitTest(_:))
        guard let original = class_getInstanceMethod(type, originalSelector),
              let replacement = class_getInstanceMethod(NSView.self, replacementSelector) else { return }
        let originalIMP = method_getImplementation(original)
        let replacementIMP = method_getImplementation(replacement)
        guard originalIMP != replacementIMP else { return }
        class_replaceMethod(type, replacementSelector, originalIMP, method_getTypeEncoding(original))
        class_replaceMethod(type, originalSelector, replacementIMP, method_getTypeEncoding(replacement))
    }
}

extension NSView {
    @objc fileprivate dynamic func aonsoku_titlebarHitTest(_ point: NSPoint) -> NSView? {
        guard let hit = aonsoku_titlebarHitTest(point) else { return nil }
        return MacTitlebarPassThrough.filteredHit(hit, at: point, in: self)
    }
}

/// In full screen AppKit moves the titlebar into a window of its own over
/// the strip, which would take its clicks and show the toolbar on a bar.
/// The shell hides that window, keeping its views for AppKit's way back,
/// and shows `MacFullScreenWindowControls` in the main window instead.
@MainActor
final class MacFullScreenTitlebar {
    let controls = MacFullScreenWindowControls()
    private weak var detached: NSWindow?
    private weak var detachedFrame: NSView?
    private var saved: (isOpaque: Bool, background: NSColor?, hasShadow: Bool, ignoresMouse: Bool, isHidden: Bool)?

    init() {
        controls.translatesAutoresizingMaskIntoConstraints = false
    }

    func update(_ window: NSWindow, isFullScreen: Bool) {
        controls.controlledWindow = window
        guard isFullScreen else {
            restore()
            controls.removeFromSuperview()
            return
        }
        if let overlay = window.standardWindowButton(.closeButton)?.window, overlay !== window,
           let frame = overlay.contentView?.superview {
            if detached !== overlay || detachedFrame !== frame {
                restore()
                detached = overlay
                detachedFrame = frame
                saved = (overlay.isOpaque, overlay.backgroundColor, overlay.hasShadow, overlay.ignoresMouseEvents, frame.isHidden)
            }
            overlay.isOpaque = false
            overlay.backgroundColor = .clear
            overlay.hasShadow = false
            overlay.ignoresMouseEvents = true
            frame.isHidden = true
        }
        guard let frameView = window.contentView?.superview, controls.superview !== frameView else { return }
        controls.removeFromSuperview()
        frameView.addSubview(controls, positioned: .above, relativeTo: nil)
        NSLayoutConstraint.activate([
            // The first light where the windowed one is, 19pt in.
            controls.leftAnchor.constraint(equalTo: frameView.leftAnchor, constant: 15),
            controls.centerYAnchor.constraint(equalTo: frameView.topAnchor, constant: MacToolbarLayout.height / 2),
        ])
    }

    private func restore() {
        if let detached, let saved {
            detached.isOpaque = saved.isOpaque
            detached.backgroundColor = saved.background
            detached.hasShadow = saved.hasShadow
            detached.ignoresMouseEvents = saved.ignoresMouse
            detachedFrame?.isHidden = saved.isHidden
        }
        detached = nil
        detachedFrame = nil
        saved = nil
    }
}
