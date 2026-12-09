import AonsokuKit
import AppKit
import SwiftUI

// Phase 3 replaces this file: the SwiftUI shell hosted in the AppKit window,
// with the chrome the SwiftUI app gave it.

/// The signed-in shell, still the SwiftUI `MacMainView`.
final class MacLegacyShellController: NSViewController, MacWindowChrome {
    private let page: NSViewController
    private let reference = MainWindowReference()
    private lazy var toolbar = MacEmptyToolbar.make(identifier: "AonsokuMainWindowToolbar")
    private var observers: [NSObjectProtocol] = []

    init(context: AppContext, presentation: PlayerPresentationState) {
        let page = MacHostedPage(MacMainView().environment(presentation), context: context)
        page.sceneBridgingOptions = []
        self.page = page
        super.init(nibName: nil, bundle: nil)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) is not supported")
    }

    override func loadView() {
        view = NSView()
        addChild(page)
        page.view.frame = view.bounds
        page.view.autoresizingMask = [.width, .height]
        view.addSubview(page.view)
    }

    override func viewDidAppear() {
        super.viewDidAppear()
        guard let window = view.window else { return }
        reference.attach(to: window)
        configureChrome(window)
        guard observers.isEmpty else { return }
        let center = NotificationCenter.default
        observers.append(center.addObserver(
            forName: NSWindow.willEnterFullScreenNotification, object: window, queue: .main
        ) { [weak self] _ in
            MainActor.assumeIsolated { self?.reference.captureWindowedButtonOffsets(in: window) }
        })
        observers.append(center.addObserver(
            forName: NSWindow.didUpdateNotification, object: window, queue: .main
        ) { [weak self] _ in
            MainActor.assumeIsolated {
                guard let self, self.view.window === window, window.styleMask.contains(.fullScreen) else { return }
                // AppKit can attach the detached titlebar after the first
                // window update, or rebuild it while fullscreen.
                self.reference.showFullScreenControls(in: window)
            }
        })
    }

    override func viewWillDisappear() {
        super.viewWillDisappear()
        observers.forEach(NotificationCenter.default.removeObserver)
        observers.removeAll()
        if let window = view.window {
            reference.hideFullScreenControls()
            MacTitlebarPassThrough.setEnabled(false, for: window)
        }
    }

    var windowToolbar: NSToolbar { toolbar }

    func windowDidChangeFullScreen(_ window: NSWindow) {
        guard view.window === window else { return }
        configureChrome(window)
        if !window.styleMask.contains(.fullScreen) { reference.finishFullScreenExit() }
    }

    private func configureChrome(_ window: NSWindow) {
        let isFullScreen = window.styleMask.contains(.fullScreen)
        if !window.titlebarAppearsTransparent { window.titlebarAppearsTransparent = true }
        MacTitlebarPassThrough.setEnabled(true, for: window)
        if isFullScreen {
            reference.showFullScreenControls(in: window)
        } else {
            reference.hideFullScreenControls()
            for kind in MainWindowReference.buttonTypes {
                if let button = window.standardWindowButton(kind), button.isHidden {
                    button.isHidden = false
                }
            }
        }
    }
}

private final class MainWindowReference: NSObject {
    static let buttonTypes: [NSWindow.ButtonType] = [.closeButton, .miniaturizeButton, .zoomButton]

    private(set) weak var window: NSWindow?
    private var windowedButtonOffsets = [CGFloat]()
    private var fullScreenControls: FullScreenWindowControls?
    private var suppressedTitlebar: SuppressedFullScreenTitlebar?
    private var actionAfterFullScreenExit: NSWindow.ButtonType?

    func attach(to window: NSWindow) {
        guard self.window !== window else { return }
        if let previousWindow = self.window {
            MacTitlebarPassThrough.setEnabled(false, for: previousWindow)
        }
        hideFullScreenControls()
        windowedButtonOffsets.removeAll()
        actionAfterFullScreenExit = nil
        self.window = window
    }

    func captureWindowedButtonOffsets(in window: NSWindow) {
        let offsets = Self.buttonTypes.compactMap { kind -> CGFloat? in
            guard let button = window.standardWindowButton(kind), button.window === window else { return nil }
            return button.convert(button.bounds, to: nil).minX
        }
        if offsets.count == Self.buttonTypes.count {
            windowedButtonOffsets = offsets
        }
    }

