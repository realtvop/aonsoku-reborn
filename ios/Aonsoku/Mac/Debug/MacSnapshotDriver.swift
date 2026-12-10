#if DEBUG
import AonsokuKit
import AppKit
import SwiftUI

/// A DEBUG-only way to look at the Mac app without a screen: launched with
/// `--snapshot-dir <dir>`, it signs in to a test server when asked, walks
/// through a script of scenes and writes each window as the window server
/// draws it to a PNG, with a text dump of its accessibility tree and of the
/// menu bar, then quits.
///
/// The sandbox only lets the app write inside its container, so a relative
/// `<dir>` is resolved against the container's temporary directory, and the
/// path used is printed on standard output.
///
///     Aonsoku.app/Contents/MacOS/Aonsoku --snapshot-dir shots \
///       --snapshot-server http://127.0.0.1:47533 --snapshot-user qa \
///       --snapshot-password qa [--snapshot-scenes home,album] [--snapshot-keep-session] \
///       [--snapshot-appearance dark]
@MainActor
final class MacSnapshotDriver {
    struct Options {
        var directory: URL
        var server: String?
        var username = "qa"
        var password = "qa"
        var scenes: Set<String>?
        var keepsSession = false
        /// Brings the app to the front, so windows draw as key: prominent
        /// buttons and selections lose their accent color in inactive
        /// windows. Off by default, since it takes focus from the user.
        var activates = false
        /// `--snapshot-appearance dark|light` draws the app as the system
        /// would in that appearance; otherwise it follows the system.
        var appearance: NSAppearance.Name?
        var size = CGSize(width: 1280, height: 820)
    }

    /// A step of the script: something to do, how long to let it settle,
    /// and whether to capture the windows afterwards.
    struct Scene {
        let name: String
        var settle: Duration = .milliseconds(1500)
        var captures = true
        let prepare: @MainActor (MacSnapshotDriver) async -> Void
    }

    static var options: Options? = {
        let arguments = CommandLine.arguments
        func value(_ flag: String) -> String? {
            guard let index = arguments.firstIndex(of: flag), arguments.indices.contains(index + 1) else { return nil }
            return arguments[index + 1]
        }
        guard let path = value("--snapshot-dir") else { return nil }
        let directory = path.hasPrefix("/")
            ? URL(fileURLWithPath: path, isDirectory: true)
            : FileManager.default.temporaryDirectory.appendingPathComponent(path, isDirectory: true)
        var options = Options(directory: directory)
        options.server = value("--snapshot-server")
        options.username = value("--snapshot-user") ?? options.username
        options.password = value("--snapshot-password") ?? options.password
        options.scenes = value("--snapshot-scenes").map { Set($0.split(separator: ",").map(String.init)) }
        options.keepsSession = arguments.contains("--snapshot-keep-session")
        options.activates = arguments.contains("--snapshot-activate")
        options.appearance = switch value("--snapshot-appearance") {
        case "dark": .darkAqua
        case "light": .aqua
        default: nil
        }
        return options
    }()

    let options: Options
    let app: AppModel
    let router: Router
    let presentation: NowPlayingState
    private var report: [String] = []
    private var index = 0

    init(options: Options, app: AppModel, router: Router, presentation: NowPlayingState) {
        self.options = options
        self.app = app
        self.router = router
        self.presentation = presentation
    }

    /// Starts the script once the main window exists. Call once at launch.
    static func startIfRequested(app: AppModel, router: Router, presentation: NowPlayingState) {
        guard let options else { return }
        let driver = MacSnapshotDriver(options: options, app: app, router: router, presentation: presentation)
        Task { @MainActor in
            await driver.run()
            // Through the normal path, so the app delegate flushes state;
            // exit regardless when something holds termination up.
            NSApp.terminate(nil)
            try? await Task.sleep(for: .seconds(5))
            exit(0)
        }
    }

    // MARK: - Running

