import AppKit

/// The signed-in window's toolbar, which holds only what the window needs:
/// the separator that follows the sidebar's edge, so the titlebar keeps the
/// unified layout over both columns. Back, the page's title, its actions
/// and its filter field are the page's own SwiftUI top bar
/// (`MacStackPage`), in the strip the titlebar lets clicks through to
/// (`MacTitlebarPassThrough`).
final class MacShellToolbar: NSObject, NSToolbarDelegate {
    private static let separator = NSToolbarItem.Identifier("github.realtvop.aonsoku.sidebarSeparator")

    let toolbar = NSToolbar(identifier: "AonsokuMainWindowToolbar")
    private weak var splitView: NSSplitView?

    init(splitView: NSSplitView) {
        self.splitView = splitView
        super.init()
        toolbar.delegate = self
        toolbar.displayMode = .iconOnly
        toolbar.allowsUserCustomization = false
        toolbar.autosavesConfiguration = false
    }

    func toolbarDefaultItemIdentifiers(_ toolbar: NSToolbar) -> [NSToolbarItem.Identifier] {
        [Self.separator]
    }

    func toolbarAllowedItemIdentifiers(_ toolbar: NSToolbar) -> [NSToolbarItem.Identifier] {
        toolbarDefaultItemIdentifiers(toolbar)
    }

    func toolbar(
        _ toolbar: NSToolbar,
        itemForItemIdentifier itemIdentifier: NSToolbarItem.Identifier,
        willBeInsertedIntoToolbar flag: Bool
    ) -> NSToolbarItem? {
        guard itemIdentifier == Self.separator, let splitView else { return nil }
        return NSTrackingSeparatorToolbarItem(identifier: itemIdentifier, splitView: splitView, dividerIndex: 0)
    }
}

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
