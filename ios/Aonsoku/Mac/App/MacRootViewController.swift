import AonsokuKit
import AppKit

/// The main window's content: restoring, sign-in or the signed-in shell,
/// crossfading as the session changes, as the iOS `RootViewController`
/// does. A sign-in waiting for the user to decide about the library already
/// on this device keeps the sign-in screen, and its fields, up. It also asks
/// about that library (`MacAccountSwitchAlert`), offers the Electron app's
/// data over whichever screen shows, and clears the router on sign-out.
final class MacRootViewController: NSViewController {
    enum Screen: Equatable {
        case restoring
        case login
        case main
    }

    private let context: AppContext
    private let presentation: NowPlayingState
    private(set) var screen: Screen?
    private var current: NSViewController?
    private var wasSignedIn: Bool?
    private lazy var accountSwitch = MacAccountSwitchAlert(context: context)
    private var migrationSheet: MacDesktopMigrationSheetController?
    private lazy var emptyToolbar = MacEmptyToolbar.make(identifier: "AonsokuEmptyToolbar")

    /// What the current screen puts in the window.
    private(set) weak var chrome: MacWindowChrome?

    init(context: AppContext, presentation: NowPlayingState) {
        self.context = context
        self.presentation = presentation
        super.init(nibName: nil, bundle: nil)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) is not supported")
    }

    override func loadView() {
        let view = MacThemeColorView(frame: NSRect(origin: .zero, size: MacMainWindowController.defaultSize))
        view.color = .theme(.page)
        self.view = view
    }

    override func viewDidLoad() {
        super.viewDidLoad()
        show(currentScreen(), animated: false)
        let context = context
        observe { [weak self] in
            let screen = Self.screen(
                session: context.session.state,
                isAwaitingDecision: context.app.isAwaitingAccountDecision
            )
            // Built outside this closure, which would track their reads.
            DispatchQueue.main.async { [weak self] in
                guard let self, screen != self.screen else { return }
                self.show(screen, animated: true)
            }
        }
        observe { [weak self] in
            let isSignedIn = context.session.isSignedIn
            DispatchQueue.main.async { [weak self] in
                guard let self else { return }
                if self.wasSignedIn == true, !isSignedIn { context.router.reset() }
                self.wasSignedIn = isSignedIn
            }
        }
        observe { [weak self] in
            let request = context.app.pendingAccountSwitch
            DispatchQueue.main.async { [weak self] in
                guard let self, let window = self.view.window else { return }
                self.accountSwitch.update(request, in: window)
            }
        }
        observe { [weak self] in
            let isPresented = context.desktopMigration.isPresented
            DispatchQueue.main.async { [weak self] in
                self?.setMigrationSheet(presented: isPresented)
            }
        }
    }

    override func viewDidAppear() {
        super.viewDidAppear()
        applyToolbar()
        // The window may open after the alert or the sheet was asked for.
        if let window = view.window {
            accountSwitch.update(peek { context.app.pendingAccountSwitch }, in: window)
        }
        setMigrationSheet(presented: peek { context.desktopMigration.isPresented })
    }

    // MARK: Screens

    private func currentScreen() -> Screen {
        peek {
            Self.screen(session: context.session.state, isAwaitingDecision: context.app.isAwaitingAccountDecision)
        }
    }

    private static func screen(session: SessionState, isAwaitingDecision: Bool) -> Screen {
        switch session {
        case .restoring: .restoring
        case .signedOut: .login
        case .signedIn: isAwaitingDecision ? .login : .main
        }
    }

    private func makeController(for screen: Screen) -> NSViewController {
        switch screen {
        case .restoring: MacRestoringController()
        case .login: MacLoginController(context: context)
        case .main: MacShellController(context: context, presentation: presentation)
        }
    }

    private func show(_ screen: Screen, animated: Bool) {
        self.screen = screen
        let next = makeController(for: screen)
        let previous = current
        // SwiftUI keeps the title as visible as it was when its toolbar
        // arrived in the window.
        if let window = view.window { applyTitle(to: window, bridged: Self.bridges(next as? MacWindowChrome)) }
        addChild(next)
        next.view.frame = view.bounds
        next.view.autoresizingMask = [.width, .height]
        view.addSubview(next.view)
        current = next
        chrome = next as? MacWindowChrome
        applyToolbar()
        guard let previous else { return }
        let reduceMotion = NSWorkspace.shared.accessibilityDisplayShouldReduceMotion
        guard animated, view.window?.isVisible == true else {
            previous.view.removeFromSuperview()
            previous.removeFromParent()
            applyToolbar()
            return
        }
        next.view.alphaValue = 0
        NSAnimationContext.runAnimationGroup { animation in
            animation.duration = reduceMotion ? 0.2 : 0.4
            animation.timingFunction = CAMediaTimingFunction(name: .easeInEaseOut)
            next.view.animator().alphaValue = 1
            previous.view.animator().alphaValue = 0
        } completionHandler: {
            MainActor.assumeIsolated {
                previous.view.removeFromSuperview()
                previous.removeFromParent()
                // A leaving SwiftUI toolbar may have put its own back.
                self.applyToolbar()
            }
        }
    }

    /// Shows the title of a first screen that bridges its toolbar before
    /// `window` takes the screen.
    func prepare(_ window: NSWindow) {
        loadViewIfNeeded()
        applyTitle(to: window, bridged: Self.bridges(chrome))
    }

    /// The screen's toolbar, or the one SwiftUI bridges from it.
    private func applyToolbar() {
        guard let window = view.window else { return }
        let bridged = Self.bridges(chrome)
        applyTitle(to: window, bridged: bridged)
        if !bridged {
            let toolbar = chrome?.windowToolbar ?? emptyToolbar
            if window.toolbar !== toolbar { window.toolbar = toolbar }
        }
        chrome?.windowDidChangeFullScreen(window)
    }

    private static func bridges(_ chrome: MacWindowChrome?) -> Bool {
        guard let chrome else { return false }
        return chrome.windowToolbar == nil
    }

    /// A bridged toolbar shows its page's title; other screens show none.
    private func applyTitle(to window: NSWindow, bridged: Bool) {
        let visibility: NSWindow.TitleVisibility = bridged ? .visible : .hidden
        if window.titleVisibility != visibility { window.titleVisibility = visibility }
        if !bridged, window.title != AppInfo.name { window.title = AppInfo.name }
    }

    // MARK: Desktop migration

    /// Over the sign-in screen and the main one that replaces it.
    private func setMigrationSheet(presented: Bool) {
        if presented, migrationSheet == nil, view.window != nil {
            let sheet = MacDesktopMigrationSheetController(context: context)
            migrationSheet = sheet
            presentAsSheet(sheet)
        } else if !presented, let sheet = migrationSheet {
            migrationSheet = nil
            dismiss(sheet)
        }
    }
}