    private func run() async {
        if let appearance = options.appearance {
            NSApp.appearance = NSAppearance(named: appearance)
        }
        try? FileManager.default.removeItem(at: options.directory)
        try? FileManager.default.createDirectory(at: options.directory, withIntermediateDirectories: true)
        note("dir \(options.directory.path)")
        guard await waitUntil(timeout: .seconds(20), { self.mainWindow != nil }) else {
            note("no main window")
            return finish()
        }
        configureMainWindow()
        // SwiftUI builds its accessibility elements only once an assistive
        // client asks for the enhanced interface, as VoiceOver does.
        _ = NSApp.perform(
            NSSelectorFromString("accessibilitySetValue:forAttribute:"),
            with: NSNumber(value: true), with: "AXEnhancedUserInterface"
        )
        _ = await waitUntil(timeout: .seconds(10)) { self.app.session.state != .restoring }

        for scene in MacSnapshotScript.scenes {
            guard options.scenes?.contains(scene.name) ?? true else { continue }
            note("scene \(scene.name)")
            await scene.prepare(self)
            try? await Task.sleep(for: scene.settle)
            if scene.captures { capture(scene.name) }
        }
        finish()
    }

    private func finish() {
        dumpMenus(to: "menus.txt")
        let text = report.joined(separator: "\n") + "\n"
        try? text.write(to: options.directory.appendingPathComponent("report.txt"), atomically: true, encoding: .utf8)
        if !options.keepsSession, app.session.isSignedIn {
            app.signOut()
        }
        FileHandle.standardError.write(Data("snapshot-done: \(options.directory.path)\n".utf8))
    }

    func note(_ line: String) {
        report.append(line)
        FileHandle.standardError.write(Data("snapshot: \(line)\n".utf8))
    }

    // MARK: - Helpers for scenes

    /// Polls `condition` every 100 ms; returns whether it became true.
    @discardableResult
    func waitUntil(timeout: Duration, _ condition: @MainActor () -> Bool) async -> Bool {
        let clock = ContinuousClock()
        let deadline = clock.now + timeout
        while clock.now < deadline {
            if condition() { return true }
            try? await Task.sleep(for: .milliseconds(100))
        }
        return condition()
    }

    var mainWindow: NSWindow? {
        NSApp.windows.first { $0.identifier?.rawValue.hasPrefix(MacWindowID.main) == true && $0.isVisible }
            ?? NSApp.windows.first { $0.isVisible && $0.styleMask.contains(.titled) && $0.contentViewController != nil }
    }

    /// Signs in to the test server unless a session is already active.
    func signInIfNeeded() async {
        guard !app.session.isSignedIn, let server = options.server else { return }
        do {
            try await app.signIn(
                serverUrl: server, fallbackUrl: nil,
                username: options.username, password: options.password
            )
            if app.isAwaitingAccountDecision {
                try app.confirmAccountSwitch()
            }
        } catch {
            note("sign-in failed: \(error)")
        }
        await waitUntil(timeout: .seconds(10)) { self.app.session.isSignedIn }
    }

    /// Waits for the first library sync to settle.
    func waitForSync() async {
        await waitUntil(timeout: .seconds(4)) { self.app.sync.isSyncing }
        let finished = await waitUntil(timeout: .seconds(60)) { !self.app.sync.isSyncing }
        note("sync finished=\(finished) phase=\(app.sync.phase)")
    }

    /// Selects a section as its sidebar row does. SwiftUI closes the pages of
    /// a section a moment after it was selected, so a page pushed right away
    /// would not stay.
    func select(_ section: SidebarSection) async {
        router.select(section: section)
        try? await Task.sleep(for: .milliseconds(500))
    }

    /// Presses a key in the key window, as typed: through the event
    /// monitors, the menu bar's key equivalents and the responder chain.
    func press(_ characters: String, keyCode: UInt16, modifiers: NSEvent.ModifierFlags = []) {
        guard let window = mainWindow else { return }
        for type in [NSEvent.EventType.keyDown, .keyUp] {
            if let event = NSEvent.keyEvent(
                with: type, location: .zero, modifierFlags: modifiers,
                timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: window.windowNumber,
                context: nil, characters: characters, charactersIgnoringModifiers: characters,
                isARepeat: false, keyCode: keyCode
            ) {
                NSApp.sendEvent(event)
            }
        }
    }

    /// Types `text` into the window's first responder.
    func typeText(_ text: String) {
        for character in text { press(String(character), keyCode: 0) }
    }

    /// Clicks at `point` of the main window, measured from its top leading
    /// corner. Both events wait in the queue, as tables track the mouse in a
    /// loop of their own.
    func click(at point: CGPoint, modifiers: NSEvent.ModifierFlags = []) {
        guard let window = mainWindow else { return }
        let location = NSPoint(x: point.x, y: window.frame.height - point.y)
        postMouse(.leftMouseDown, at: location, modifiers: modifiers)
        postMouse(.leftMouseUp, at: location, modifiers: modifiers)
    }

