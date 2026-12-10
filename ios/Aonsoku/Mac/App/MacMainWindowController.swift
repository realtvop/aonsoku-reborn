import AonsokuKit
import AppKit

/// What the root's current screen gives the main window: its toolbar, and
/// what it does as the window enters or leaves full screen.
@MainActor
protocol MacWindowChrome: AnyObject {
    /// The screen's toolbar, or nil when SwiftUI bridges the screen's own
    /// toolbar and title into the window. A unified toolbar, even an empty
    /// one, puts the traffic lights in their concentric sidebar position.
    var windowToolbar: NSToolbar? { get }
    func windowDidChangeFullScreen(_ window: NSWindow)
}

/// The one main window (`MacWindowID.main`): unified, transparent toolbar,
/// full-size content with a title only the signed-in shell's toolbar
/// shows, its frame saved as
/// `AonsokuMainWindow`. Closing it only orders it out, and the Dock and the
/// Window menu bring the same window back.
final class MacMainWindowController: NSWindowController, NSWindowDelegate {
    static let defaultSize = NSSize(width: 1200, height: 780)
    /// Pages of at least 860 × 560 under the 52pt toolbar.
    static let minimumSize = NSSize(width: 860, height: 560 + 52)

    private let root: MacRootViewController

    init(context: AppContext, presentation: NowPlayingState) {
        let window = MacMainWindow(
            contentRect: NSRect(origin: .zero, size: Self.defaultSize),
            styleMask: [.titled, .closable, .miniaturizable, .resizable, .fullSizeContentView],
            backing: .buffered,
            defer: false
        )
        window.identifier = NSUserInterfaceItemIdentifier(MacWindowID.main)
        window.title = AppInfo.name
        window.titleVisibility = .hidden
        window.titlebarAppearsTransparent = true
        window.titlebarSeparatorStyle = .none
        window.toolbarStyle = .unified
        window.isReleasedWhenClosed = false
        // The Window menu has its own item for it.
        window.isExcludedFromWindowsMenu = true
        window.tabbingMode = .disallowed
        window.collectionBehavior.insert(.fullScreenPrimary)
        root = MacRootViewController(context: context, presentation: presentation)
        super.init(window: window)
        window.delegate = self
        root.prepare(window)
        window.contentViewController = root
        window.contentMinSize = Self.minimumSize
        window.setContentSize(Self.defaultSize)
        window.center()
        // Saved in the user's defaults, so the frame comes back even when
        // the system does not restore windows.
        window.setFrameAutosaveName("AonsokuMainWindow")
        ThemeRuntime.shared.apply(to: window)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) is not supported")
    }

    // MARK: Full screen

    func windowDidEnterFullScreen(_ notification: Notification) {
        guard let window else { return }
        root.chrome?.windowDidChangeFullScreen(window)
    }

    func windowDidExitFullScreen(_ notification: Notification) {
        guard let window else { return }
        root.chrome?.windowDidChangeFullScreen(window)
    }
}

/// The main window. Esc goes to `cancelHandler` once no view used it, as
/// AppKit sends `cancelOperation(_:)` up the responder chain.
final class MacMainWindow: NSWindow {
    /// True when it handled Esc.
    var cancelHandler: (() -> Bool)?

    override func cancelOperation(_ sender: Any?) {
        if cancelHandler?() == true { return }
        if NSWindow.instancesRespond(to: #selector(NSResponder.cancelOperation(_:))) {
            super.cancelOperation(sender)
        }
    }
}

/// The toolbar of a screen that shows no items of its own.
@MainActor
enum MacEmptyToolbar {
    static func make(identifier: String) -> NSToolbar {
        let toolbar = NSToolbar(identifier: identifier)
        toolbar.displayMode = .iconOnly
        toolbar.allowsUserCustomization = false
        return toolbar
    }
}