    func showFullScreenControls(in window: NSWindow) {
        // AppKit moves the entire titlebar into a separate window, even
        // with a transparent titlebar on the main window. Use its close
        // button to identify the overlay without relying on its class name.
        if let overlay = window.standardWindowButton(.closeButton)?.window,
           overlay !== window, let frameView = overlay.contentView?.superview {
            if suppressedTitlebar?.window !== overlay || suppressedTitlebar?.frameView !== frameView {
                suppressedTitlebar?.restore()
                suppressedTitlebar = SuppressedFullScreenTitlebar(window: overlay, frameView: frameView)
            }
            suppressedTitlebar?.suppress()
        }

        guard let frameView = window.contentView?.superview,
              fullScreenControls?.superview !== frameView else { return }
        let controls = fullScreenControls ?? makeFullScreenControls()
        controls.removeFromSuperview()
        frameView.addSubview(controls, positioned: .above, relativeTo: nil)
        NSLayoutConstraint.activate([
            controls.leftAnchor.constraint(equalTo: frameView.leftAnchor),
            controls.topAnchor.constraint(equalTo: frameView.topAnchor),
            controls.widthAnchor.constraint(equalToConstant: MacToolbarLayout.windowControlsClearance),
            controls.heightAnchor.constraint(equalToConstant: MacToolbarLayout.height),
        ])
        fullScreenControls = controls
    }

    func hideFullScreenControls() {
        fullScreenControls?.removeFromSuperview()
        fullScreenControls = nil
        suppressedTitlebar?.restore()
        suppressedTitlebar = nil
    }

    private func makeFullScreenControls() -> FullScreenWindowControls {
        let controls = FullScreenWindowControls()
        controls.translatesAutoresizingMaskIntoConstraints = false
        // A restored fullscreen window may arrive before a windowed frame
        // can be sampled. Use the unified toolbar's default offsets then.
        let offsets = windowedButtonOffsets.isEmpty ? [19, 42, 65] : windowedButtonOffsets
        let actions = [#selector(closeWindow), #selector(miniaturizeWindow), #selector(exitFullScreen)]
        let style: NSWindow.StyleMask = [.titled, .closable, .miniaturizable, .resizable]
        for (index, kind) in Self.buttonTypes.enumerated() {
            guard let button = NSWindow.standardWindowButton(kind, for: style) else { continue }
            let size = button.frame.size
            button.setFrameOrigin(NSPoint(x: offsets[index], y: (MacToolbarLayout.height - size.height) / 2))
            button.target = self
            button.action = actions[index]
            controls.addSubview(button)
        }
        return controls
    }

    @objc private func closeWindow() {
        exitNativeFullScreen(then: .closeButton)
    }

    @objc private func miniaturizeWindow() {
        exitNativeFullScreen(then: .miniaturizeButton)
    }

    @objc private func exitFullScreen() {
        exitNativeFullScreen(then: nil)
    }

    private func exitNativeFullScreen(then action: NSWindow.ButtonType?) {
        guard let window, window.attachedSheet == nil, window.styleMask.contains(.fullScreen) else { return }
        actionAfterFullScreenExit = action
        window.toggleFullScreen(nil)
    }

    func finishFullScreenExit() {
        let action = actionAfterFullScreenExit
        actionAfterFullScreenExit = nil
        if action == .closeButton {
            window?.performClose(nil)
        } else if action == .miniaturizeButton {
            window?.performMiniaturize(nil)
        }
    }
}

/// Uses native AppKit widgets and lets the rest of the strip hit SwiftUI.
private final class FullScreenWindowControls: NSView {
    override func hitTest(_ point: NSPoint) -> NSView? {
        let hit = super.hitTest(point)
        return hit === self ? nil : hit
    }
}

/// Keep the native titlebar hierarchy available for AppKit's fullscreen
/// transition. Only its detached host is hidden, so it can reattach on exit.
private final class SuppressedFullScreenTitlebar {
    private(set) weak var window: NSWindow?
    private(set) weak var frameView: NSView?
    private let wasOpaque: Bool
    private let backgroundColor: NSColor?
    private let hadShadow: Bool
    private let ignoredMouseEvents: Bool
    private let frameWasHidden: Bool

    init(window: NSWindow, frameView: NSView) {
        self.window = window
        self.frameView = frameView
        wasOpaque = window.isOpaque
        backgroundColor = window.backgroundColor
        hadShadow = window.hasShadow
        ignoredMouseEvents = window.ignoresMouseEvents
        frameWasHidden = frameView.isHidden
    }