    /// Clicks the middle of `row` of `table`.
    func click(row: Int, of table: NSTableView, modifiers: NSEvent.ModifierFlags = []) {
        guard let window = table.window, row >= 0 else { return note("no row \(row) to click") }
        let rect = table.convert(table.rect(ofRow: row), to: nil)
        click(at: CGPoint(x: rect.midX, y: window.frame.height - rect.midY), modifiers: modifiers)
    }

    /// Drags `row` of `table` `distance` points down and drops it there, at
    /// the pace of a hand.
    func drag(row: Int, of table: NSTableView, by distance: CGFloat) async {
        guard row >= 0 else { return note("no row \(row) to drag") }
        let rect = table.convert(table.rect(ofRow: row), to: nil)
        let start = NSPoint(x: rect.midX, y: rect.midY)
        postMouse(.leftMouseDown, at: start)
        try? await Task.sleep(for: .milliseconds(100))
        for step in 1...16 {
            postMouse(.leftMouseDragged, at: NSPoint(x: start.x, y: start.y - distance * CGFloat(step) / 16))
            try? await Task.sleep(for: .milliseconds(30))
        }
        postMouse(.leftMouseUp, at: NSPoint(x: start.x, y: start.y - distance))
    }

    /// Queues a mouse event at `location`, in the main window's coordinates.
    private func postMouse(_ type: NSEvent.EventType, at location: NSPoint, modifiers: NSEvent.ModifierFlags = []) {
        guard let window = mainWindow, let event = NSEvent.mouseEvent(
            with: type, location: location, modifierFlags: modifiers,
            timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: window.windowNumber,
            context: nil, eventNumber: 0, clickCount: 1, pressure: type == .leftMouseUp ? 0 : 1
        ) else { return }
        NSApp.postEvent(event, atStart: false)
    }

    /// Moves the pointer to `point` of the main window, measured from its top
    /// leading corner, as a mouse-moved event. Hover in a scroll view follows
    /// it while the window is key; a list's rows follow the cursor, which
    /// stays where it is.
    func hover(at point: CGPoint) {
        guard let window = mainWindow else { return }
        let location = NSPoint(x: point.x, y: window.frame.height - point.y)
        if let event = NSEvent.mouseEvent(
            with: .mouseMoved, location: location, modifierFlags: [],
            timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: window.windowNumber,
            context: nil, eventNumber: 0, clickCount: 0, pressure: 0
        ) {
            NSApp.postEvent(event, atStart: false)
        }
    }

    /// Moves the pointer to `point` on the screen, in AppKit's coordinates, as
    /// a mouse would, so that views under it show their hover state.
    func movePointer(to point: NSPoint) {
        if let height = NSScreen.screens.first?.frame.height {
            CGWarpMouseCursorPosition(CGPoint(x: point.x, y: height - point.y))
        }
        guard let window = mainWindow, let event = NSEvent.mouseEvent(
            with: .mouseMoved, location: window.convertPoint(fromScreen: point), modifierFlags: [],
            timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: window.windowNumber,
            context: nil, eventNumber: 0, clickCount: 0, pressure: 0
        ) else { return }
        NSApp.postEvent(event, atStart: false)
    }

    /// Notes the menu a right-click at `point` of the main window, measured
    /// from its top leading corner, opens, and shows it there a moment for
    /// `menu-<name>.png`. Posted right-clicks open no SwiftUI context menu,
    /// so this asks the views for it, as AppKit does.
    func noteContextMenu(_ name: String, at point: CGPoint) async {
        guard let window = mainWindow, let root = window.contentView?.superview else { return note("\(name): no window") }
        let location = NSPoint(x: point.x, y: window.frame.height - point.y)
        guard let event = NSEvent.mouseEvent(
            with: .rightMouseDown, location: location, modifierFlags: [],
            timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: window.windowNumber,
            context: nil, eventNumber: 0, clickCount: 1, pressure: 1
        ) else { return }
        let views = sequence(first: root.hitTest(root.convert(location, from: nil)) ?? root, next: \.superview)
        guard let (menu, view) = views.lazy.compactMap({ view in view.menu(for: event).map { ($0, view) } }).first else {
            return note("\(name) menu: none")
        }
        note("\(name) menu: " + menu.items.map(Self.menuItemText).joined(separator: " | "))
        // The menu tracks the mouse in a loop of its own until the timer
        // closes it. Opened from this task, it would hold up the main queue.
        let timer = Timer(timeInterval: 0.8, repeats: false) { _ in
            MainActor.assumeIsolated { self.captureMenu(name) }
            menu.cancelTracking()
        }
        RunLoop.main.add(timer, forMode: .common)
        RunLoop.main.perform { NSMenu.popUpContextMenu(menu, with: event, for: view) }
        try? await Task.sleep(for: .seconds(2))
    }

