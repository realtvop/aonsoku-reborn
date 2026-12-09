import AonsokuKit
import AppKit
import Perception
import SwiftUI

/// What the shell's toolbar shows of the page on top.
@MainActor
@Perceptible
final class MacShellState {
    var topBar: MacTopBar?
}

/// The signed-in window's toolbar. Over the sidebar: the three window
/// controls in full screen, where AppKit hides its own, and the chevron that
/// closes Now Playing while it covers the window. Over the detail column:
/// Back while the section has a previous page, the page's inline title,
/// and at the trailing end the page's actions and its filter field. The
/// page's items step aside while Now Playing covers it.
///
/// The toolbar scales an item in or out whenever it shows or hides it, and
/// lays a shown item out at its old width for the first frames, so Back,
/// the title and the actions never hide from page to page: Back and the
/// title share one item, and the actions shrink to nothing.
final class MacShellToolbar: NSObject, NSToolbarDelegate, NSSearchFieldDelegate {
    private enum ID {
        static let windowControls = NSToolbarItem.Identifier("github.realtvop.aonsoku.windowControls")
        static let closeNowPlaying = NSToolbarItem.Identifier("github.realtvop.aonsoku.closeNowPlaying")
        static let separator = NSToolbarItem.Identifier("github.realtvop.aonsoku.sidebarSeparator")
        static let navigation = NSToolbarItem.Identifier("github.realtvop.aonsoku.navigation")
        static let actions = NSToolbarItem.Identifier("github.realtvop.aonsoku.actions")
        static let filter = NSToolbarItem.Identifier("github.realtvop.aonsoku.filter")
    }

    let toolbar = NSToolbar(identifier: "AonsokuMainWindowToolbar")
    private let shell: MacShellEnvironment
    private let state: MacShellState
    private weak var splitView: NSSplitView?
    private var router: Router { shell.context.router }

