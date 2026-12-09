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
final class MacShellToolbar: NSObject, NSToolbarDelegate, NSSearchFieldDelegate {
    private enum ID {
        static let windowControls = NSToolbarItem.Identifier("github.realtvop.aonsoku.windowControls")
        static let closeNowPlaying = NSToolbarItem.Identifier("github.realtvop.aonsoku.closeNowPlaying")
        static let separator = NSToolbarItem.Identifier("github.realtvop.aonsoku.sidebarSeparator")
        static let back = NSToolbarItem.Identifier("github.realtvop.aonsoku.back")
        static let title = NSToolbarItem.Identifier("github.realtvop.aonsoku.title")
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
    private var backItem: NSToolbarItem?
    private var titleItem: NSToolbarItem?
    private let titleLabel = NSTextField(labelWithString: "")
    private lazy var titleView = MacToolbarTitleView(label: titleLabel)
    private var actionsItem: NSToolbarItem?
    private var actionsHost: NSView?
    private var actionsWidth: NSLayoutConstraint?
    private var filterItem: NSSearchToolbarItem?
    private var filter: MacTopBarFilter?
    private var filterFocusRequests = 0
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
        titleLabel.font = .display(.inline)
        titleLabel.textColor = .labelColor
        titleLabel.lineBreakMode = .byTruncatingTail
        titleLabel.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        titleLabel.setAccessibilityRole(.staticText)
        let router = router
        let t = shell.context.t
        observe { [weak self] in
            guard let self else { return }
            let topBar = self.state.topBar
            self.update(
                isCovered: router.isNowPlayingPresented,
                canGoBack: router.canGoBack,
                title: topBar?.title ?? MacTopBarTitle(),
                hasActions: !(topBar?.actions.isEmpty ?? true),
                filter: topBar?.filter
            )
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

    private func update(isCovered: Bool, canGoBack: Bool, title: MacTopBarTitle, hasActions: Bool, filter: MacTopBarFilter?) {
        closeItem?.isHidden = !isCovered
        backItem?.isHidden = isCovered || !canGoBack
        // Where the SwiftUI top bar set the title: at the page's margin, or
        // 11pt past Back. The toolbar sets its own items 7pt past the sidebar
        // and 6pt past Back.
        titleView.leadingInset = canGoBack ? 10 : 25
        titleItem?.isHidden = isCovered || title.text.isEmpty
        if titleLabel.stringValue != title.text {
            titleLabel.stringValue = title.text
            titleView.invalidateIntrinsicContentSize()
            titleView.needsLayout = true
        }
        titleLabel.setAccessibilityElement(title.isVisible)
        if titleIsVisible != title.isVisible {
            let animate = titleIsVisible != nil
            titleIsVisible = title.isVisible
            let alpha: CGFloat = title.isVisible ? 1 : 0
            if animate {
                NSAnimationContext.runAnimationGroup { context in
                    context.duration = 0.2
                    titleLabel.animator().alphaValue = alpha
                }
            } else {
                titleLabel.alphaValue = alpha
            }
        }
        actionsItem?.isHidden = isCovered || !hasActions
        // Once the actions have drawn: the toolbar keeps an item's first size.
        DispatchQueue.main.async { [weak self] in self?.fitActions() }
        self.filter = filter
        if let filterItem {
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
        let back = t("navigation.back")
        backItem?.label = back
        backItem?.toolTip = back
        let close = t("native.mac.player.hideNowPlaying")
        closeItem?.label = close
        closeItem?.toolTip = close
        (closeItem?.view as? NSButton)?.setAccessibilityLabel(close)
    }

    // MARK: Items

    func toolbarDefaultItemIdentifiers(_ toolbar: NSToolbar) -> [NSToolbarItem.Identifier] {
        [ID.windowControls, ID.closeNowPlaying, ID.separator, ID.back, ID.title, .flexibleSpace, ID.actions, ID.filter]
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
        case ID.back:
            item = NSToolbarItem(itemIdentifier: itemIdentifier)
            item.image = NSImage(systemSymbolName: "chevron.backward", accessibilityDescription: nil)
            item.isNavigational = true
            item.isBordered = true
            item.target = self
            item.action = #selector(goBack)
            backItem = item
        case ID.title:
            item = NSToolbarItem(itemIdentifier: itemIdentifier)
            item.view = titleView
            item.isBordered = false
            item.visibilityPriority = .low
            titleItem = item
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
            let topBar = state.topBar
            update(
                isCovered: router.isNowPlayingPresented,
                canGoBack: router.canGoBack,
                title: topBar?.title ?? MacTopBarTitle(),
                hasActions: !(topBar?.actions.isEmpty ?? true),
                filter: topBar?.filter
            )
            retitle(shell.context.t)
        }
    }

    /// Drawn as the controls of Now Playing, which is dark in every theme.
    private func makeCloseButton() -> NSButton {
        let button = NSButton(
            image: NSImage(systemSymbolName: "chevron.down", accessibilityDescription: nil) ?? NSImage(),
            target: self,
            action: #selector(closeNowPlaying)
        )
        button.appearance = NSAppearance(named: .darkAqua)
        if #available(macOS 26, *) {
            // A round glass button as tall as the toolbar's.
            button.bezelStyle = .glass
            button.borderShape = .circle
            button.controlSize = .extraLarge
            button.translatesAutoresizingMaskIntoConstraints = false
            NSLayoutConstraint.activate([
                button.widthAnchor.constraint(equalToConstant: 36),
                button.heightAnchor.constraint(equalToConstant: 36),
            ])
        } else {
            button.bezelStyle = .texturedRounded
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

/// The toolbar's title, set in by `leadingInset`.
private final class MacToolbarTitleView: NSView {
    private let label: NSTextField

    var leadingInset: CGFloat = 0 {
        didSet {
            guard leadingInset != oldValue else { return }
            invalidateIntrinsicContentSize()
            needsLayout = true
        }
    }

    init(label: NSTextField) {
        self.label = label
        super.init(frame: .zero)
        setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        addSubview(label)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) is not supported")
    }

    override var intrinsicContentSize: NSSize {
        let size = label.intrinsicContentSize
        return NSSize(width: leadingInset + size.width, height: size.height)
    }

    override func layout() {
        super.layout()
        let height = label.intrinsicContentSize.height
        label.frame = CGRect(
            x: leadingInset, y: (bounds.height - height) / 2,
            width: max(bounds.width - leadingInset, 0), height: height
        )
    }
}