    private static func menuItemText(_ item: NSMenuItem) -> String {
        if item.isSeparatorItem { return "—" }
        var text = item.title.isEmpty ? (item.view == nil ? "(untitled)" : "(view)") : item.title
        if item.submenu != nil { text += " ▸" }
        return item.isEnabled ? text : text + " (disabled)"
    }

    /// Writes the app's open menu, a window the app does not list.
    private func captureMenu(_ name: String) {
        let pid = ProcessInfo.processInfo.processIdentifier
        let windows = CGWindowListCopyWindowInfo([.optionOnScreenOnly], kCGNullWindowID) as? [[String: Any]] ?? []
        guard let number = windows.first(where: {
            $0[kCGWindowOwnerPID as String] as? Int32 == pid && $0[kCGWindowLayer as String] as? Int ?? 0 > 0
        })?[kCGWindowNumber as String] as? UInt32 else { return note("\(name): no menu window") }
        if let data = compositedImage(number: number)?.representation(using: .png, properties: [:]) {
            try? data.write(to: options.directory.appendingPathComponent("menu-\(name).png"))
        }
    }

    /// The first text field the user can edit, the toolbar's included.
    func textField() -> NSTextField? {
        views(under: mainWindow?.contentView?.superview).lazy
            .compactMap { $0 as? NSTextField }
            .first { $0.isEditable && !$0.isHiddenOrHasHiddenAncestor }
    }

    /// The button with this title in a sheet, such as an alert's.
    func sheetButton(titled title: String) -> NSButton? {
        let sheet = NSApp.windows.first { $0.isVisible && $0.sheetParent != nil }
        return views(under: sheet?.contentView?.superview).lazy
            .compactMap { $0 as? NSButton }
            .first { $0.title == title }
    }

    /// The scroll view of the page: the largest one that scrolls vertically.
    func pageScrollView() -> NSScrollView? {
        views(under: mainWindow?.contentView)
            .compactMap { $0 as? NSScrollView }
            .filter { scrollView in
                guard !scrollView.isHiddenOrHasHiddenAncestor, let document = scrollView.documentView else { return false }
                return document.frame.height > scrollView.contentView.bounds.height
            }
            .max { $0.frame.width * $0.frame.height < $1.frame.width * $1.frame.height }
    }

    /// The page's list or table, short ones included: the largest visible
    /// table, which the sidebar is not.
    func pageTable() -> NSTableView? {
        views(under: mainWindow?.contentView)
            .compactMap { $0 as? NSTableView }
            .filter { !$0.isHiddenOrHasHiddenAncestor }
            .max { $0.frame.width * $0.frame.height < $1.frame.width * $1.frame.height }
    }

    /// The queue in Now Playing: the table furthest to the trailing side.
    func queueTable() -> NSTableView? {
        views(under: mainWindow?.contentView)
            .compactMap { $0 as? NSTableView }
            .filter { !$0.isHiddenOrHasHiddenAncestor }
            .max { $0.convert($0.visibleRect, to: nil).minX < $1.convert($1.visibleRect, to: nil).minX }
    }

    /// Scrolls `scrollView` `distance` points down as the user would, with a
    /// scroll wheel event.
    func scrollWheel(_ scrollView: NSScrollView, by distance: CGFloat) {
        guard let event = CGEvent(
            scrollWheelEvent2Source: nil, units: .pixel, wheelCount: 1, wheel1: Int32(-distance), wheel2: 0, wheel3: 0
        ).flatMap(NSEvent.init(cgEvent:)) else { return }
        scrollView.scrollWheel(with: event)
    }