    private var windowControlsItem: NSToolbarItem?
    private var closeItem: NSToolbarItem?
    private var navigationItem: NSToolbarItem?
    private lazy var navigationView = MacToolbarNavigationView(target: self, action: #selector(goBack))
    private var actionsItem: NSToolbarItem?
    private var actionsHost: NSView?
    private var actionsWidth: NSLayoutConstraint?
    private var filterItem: NSSearchToolbarItem?
    private var filter: MacTopBarFilter?
    private var filterFocusRequests = 0
    /// The page whose title shows, and whether it shows.
    private var titlePage: ObjectIdentifier?
    private var titleIsVisible: Bool?
    private let windowControls = MacFullScreenWindowControls()

    /// The window is in full screen, where the toolbar shows the window
    /// controls.
    var isFullScreen = false {
        didSet { windowControlsItem?.isHidden = !isFullScreen }
    }

    init(shell: MacShellEnvironment, state: MacShellState, splitView: NSSplitView) {
        self.shell = shell
        self.state = state
        self.splitView = splitView
        super.init()
        toolbar.delegate = self
        toolbar.displayMode = .iconOnly
        toolbar.allowsUserCustomization = false
        toolbar.autosavesConfiguration = false
        let router = router
        let t = shell.context.t
        observe { [weak self] in
            guard let self else { return }
            self.update(router: router, topBar: self.state.topBar)
            self.retitle(t)
        }
        filterFocusRequests = peek { router.filterFocusRequests }
        observe { [weak self] in
            let requests = router.filterFocusRequests
            guard let self, requests != self.filterFocusRequests else { return }
            self.filterFocusRequests = requests
            // After Now Playing, which Find closes, gives the field back.
            DispatchQueue.main.async { [weak self] in self?.focusFilter() }
        }
    }

    var windowControlsView: MacFullScreenWindowControls { windowControls }

    // MARK: Updating

    private func update(router: Router, topBar: MacTopBar?) {
        let isCovered = router.isNowPlayingPresented
        let title = topBar.map { $0.hidesTitle ? MacTopBarTitle() : $0.title } ?? MacTopBarTitle()
        let filter = topBar?.filter
        closeItem?.isHidden = !isCovered
        navigationItem?.isHidden = isCovered
        // From the page, which comes a moment after the router's path, so
        // that Back and the title change together.
        navigationView.showsBack = topBar?.showsBack ?? false
        // The title fades as the page's own scrolls in or out, and changes
        // at once with the page and when the page first names itself.
        let page = topBar.map(ObjectIdentifier.init)
        if titlePage != page || titleIsVisible != title.isVisible {
            let animate = titlePage == page && navigationView.title == title.text && titleIsVisible != nil
            titlePage = page
            titleIsVisible = title.isVisible
            navigationView.setTitleVisible(title.isVisible, animated: animate)
        }
        navigationView.title = title.text
        actionsItem?.isHidden = isCovered
        // Once the actions have drawn, as wide as they are.
        DispatchQueue.main.async { [weak self] in self?.fitActions() }
        self.filter = filter
        if let filterItem {
            // A search item keeps its width while shown: it hides instead.
            filterItem.isHidden = isCovered || filter == nil
            if let filter {
                let field = filterItem.searchField
                field.placeholderString = filter.prompt
                filterItem.label = filter.prompt
                let text = filter.text.wrappedValue
                if field.stringValue != text { field.stringValue = text }
            }
        }
    }

    private func retitle(_ t: Localizer) {
        navigationView.backLabel = t("navigation.back")
        let close = t("native.mac.player.hideNowPlaying")
        closeItem?.label = close
        closeItem?.toolTip = close
        (closeItem?.view as? NSButton)?.setAccessibilityLabel(close)
    }

    // MARK: Items

    func toolbarDefaultItemIdentifiers(_ toolbar: NSToolbar) -> [NSToolbarItem.Identifier] {
        [ID.windowControls, ID.closeNowPlaying, ID.separator, ID.navigation, .flexibleSpace, ID.actions, ID.filter]
    }

    func toolbarAllowedItemIdentifiers(_ toolbar: NSToolbar) -> [NSToolbarItem.Identifier] {
        toolbarDefaultItemIdentifiers(toolbar)
    }

    func toolbar(
        _ toolbar: NSToolbar,
        itemForItemIdentifier itemIdentifier: NSToolbarItem.Identifier,
        willBeInsertedIntoToolbar flag: Bool
    ) -> NSToolbarItem? {
        let item: NSToolbarItem
        switch itemIdentifier {
        case ID.windowControls:
            item = NSToolbarItem(itemIdentifier: itemIdentifier)
            item.view = windowControls
            item.isBordered = false
            item.isHidden = !isFullScreen
            windowControlsItem = item
        case ID.closeNowPlaying:
            item = NSToolbarItem(itemIdentifier: itemIdentifier)
            item.view = makeCloseButton()
            item.isBordered = false
            closeItem = item
        case ID.separator:
            guard let splitView else { return nil }
            return NSTrackingSeparatorToolbarItem(identifier: itemIdentifier, splitView: splitView, dividerIndex: 0)
        case ID.navigation:
            item = NSToolbarItem(itemIdentifier: itemIdentifier)
            item.view = navigationView
            item.isBordered = false
            item.visibilityPriority = .high
            navigationItem = item
        case ID.actions:
            item = NSToolbarItem(itemIdentifier: itemIdentifier)
            let host = NSHostingView(rootView: shell.hosted(MacTopBarActionsView(state: state)))
            host.sceneBridgingOptions = []
            let width = host.widthAnchor.constraint(equalToConstant: 0)
            width.isActive = true
            actionsHost = host
            actionsWidth = width
            item.view = host
            item.isBordered = false
            item.visibilityPriority = .high
            actionsItem = item
        case ID.filter:
            let search = NSSearchToolbarItem(itemIdentifier: itemIdentifier)
            search.preferredWidthForSearchField = MacToolbarLayout.filterWidth
            // As wide as the SwiftUI bar's capsule, which did not grow.
            search.searchField.widthAnchor.constraint(equalToConstant: MacToolbarLayout.filterWidth).isActive = true
            search.resignsFirstResponderWithCancel = true
            search.searchField.sendsSearchStringImmediately = true
            search.searchField.target = self
            search.searchField.action = #selector(filterChanged(_:))
            search.searchField.delegate = self
            filterItem = search
            item = search
        default:
            return nil
        }
        // What the page and the router say now.
        DispatchQueue.main.async { [weak self] in self?.refresh() }
        return item
    }

    private func fitActions() {
        guard let actionsHost, let actionsWidth else { return }
        let width = max(actionsHost.intrinsicContentSize.width, 0)
        if abs(actionsWidth.constant - width) > 0.5 { actionsWidth.constant = width }
    }

    private func refresh() {
        let router = router
        let state = state
        peek {
            update(router: router, topBar: state.topBar)
            retitle(shell.context.t)
        }
    }

    /// Drawn as the controls of Now Playing, which is dark in every theme.
    private func makeCloseButton() -> NSButton {
        let button = NSButton.macToolbarRoundButton(symbol: "chevron.down", target: self, action: #selector(closeNowPlaying))
        button.appearance = NSAppearance(named: .darkAqua)
        if #available(macOS 26, *) {
            button.translatesAutoresizingMaskIntoConstraints = false
            NSLayoutConstraint.activate([
                button.widthAnchor.constraint(equalToConstant: MacToolbarNavigationView.buttonSize),
                button.heightAnchor.constraint(equalToConstant: MacToolbarNavigationView.buttonSize),
            ])
        }
        return button
    }

    // MARK: Actions

    @objc private func goBack() {
        router.goBack()
    }

    @objc private func closeNowPlaying() {
        router.isNowPlayingPresented = false
    }

    @objc private func filterChanged(_ sender: NSSearchField) {
        guard let filter, filter.text.wrappedValue != sender.stringValue else { return }
        filter.text.wrappedValue = sender.stringValue
    }

    /// Return in a field that searches on it.
    func control(_ control: NSControl, textView: NSTextView, doCommandBy selector: Selector) -> Bool {
        guard selector == #selector(NSResponder.insertNewline(_:)), let onSubmit = filter?.onSubmit else {
            return false
        }
        onSubmit()
        return true
    }

