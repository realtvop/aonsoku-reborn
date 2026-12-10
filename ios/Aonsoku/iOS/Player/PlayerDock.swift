import AonsokuKit
import UIKit

// Where the collapsed player docks. The shell places these layout-only
// views; each reports its window frame as `NowPlayingState.dock`, and the
// player container draws the mini player or the iPad bar, its glass and the
// cover there.

/// The mini player's slot in the iOS 26 tab bar's bottom accessory
/// (`UITabAccessory`). The accessory places and minimizes it; this view
/// samples its presentation frame on UIKit's own updates, so the mini
/// player follows the tab bar's minimization frame by frame, and hides the
/// accessory's own glass, since the container owns the one glass surface.
/// While the iPad bar owns the dock, it stays silent.
@available(iOS 26, *)
final class PlayerAccessoryDockMarker: UIView {
    private var isInline = false
    private var isEnabled: Bool
    private let state: NowPlayingState
    private var updateLink: UIUpdateLink?
    private weak var accessoryContent: UIView?
    private var lastLayout: PlayerDockLayout?
    /// Report the next frame even if it equals the last one, because the
    /// iPad bar replaced the dock while this marker was silent.
    private var needsReport = false
    private var startWidth: CGFloat = 0
    private var startProgress: CGFloat = 0

    override var intrinsicContentSize: CGSize {
        CGSize(width: UIView.noIntrinsicMetric, height: MiniPlayerView.contentHeight)
    }

    init(state: NowPlayingState, isEnabled: Bool) {
        self.state = state
        self.isEnabled = isEnabled
        // A recycled marker starts from the last valid frame, so a closing
        // player never loses its target.
        let previous = peek { state.dock?.style == .mini ? state.dock : nil }
        lastLayout = previous
        startWidth = previous?.frame.width ?? 0
        startProgress = previous?.compactProgress ?? 0
        super.init(frame: .zero)
        isUserInteractionEnabled = false
        accessibilityElementsHidden = true
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) is not supported")
    }

    func update(isEnabled: Bool) {
        guard self.isEnabled != isEnabled else { return }
        self.isEnabled = isEnabled
        needsReport = isEnabled
        if !isEnabled { lastLayout = nil }
    }

    private func updatePlacement() {
        let isInline = traitCollection.tabAccessoryEnvironment == .inline
        guard self.isInline != isInline else { return }
        startWidth = lastLayout?.frame.width ?? bounds.width
        startProgress = lastLayout?.compactProgress ?? (self.isInline ? 1 : 0)
        self.isInline = isInline
    }

    override func didMoveToWindow() {
        super.didMoveToWindow()
        stopObserving()
        guard window != nil else { return }
        suppressAccessoryGlass()
        // Observe UIKit's existing updates; never drive an idle display loop
        // or run a second spring with a different clock from the tab bar.
        let link = UIUpdateLink(view: self) { [weak self] _, _ in
            self?.reportPresentationLayout()
        }
        link.isEnabled = true
        updateLink = link
    }

    func stopObserving() {
        updateLink?.isEnabled = false
        updateLink = nil
        accessoryContent = nil
    }

    override func layoutSubviews() {
        super.layoutSubviews()
        suppressAccessoryGlass()
    }

    private func reportPresentationLayout() {
        guard isEnabled, let window, let accessoryContent,
              isDescendant(of: accessoryContent), !bounds.isEmpty else { return }
        updatePlacement()
        // Walk each ancestor's presentation transform. The hidden accessory
        // host has no presentation layer of its own while an ancestor still
        // animates its bounds or position.
        var frame = layer.presentation()?.bounds ?? bounds
        var current: CALayer? = layer
        while let model = current, model !== window.layer {
            let visible = model.presentation() ?? model
            frame = visible.convert(frame, to: visible.superlayer)
            current = model.superlayer
        }
        guard current != nil,
              frame.origin.x.isFinite, frame.origin.y.isFinite,
              frame.width.isFinite, frame.height.isFinite,
              frame.width > 0, frame.height > 0 else { return }
        let targetWidth = convert(bounds, to: window).width
        guard targetWidth.isFinite else { return }
        let targetProgress: CGFloat = isInline ? 1 : 0
        var progress = lastLayout?.compactProgress ?? targetProgress
        let distance = targetWidth - startWidth
        if lastLayout != nil, abs(distance) > 1 {
            let fraction = min(max((frame.width - startWidth) / distance, 0), 1)
            progress = startProgress + (targetProgress - startProgress) * fraction
        }
        // UIKit can give its direct accessory content view the whole host
        // height; the mini player's content is at most 36 points.
        let contentHeight = min(frame.height, MiniPlayerView.contentHeight)
        frame = frame.insetBy(dx: 0, dy: (frame.height - contentHeight) / 2)
        let layout = PlayerDockLayout(frame: frame, compactProgress: progress, style: .mini)
        guard needsReport || layout != lastLayout else { return }
        needsReport = false
        lastLayout = layout
        if state.dock != layout { state.dock = layout }
    }

    func suppressAccessoryGlass() {
        guard let root = window?.rootViewController else { return }
        suppressAccessoryGlass(in: root)
    }

    private func suppressAccessoryGlass(in controller: UIViewController) {
        if let tabs = controller as? UITabBarController,
           let content = tabs.bottomAccessory?.contentView,
           isDescendant(of: content),
           let host = content.superview,
           host !== tabs.view,
           !tabs.tabBar.isDescendant(of: host) {
            host.isHidden = true
            accessoryContent = content
            // Never restored while markers are recycled: the accessory stays
            // layout-only for its whole life.
            return
        }
        for child in controller.children {
            suppressAccessoryGlass(in: child)
        }
    }
}