    /// The sidebar's list: the visible table at the window's leading edge.
    func sidebarTable() -> NSTableView? {
        views(under: mainWindow?.contentView)
            .compactMap { $0 as? NSTableView }
            .first { !$0.isHiddenOrHasHiddenAncestor && $0.convert($0.bounds, to: nil).minX < 40 }
    }

    /// Scrolls the page `distance` points down from its top, or to its end.
    func scrollPage(to distance: CGFloat) {
        guard let scrollView = pageScrollView() else { return note("no page to scroll") }
        let clip = scrollView.contentView
        var bounds = clip.bounds
        bounds.origin.y = distance - scrollView.contentInsets.top
        clip.scroll(to: clip.constrainBoundsRect(bounds).origin)
        scrollView.reflectScrolledClipView(clip)
    }

    private func splitViewController() -> NSSplitViewController? {
        views(under: mainWindow?.contentView).lazy
            .compactMap { ($0 as? NSSplitView)?.delegate as? NSSplitViewController }
            .first
    }

    private func views(under root: NSView?) -> [NSView] {
        guard let root else { return [] }
        return [root] + root.subviews.flatMap { views(under: $0) }
    }

    /// Resizes the main window, keeping its top leading corner, no smaller
    /// than the user could make it.
    func resizeMainWindow(to size: CGSize) {
        guard let window = mainWindow else { return }
        let minimum = window.frameRect(forContentRect: CGRect(origin: .zero, size: window.contentMinSize)).size
        let size = CGSize(width: max(size.width, minimum.width), height: max(size.height, minimum.height))
        var frame = window.frame
        frame.origin.y += frame.height - size.height
        frame.size = size
        window.setFrame(frame, display: true)
    }

    /// Notes the size of the window and its toolbar, and where the sidebar and
    /// the player bar are.
    func noteLayout() {
        guard let window = mainWindow else { return }
        func text(_ rect: CGRect) -> String {
            "\(Int(rect.minX)),\(Int(rect.minY)) \(Int(rect.width))x\(Int(rect.height))"
        }
        let sidebar = splitViewController()?.splitViewItems.first.map { item in
            "\(item.isCollapsed ? "hidden" : text(item.viewController.view.frame)) "
                + "(can collapse: \(item.canCollapse), on resize: \(item.canCollapseFromWindowResize))"
        }
        note(
            "layout window \(Int(window.frame.width))x\(Int(window.frame.height)) "
                + "toolbar \(Int(window.frame.height - window.contentLayoutRect.height)) "
                + "sidebar \(sidebar ?? "none") bar \(presentation.dock.map { text($0.frame) } ?? "none")"
        )
    }

    /// Notes what has the keyboard.
    func noteFirstResponder() {
        let responder = mainWindow?.firstResponder
        let field = ((responder as? NSText)?.delegate as? NSTextField)?.placeholderString
        note("first responder \(responder.map { String(describing: type(of: $0)) } ?? "none") \(field ?? "")")
    }

    /// Chooses the menu bar item titled `title`, as a click would.
    @discardableResult
    func performMenuItem(titled title: String) -> Bool {
        func find(in menu: NSMenu) -> (NSMenu, Int)? {
            for (index, item) in menu.items.enumerated() {
                if item.title == title { return (menu, index) }
                if let submenu = item.submenu, let found = find(in: submenu) { return found }
            }
            return nil
        }
        guard let main = NSApp.mainMenu, let (menu, _) = find(in: main) else {
            note("no menu item \(title)")
            return false
        }
        // As when the menu opens: its delegate fills it and items validate.
        menu.delegate?.menuNeedsUpdate?(menu)
        menu.update()
        guard let index = menu.items.firstIndex(where: { $0.title == title }) else {
            note("no menu item \(title)")
            return false
        }
        menu.performActionForItem(at: index)
        return true
    }

    /// Notes each visible window's identifier and title.
    func noteWindows(_ label: String) {
        let windows = NSApp.windows.filter(\.isVisible).map { "\($0.identifier?.rawValue ?? "-") \"\($0.title)\"" }
        note("\(label): \(windows)")
    }

    /// Notes the selected section's pages and whether Back and Forward are available.
    func notePath() {
        let path = (router.sectionPaths[router.section] ?? []).map { "\($0)".prefix(40) }
        note("section \(router.section.storageKey) path \(path) back=\(router.canGoBack) forward=\(router.canGoForward)")
    }