/// The page color behind the window while the session restores.
private final class MacRestoringController: NSViewController {
    override func loadView() {
        let view = MacThemeColorView()
        view.color = .theme(.page)
        self.view = view
    }
}

/// A view filled with a color that follows the window's appearance and the
/// theme, resolved again as either changes.
final class MacThemeColorView: NSView {
    var color: NSColor? {
        didSet { needsDisplay = true }
    }

    override var wantsUpdateLayer: Bool { true }

    override init(frame: NSRect) {
        super.init(frame: frame)
        wantsLayer = true
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) is not supported")
    }

    override func updateLayer() {
        var resolved: CGColor?
        effectiveAppearance.performAsCurrentDrawingAppearance {
            resolved = color?.cgColor
        }
        layer?.backgroundColor = resolved
    }

    override func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        needsDisplay = true
    }
}

// MARK: - Sign-in

/// The sign-in screen, still the shared SwiftUI `LoginView`, with the
/// language menu in the window's toolbar.
private final class MacLoginController: NSViewController, MacWindowChrome, NSToolbarDelegate, NSMenuDelegate {
    private static let languageItem = NSToolbarItem.Identifier("github.realtvop.aonsoku.language")

    private let context: AppContext
    private let page: NSViewController
    private lazy var toolbar: NSToolbar = {
        let toolbar = MacEmptyToolbar.make(identifier: "AonsokuLoginToolbar")
        toolbar.delegate = self
        return toolbar
    }()
    private weak var languageItem: NSMenuToolbarItem?

    init(context: AppContext) {
        self.context = context
        let page = MacHostedPage(LoginView(), context: context)
        // Its language menu is the toolbar item below.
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

    override func viewDidLoad() {
        super.viewDidLoad()
        let t = context.t
        observe { [weak self] in
            let title = t("menu.language")
            self?.languageItem?.label = title
            self?.languageItem?.toolTip = title
        }
    }

    var windowToolbar: NSToolbar? { toolbar }

    /// A full-screen window shows the toolbar on a bar of its own.
    func windowDidChangeFullScreen(_ window: NSWindow) {
        let isTransparent = !window.styleMask.contains(.fullScreen)
        if window.titlebarAppearsTransparent != isTransparent {
            window.titlebarAppearsTransparent = isTransparent
        }
    }

    // MARK: Toolbar

    func toolbarDefaultItemIdentifiers(_ toolbar: NSToolbar) -> [NSToolbarItem.Identifier] {
        [.flexibleSpace, Self.languageItem]
    }

    func toolbarAllowedItemIdentifiers(_ toolbar: NSToolbar) -> [NSToolbarItem.Identifier] {
        toolbarDefaultItemIdentifiers(toolbar)
    }

    func toolbar(
        _ toolbar: NSToolbar,
        itemForItemIdentifier itemIdentifier: NSToolbarItem.Identifier,
        willBeInsertedIntoToolbar flag: Bool
    ) -> NSToolbarItem? {
        guard itemIdentifier == Self.languageItem else { return nil }
        let item = NSMenuToolbarItem(itemIdentifier: itemIdentifier)
        let title = peek { context.t("menu.language") }
        item.image = NSImage(systemSymbolName: "globe", accessibilityDescription: title)
        item.label = title
        item.toolTip = title
        item.showsIndicator = false
        let menu = NSMenu()
        menu.delegate = self
        item.menu = menu
        languageItem = item
        return item
    }

    /// The languages, with a checkmark on the one in use.
    func menuNeedsUpdate(_ menu: NSMenu) {
        menu.removeAllItems()
        let current = context.t.language.code
        for language in AppLanguage.all {
            let item = NSMenuItem(
                title: "\(language.flagEmoji)  \(language.nativeName)",
                action: #selector(chooseLanguage(_:)),
                keyEquivalent: ""
            )
            item.target = self
            item.representedObject = language.code
            item.state = language.code == current ? .on : .off
            menu.addItem(item)
        }
    }

    @objc private func chooseLanguage(_ sender: NSMenuItem) {
        guard let code = sender.representedObject as? String else { return }
        context.settings.update { $0.languageCode = code }
    }
}

// MARK: - Account switch

/// Asks before a sign-in replaces or adopts the library on this device,
/// while `AppModel` holds a pending account switch. When erasing or keeping
/// fails, the request stays pending: the error shows as a toast and the
/// alert comes back, so the user can try again or cancel.
@MainActor
private final class MacAccountSwitchAlert {
    private let context: AppContext
    private var alert: NSAlert?
    private var shown: AccountSwitchRequest?