/// Where the iPad bar floats, centered in the part of the content column a
/// sidebar leaves free. A shell stack keeps one at its bottom while the
/// window is regular width (`RouteStackController`), and each page reserves
/// its clearance (`padPlayerBarInset()`). While a sidebar floats over the
/// page the bar keeps the full column's width and is marked covered.
final class PlayerBarDockSlot: UIView {
    private struct Measurement: Equatable {
        var column: CGRect = .zero
        var isSidebarDocked = false
        var isPortrait = false
        var isCovered = false
    }

    private let state: NowPlayingState
    private var isActive = false
    private var isSidebarShown = false
    private var sidebarLayoutRevision = 0
    private var measurement = Measurement()
    private var lastMeasurement: Measurement?
    private var measurePending = false

    override var intrinsicContentSize: CGSize {
        CGSize(width: UIView.noIntrinsicMetric, height: PlayerBarLayout.height)
    }

    init(state: NowPlayingState) {
        self.state = state
        super.init(frame: .zero)
        isUserInteractionEnabled = false
        accessibilityElementsHidden = true
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) is not supported")
    }

    /// `isActive`: the slot's stack is the one on screen, so it reports.
    func update(isActive: Bool, isSidebarShown: Bool, sidebarLayoutRevision: Int) {
        let activated = isActive && !self.isActive
        let sidebarChanged = self.isSidebarShown != isSidebarShown
            || self.sidebarLayoutRevision != sidebarLayoutRevision
        self.isActive = isActive
        self.isSidebarShown = isSidebarShown
        self.sidebarLayoutRevision = sidebarLayoutRevision
        guard isActive else {
            lastMeasurement = nil
            return
        }
        if activated { publish() }
        if activated || sidebarChanged { enqueueMeasure() }
    }

    override func didMoveToWindow() {
        super.didMoveToWindow()
        enqueueMeasure()
    }

    override func layoutSubviews() {
        super.layoutSubviews()
        enqueueMeasure()
    }

    override func safeAreaInsetsDidChange() {
        super.safeAreaInsetsDidChange()
        enqueueMeasure()
    }

    private func enqueueMeasure() {
        guard isActive, window != nil, !measurePending else { return }
        measurePending = true
        DispatchQueue.main.async { [weak self] in
            guard let self else { return }
            measurePending = false
            measure()
        }
    }

    private func measure() {
        guard isActive, let window else { return }
        let slotInWindow = convert(bounds, to: window)
        guard slotInWindow.width > 0, slotInWindow.height > 0 else { return }

        let tabs = sequence(first: self as UIResponder, next: \.next)
            .lazy.compactMap { $0 as? UITabBarController }.first

        let columnInWindow: CGRect
        let isDocked: Bool
        let isCovered: Bool
        if #available(iOS 26, *), let tabs {
            guard tabs.traitCollection.horizontalSizeClass == .regular else { return }
            let sidebarShown = !tabs.sidebar.isHidden
            let fullColumn = tabs.padContentColumn(in: window, guideFrame: nil)
            columnInWindow = tabs.padContentColumn(
                in: window, guideFrame: sidebarShown ? tabs.contentLayoutGuide.layoutFrame : nil
            )
            isDocked = sidebarShown && columnInWindow.width < fullColumn.width - 1
            isCovered = sidebarShown && tabs.padSidebarFloatsOverContent
        } else {
            columnInWindow = convert(safeAreaLayoutGuide.layoutFrame, to: window)
            isDocked = isSidebarShown && columnInWindow.minX >= 1
            isCovered = isSidebarShown && !isDocked
        }
        guard !columnInWindow.isEmpty else { return }

        let next = Measurement(
            column: CGRect(
                x: columnInWindow.minX, y: slotInWindow.minY,
                width: columnInWindow.width, height: slotInWindow.height
            ),
            isSidebarDocked: isDocked,
            isPortrait: window.bounds.height > window.bounds.width,
            isCovered: isCovered
        )
        guard next != lastMeasurement else { return }
        lastMeasurement = next
        measurement = next
        publish()
    }

    private func publish() {
        let column = measurement.column
        guard isActive, column.width > 0, column.height > 0 else { return }
        let width = PlayerBarLayout.width(
            inColumn: column.width,
            isSidebarDocked: measurement.isSidebarDocked,
            isPortrait: measurement.isPortrait
        )
        let layout = PlayerDockLayout(
            frame: CGRect(x: column.midX - width / 2, y: column.minY, width: width, height: column.height),
            compactProgress: 0,
            style: .bar,
            isCovered: measurement.isCovered
        )
        // The container springs the bar to a new place.
        if state.dock != layout { state.dock = layout }
    }
}

/// The mini player's slot in a stack before iOS 26, above the tab bar,
/// reporting its window frame while its stack is on screen. The stack
/// reserves its room (36 points high, 8 above and below) in its safe area.
final class LegacyMiniPlayerDockMarker: UIView {
    static let height: CGFloat = MiniPlayerView.contentHeight
    static let horizontalInset: CGFloat = 12
    static let verticalInset: CGFloat = 8

    private let state: NowPlayingState
    private var isActive = false

    init(state: NowPlayingState) {
        self.state = state
        super.init(frame: .zero)
        isUserInteractionEnabled = false
        accessibilityElementsHidden = true
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) is not supported")
    }

    func update(isActive: Bool) {
        guard self.isActive != isActive else { return }
        self.isActive = isActive
        publish()
    }

    override func didMoveToWindow() {
        super.didMoveToWindow()
        publish()
    }

    override func layoutSubviews() {
        super.layoutSubviews()
        publish()
    }

    private func publish() {
        guard isActive, let window else { return }
        let frame = convert(bounds, to: window)
        guard frame.width > 0, frame.height > 0 else { return }
        let layout = PlayerDockLayout(frame: frame, compactProgress: 0, style: .mini)
        if state.dock != layout { state.dock = layout }
    }
}