    /// Notes what the player shows.
    func notePlayer() {
        let player = app.player
        let song = player.currentSong.map { "\($0.title) / \($0.artist)" } ?? "none"
        let clock = player.clock
        note(
            "player song=\(song) playing=\(player.isPlaying) radio=\(player.isRadio) "
                + "pos=\(Int(clock.position()))/\(Int(clock.duration)) shuffle=\(player.isShuffleActive) "
                + "repeat=\(player.repeatMode) volume=\(player.volume) upcoming=\(player.queue.upNext.count)"
        )
    }

    /// Notes the app's windows from front to back.
    func noteWindowOrder() {
        let numbers = NSWindow.windowNumbers(options: []) ?? []
        let windows = numbers.compactMap { NSApp.window(withWindowNumber: $0.intValue) }
        let order = windows.filter(\.isVisible).map { window in
            let kind = window.sheetParent != nil ? "sheet" : (window is NSPanel ? "panel" : "window")
            let size = "\(Int(window.frame.width))x\(Int(window.frame.height))"
            return "\(kind)(\(window.title.isEmpty ? "-" : window.title), \(size), level \(window.level.rawValue))"
        }
        note("windows front to back: \(order.joined(separator: ", "))")
        let levels = NSApp.windows.filter(\.isVisible).map { window in
            let kind = window.sheetParent != nil ? "sheet" : (window is NSPanel ? "panel" : "window")
            return "\(kind) level \(window.level.rawValue)"
        }
        note("visible window levels: \(levels.joined(separator: ", "))")
    }

    // MARK: - Capture

    private func configureMainWindow() {
        guard let window = mainWindow else { return }
        var frame = window.frame
        frame.size = options.size
        window.setFrame(frame, display: true)
        if options.activates {
            NSApp.activate()
            window.makeKeyAndOrderFront(nil)
        }
    }

    /// Writes every visible window, at 1x, with its accessibility tree.
    func capture(_ name: String) {
        index += 1
        let windows = NSApp.windows.filter { $0.isVisible && $0.frame.width > 40 && $0.frame.height > 40 }
        for (offset, window) in windows.enumerated() {
            let stem = String(format: "%02d-%@%@", index, name, offset == 0 ? "" : "-w\(offset)")
            guard let view = window.contentView?.superview ?? window.contentView else { continue }
            view.layoutSubtreeIfNeeded()
            guard let rep = compositedImage(of: window) ?? drawnImage(of: view) else { continue }
            if let data = rep.representation(using: .png, properties: [:]) {
                try? data.write(to: options.directory.appendingPathComponent("\(stem).png"))
            }
            var lines: [String] = ["window \(window.title) \(Int(window.frame.width))x\(Int(window.frame.height))"]
            // SwiftUI builds its elements when asked, under the content view.
            if let content = window.contentView {
                dumpAccessibility(content, depth: 0, into: &lines)
            }
            for child in window.accessibilityChildren() ?? [] where (child as AnyObject) !== window.contentView {
                dumpAccessibility(child, depth: 0, into: &lines)
            }
            try? (lines.joined(separator: "\n") + "\n")
                .write(to: options.directory.appendingPathComponent("\(stem).ax.txt"), atomically: true, encoding: .utf8)
            let unlabeled = lines.filter { $0.contains("UNLABELED") }
            note("captured \(stem) (\(unlabeled.count) unlabeled controls)")
        }
    }

    /// The window as the window server draws it, with Liquid Glass and the
    /// sidebar, which views do not draw into a bitmap. An app may capture its
    /// own windows without screen recording access, but the SDK no longer
    /// declares the call.
    private func compositedImage(of window: NSWindow) -> NSBitmapImageRep? {
        compositedImage(number: UInt32(window.windowNumber))
    }

    private func compositedImage(number: UInt32) -> NSBitmapImageRep? {
        typealias CreateImage = @convention(c) (CGRect, UInt32, UInt32, UInt32) -> Unmanaged<CGImage>?
        let everywhere = UnsafeMutableRawPointer(bitPattern: -2)
        guard let symbol = dlsym(everywhere, "CGWindowListCreateImage") else { return nil }
        let create = unsafeBitCast(symbol, to: CreateImage.self)
        // This window alone (1 << 3), without its shadow (1 << 0) at 1x (1 << 4).
        let image = create(.null, 1 << 3, number, 1 << 0 | 1 << 4)?.takeRetainedValue()
        return image.map { NSBitmapImageRep(cgImage: $0) }
    }