    init(context: AppContext) {
        self.context = context
    }

    func update(_ request: AccountSwitchRequest?, in window: NSWindow) {
        guard let request else {
            close(in: window)
            return
        }
        guard shown != request else { return }
        close(in: window)
        present(request, in: window)
    }

    private func close(in window: NSWindow) {
        guard let alert else { return }
        self.alert = nil
        shown = nil
        window.endSheet(alert.window)
    }

    private func present(_ request: AccountSwitchRequest, in window: NSWindow) {
        let t = context.t
        let alert = NSAlert()
        alert.messageText = title(for: request)
        alert.informativeText = message(for: request)
        let app = context.app
        var actions: [() -> Void] = []
        if request.canKeepLibrary {
            alert.addButton(withTitle: t("native.accountSwitch.keep"))
            actions.append { [weak self] in self?.decide { try app.keepLibraryData() } }
        }
        let erase = alert.addButton(withTitle: t("native.accountSwitch.erase"))
        erase.hasDestructiveAction = true
        if actions.isEmpty {
            // A destructive first button takes no Return.
            erase.keyEquivalent = ""
        }
        actions.append { [weak self] in self?.decide { try app.confirmAccountSwitch() } }
        let cancel = alert.addButton(withTitle: t("generic.cancel"))
        cancel.keyEquivalent = "\u{1b}"
        actions.append { app.cancelAccountSwitch() }
        self.alert = alert
        shown = request
        alert.beginSheetModal(for: window) { [weak self] response in
            MainActor.assumeIsolated {
                guard let self, self.alert === alert else { return }
                self.alert = nil
                self.shown = nil
                let index = response.rawValue - NSApplication.ModalResponse.alertFirstButtonReturn.rawValue
                if actions.indices.contains(index) { actions[index]() }
            }
        }
    }

    private func decide(_ decision: () throws -> Void) {
        do {
            try decision()
            Task {
                do {
                    try await context.app.waitForAccountTransition()
                    context.toasts.success("toast.server.success")
                } catch {
                    showDecisionError(error)
                }
            }
        } catch {
            showDecisionError(error)
        }
    }

    private func showDecisionError(_ error: Error) {
        context.toasts.show(error: error)
        Task { [weak self] in
            try? await Task.sleep(for: .seconds(1))
            guard let self, let request = self.context.app.pendingAccountSwitch,
                  let window = MacAppDelegate.shared.mainWindow else { return }
            self.update(request, in: window)
        }
    }

    private func title(for request: AccountSwitchRequest) -> String {
        let t = context.t
        return switch request.reason {
        case .differentAccount: t("native.accountSwitch.different.title")
        case .differentServer: t("native.accountSwitch.server.title")
        case .unknownOwner: t("native.accountSwitch.unknown.title")
        }
    }

    private func message(for request: AccountSwitchRequest) -> String {
        let t = context.t
        let user = request.username
        let server = Formatters.server(request.serverUrl)
        switch request.reason {
        case let .differentAccount(previousServer, previousUsername):
            return t("native.accountSwitch.different.message", [
                "user": user,
                "server": server,
                "previousUser": previousUsername,
                "previousServer": Formatters.server(previousServer),
            ])
        case let .differentServer(previousServer):
            return t("native.accountSwitch.server.message", [
                "user": user,
                "server": server,
                "previousServer": Formatters.server(previousServer),
            ])
        case .unknownOwner:
            return t("native.accountSwitch.unknown.message", [
                "user": user,
                "server": server,
            ])
        }
    }
}

private extension AccountSwitchRequest {
    /// Another user's library is never adopted, so keeping it is offered
    /// only when the library could be this account's.
    var canKeepLibrary: Bool {
        switch reason {
        case .differentAccount: false
        case .differentServer, .unknownOwner: true
        }
    }
}