    func suppress() {
        guard let window, let frameView, frameView.window === window else { return }
        if window.isOpaque { window.isOpaque = false }
        if window.backgroundColor != .clear { window.backgroundColor = .clear }
        if window.hasShadow { window.hasShadow = false }
        if !window.ignoresMouseEvents { window.ignoresMouseEvents = true }
        if !frameView.isHidden { frameView.isHidden = true }
    }

    func restore() {
        window?.isOpaque = wasOpaque
        window?.backgroundColor = backgroundColor
        window?.hasShadow = hadShadow
        window?.ignoresMouseEvents = ignoredMouseEvents
        frameView?.isHidden = frameWasHidden
    }
}

/// Lets clicks, hovers and drags in the transparent top strip reach
/// SwiftUI's unified top bar instead of being swallowed by AppKit's blank
/// toolbar container, while keeping the three traffic lights and their hover
/// group interactive.
private enum MacTitlebarPassThrough {
    private static let enabledWindows = NSHashTable<NSWindow>.weakObjects()
    private static var installedClasses: Set<ObjectIdentifier> = []

    static func setEnabled(_ enabled: Bool, for window: NSWindow) {
        if enabled {
            if !enabledWindows.contains(window) {
                enabledWindows.add(window)
            }
            guard let container = titlebarContainer(in: window) else { return }
            installIfNeeded(on: type(of: container))
        } else {
            enabledWindows.remove(window)
        }
    }

    static func shouldFilter(_ view: NSView) -> NSWindow? {
        guard let window = view.window, enabledWindows.contains(window) else { return nil }
        return window
    }

    static func allowsTitlebarHit(
        _ hit: NSView,
        at pointInSuperview: NSPoint,
        in container: NSView,
        window: NSWindow
    ) -> Bool {
        let buttons: [NSView] = MainWindowReference.buttonTypes.compactMap {
            guard let button = window.standardWindowButton($0), !button.isHidden else { return nil }
            return button
        }
        guard !buttons.isEmpty else { return false }
        if buttons.contains(where: { hit === $0 || hit.isDescendant(of: $0) }) {
            return true
        }
        let pointInContainer = container.convert(pointInSuperview, from: container.superview)
        let trafficLightRect = buttons.reduce(into: CGRect.null) { rect, button in
            rect = rect.union(button.convert(button.bounds, to: container))
        }
        return trafficLightRect.contains(pointInContainer)
    }

    private static func titlebarContainer(in window: NSWindow) -> NSView? {
        guard let closeButton = window.standardWindowButton(.closeButton),
              let themeFrame = window.contentView?.superview
        else { return nil }
        var current: NSView? = closeButton
        while let view = current {
            if view.superview === themeFrame,
               view !== closeButton,
               view !== window.contentView,
               !(view is NSControl) {
                return view
            }
            current = view.superview
        }
        return nil
    }

    private static func installIfNeeded(on type: AnyClass) {
        let identifier = ObjectIdentifier(type)
        guard !installedClasses.contains(identifier) else { return }
        let originalSelector = #selector(NSView.hitTest(_:))
        let replacementSelector = #selector(NSView.aonsoku_titlebarHitTest(_:))
        guard let originalMethod = class_getInstanceMethod(type, originalSelector),
              let replacementMethod = class_getInstanceMethod(NSView.self, replacementSelector)
        else { return }
        let originalIMP = method_getImplementation(originalMethod)
        let replacementIMP = method_getImplementation(replacementMethod)
        guard originalIMP != replacementIMP else {
            installedClasses.insert(identifier)
            return
        }
        let originalTypes = method_getTypeEncoding(originalMethod)
        let replacementTypes = method_getTypeEncoding(replacementMethod)
        class_replaceMethod(type, replacementSelector, originalIMP, originalTypes)
        class_replaceMethod(type, originalSelector, replacementIMP, replacementTypes)
        installedClasses.insert(identifier)
    }
}

extension NSView {
    @objc fileprivate dynamic func aonsoku_titlebarHitTest(_ point: NSPoint) -> NSView? {
        guard let hit = aonsoku_titlebarHitTest(point) else { return nil }
        guard let window = MacTitlebarPassThrough.shouldFilter(self) else { return hit }
        return MacTitlebarPassThrough.allowsTitlebarHit(hit, at: point, in: self, window: window) ? hit : nil
    }
}