    private func drawnImage(of view: NSView) -> NSBitmapImageRep? {
        let bounds = view.bounds
        guard let rep = NSBitmapImageRep(
            bitmapDataPlanes: nil, pixelsWide: Int(bounds.width), pixelsHigh: Int(bounds.height),
            bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true, isPlanar: false,
            colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0
        ) else { return nil }
        rep.size = bounds.size
        view.cacheDisplay(in: bounds, to: rep)
        return rep
    }

    /// An accessibility string of `element`. Some system elements of macOS 27
    /// answer with an attributed string, which the typed accessors cannot
    /// bridge, so the class is checked first.
    private func accessibilityText(_ element: Any, _ name: String) -> String {
        let selector = NSSelectorFromString(name)
        guard let object = element as? NSObject, object.responds(to: selector),
              let value = object.perform(selector)?.takeUnretainedValue() else { return "" }
        return (value as? String) ?? (value as? NSAttributedString)?.string ?? ""
    }

    private func dumpAccessibility(_ element: Any, depth: Int, into lines: inout [String]) {
        guard depth < 40, let node = element as? NSAccessibilityProtocol else { return }
        let role = node.accessibilityRole()?.rawValue ?? "?"
        let label = accessibilityText(element, "accessibilityLabel")
        let title = accessibilityText(element, "accessibilityTitle")
        let value = accessibilityText(element, "accessibilityValue")
        let interesting: Set<String> = [
            "AXButton", "AXCheckBox", "AXPopUpButton", "AXMenuButton", "AXSlider", "AXRadioButton",
            "AXTextField", "AXLink", "AXIncrementor", "AXDisclosureTriangle", "AXSegmentedControl",
        ]
        let isControl = interesting.contains(role)
        var flag = ""
        if isControl, label.isEmpty, title.isEmpty {
            // Where it is and what else it says, to find it on the PNG.
            let frame = node.accessibilityFrame()
            let help = accessibilityText(element, "accessibilityHelp")
            let identifier = accessibilityText(element, "accessibilityIdentifier")
            flag = " UNLABELED at \(Int(frame.minX)),\(Int(frame.minY)) \(Int(frame.width))x\(Int(frame.height))"
                + (help.isEmpty ? "" : " help=\(help)") + (identifier.isEmpty ? "" : " id=\(identifier)")
        }
        if isControl || !label.isEmpty || !title.isEmpty || role == "AXStaticText" || role == "AXRow" {
            let text = [label, title, value].filter { !$0.isEmpty }.joined(separator: " | ")
            lines.append(String(repeating: "  ", count: depth) + "\(role) \(text)\(flag)")
        }
        for child in node.accessibilityChildren() ?? [] {
            dumpAccessibility(child, depth: depth + 1, into: &lines)
        }
    }

    func dumpMenus(to name: String) {
        guard let menu = NSApp.mainMenu else { return }
        var lines: [String] = []
        func walk(_ menu: NSMenu, depth: Int) {
            // As when the menu opens: its delegate fills it and items validate.
            menu.delegate?.menuNeedsUpdate?(menu)
            menu.update()
            for item in menu.items {
                if item.isSeparatorItem {
                    lines.append(String(repeating: "  ", count: depth) + "—")
                    continue
                }
                var shortcut = ""
                if !item.keyEquivalent.isEmpty {
                    let flags = item.keyEquivalentModifierMask
                    shortcut = (flags.contains(.control) ? "⌃" : "") + (flags.contains(.option) ? "⌥" : "")
                        + (flags.contains(.shift) ? "⇧" : "") + (flags.contains(.command) ? "⌘" : "")
                        + (item.keyEquivalent == " " ? "Space" : item.keyEquivalent)
                }
                let state = item.isEnabled ? "" : " (disabled)"
                let check = item.state == .on ? " ✓" : ""
                lines.append(String(repeating: "  ", count: depth) + item.title + (shortcut.isEmpty ? "" : "  [\(shortcut)]") + state + check)
                if let submenu = item.submenu { walk(submenu, depth: depth + 1) }
            }
        }
        walk(menu, depth: 0)
        try? (lines.joined(separator: "\n") + "\n")
            .write(to: options.directory.appendingPathComponent(name), atomically: true, encoding: .utf8)
    }
}
#endif