    private func focusFilter() {
        guard let filterItem, filter != nil, !filterItem.isHidden else { return }
        filterItem.beginSearchInteraction()
    }
}

/// The page's actions, built in the page.
private struct MacTopBarActionsView: View {
    let state: MacShellState

    var body: some View {
        HStack(spacing: 8) {
            ForEach(state.topBar?.actions ?? []) { actions in
                actions.view
            }
        }
        .fixedSize()
    }
}

/// The close, minimize and exit-full-screen buttons a full-screen window
/// shows in its toolbar: AppKit only shows its own with the menu bar.
/// Closing and minimizing leave full screen first.
final class MacFullScreenWindowControls: NSView {
    private static let kinds: [NSWindow.ButtonType] = [.closeButton, .miniaturizeButton, .zoomButton]
    private var actionAfterExit: NSWindow.ButtonType?
    /// The window they control: in full screen the toolbar is in a window
    /// of its own.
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

extension NSButton {
    /// A round glass button as tall as the toolbar's.
    static func macToolbarRoundButton(symbol: String, target: AnyObject, action: Selector) -> NSButton {
        let button = NSButton(
            image: NSImage(systemSymbolName: symbol, accessibilityDescription: nil) ?? NSImage(),
            target: target,
            action: action
        )
        if #available(macOS 26, *) {
            button.bezelStyle = .glass
            button.borderShape = .circle
            button.controlSize = .extraLarge
        } else {
            button.bezelStyle = .texturedRounded
        }
        return button
    }
}

/// Back and the page's inline title, where the SwiftUI top bar set them:
/// Back 14pt into the column and the title at the page's 32pt margin, or
/// 11pt past Back.
private final class MacToolbarNavigationView: NSView {
    static let buttonSize: CGFloat = 36
    /// The toolbar sets its first item 4pt into the column, and the label
    /// sets its text 3pt in.
    private static let backX: CGFloat = 10
    private static let titleX: CGFloat = 25
    private static let titleXPastBack: CGFloat = 54

    private let backButton: NSButton
    private let label = NSTextField(labelWithString: "")
    private var minimumWidth: NSLayoutConstraint!

    var showsBack = false {
        didSet {
            guard showsBack != oldValue else { return }
            backButton.isHidden = !showsBack
            resize()
        }
    }

    var title = "" {
        didSet {
            guard title != oldValue else { return }
            label.stringValue = title
            resize()
        }
    }

    var backLabel = "" {
        didSet {
            guard backLabel != oldValue else { return }
            backButton.toolTip = backLabel
            backButton.setAccessibilityLabel(backLabel)
        }
    }

    init(target: AnyObject, action: Selector) {
        backButton = .macToolbarRoundButton(symbol: "chevron.backward", target: target, action: action)
        super.init(frame: NSRect(x: 0, y: 0, width: Self.titleX, height: Self.buttonSize))
        backButton.isHidden = true
        label.font = .display(.inline)
        label.textColor = .labelColor
        label.lineBreakMode = .byTruncatingTail
        label.setAccessibilityRole(.staticText)
        label.setAccessibilityElement(false)
        addSubview(backButton)
        addSubview(label)
        // The toolbar sizes an item from its fitting size up to its
        // intrinsic one: it may narrow the title, down to Back, rather than
        // move the item into the overflow menu.
        setContentCompressionResistancePriority(NSLayoutConstraint.Priority(1), for: .horizontal)
        setContentHuggingPriority(.required, for: .horizontal)
        minimumWidth = widthAnchor.constraint(greaterThanOrEqualToConstant: Self.titleX)
        minimumWidth.isActive = true
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) is not supported")
    }

    private var titleX: CGFloat { showsBack ? Self.titleXPastBack : Self.titleX }

    private func resize() {
        minimumWidth.constant = titleX
        invalidateIntrinsicContentSize()
        needsLayout = true
    }

    func setTitleVisible(_ isVisible: Bool, animated: Bool) {
        label.setAccessibilityElement(isVisible)
        let alpha: CGFloat = isVisible ? 1 : 0
        guard animated else {
            label.layer?.removeAllAnimations()
            label.alphaValue = alpha
            return
        }
        NSAnimationContext.runAnimationGroup { context in
            context.duration = 0.2
            label.animator().alphaValue = alpha
        }
    }

    /// As wide as the label's cell draws the title whole: the label's own
    /// intrinsic width leaves out the cell's padding, which cut the title off.
    override var intrinsicContentSize: NSSize {
        let width = title.isEmpty ? 0 : ceil(label.cell?.cellSize.width ?? label.intrinsicContentSize.width)
        return NSSize(width: titleX + width, height: Self.buttonSize)
    }

    override func layout() {
        super.layout()
        let middle = bounds.midY
        backButton.frame = CGRect(
            x: Self.backX, y: middle - Self.buttonSize / 2,
            width: Self.buttonSize, height: Self.buttonSize
        )
        let height = label.intrinsicContentSize.height
        label.frame = CGRect(
            x: titleX, y: (middle - height / 2).rounded(),
            width: max(bounds.width - titleX, 0), height: height
        )
    }

    /// Only Back takes the mouse: the title is empty toolbar to it.
    override func hitTest(_ point: NSPoint) -> NSView? {
        let hit = super.hitTest(point)
        return hit?.isDescendant(of: backButton) == true ? hit : nil
    }
}
