import AonsokuKit
import Perception
import SwiftUI
import UIKit

extension View {
    /// Reserves bottom clearance for the floating `PadPlayerBar` on each page
    /// of a shell stack while keeping backgrounds full-bleed.
    func padPlayerBarInset() -> some View {
        modifier(PadPlayerBarInsetModifier())
    }
}

private struct PadPlayerBarInsetModifier: ViewModifier {
    @Environment(PadNavigationChromeState.self) private var padChrome: PadNavigationChromeState?
    @Environment(TabWindowState.self) private var windowState: TabWindowState?

    @ViewBuilder
    func body(content: Content) -> some View {
        WithPerceptionTracking {
            if padChrome?.isPadRegular == true {
                let height = PadPlayerBarLayout.reservedHeight(hasBottomInset: windowState?.hasBottomInset ?? true)
                if #available(iOS 26, *) {
                    content.safeAreaBar(edge: .bottom, spacing: 0) {
                        spacer(height: height)
                    }
                } else {
                    content.safeAreaInset(edge: .bottom, spacing: 0) {
                        spacer(height: height)
                    }
                }
            } else {
                content
            }
        }
    }

    private func spacer(height: CGFloat) -> some View {
        Color.clear
            .frame(height: height)
            .allowsHitTesting(false)
            .accessibilityHidden(true)
    }
}

/// Layout only, like the native bottom accessory on iPhone: reports where the
/// iPad bar floats, centered in the part of the content column a sidebar
/// leaves free. A shell stack keeps one at its bottom while the window is
/// regular width (`RouteStackController`), and each page reserves its
/// clearance with `padPlayerBarInset()`. The player overlay draws the bar,
/// its glass and cover. (Phase 4: the overlay is still the SwiftUI player.)
final class PadPlayerBarSlotView: UIView {
    private struct Measurement: Equatable {
        var column: CGRect = .zero
        var isSidebarDocked = false
        var isPortrait = false
        var isCovered = false
    }

    private let presentation: PlayerPresentationState
    private var isActive = false
    private var isSidebarShown = false
    private var sidebarLayoutRevision = 0
    private var measurement = Measurement()
    private var lastMeasurement: Measurement?
    private var measurePending = false

    override var intrinsicContentSize: CGSize {
        CGSize(width: UIView.noIntrinsicMetric, height: PadPlayerBarLayout.height)
    }

    init(presentation: PlayerPresentationState) {
        self.presentation = presentation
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
        let width = PadPlayerBarLayout.width(
            inColumn: column.width,
            isSidebarDocked: measurement.isSidebarDocked,
            isPortrait: measurement.isPortrait
        )
        let layout = PlayerAccessoryLayout(
            frame: CGRect(
                x: column.midX - width / 2, y: column.minY,
                width: width, height: column.height
            ),
            compactProgress: 0,
            style: .bar,
            isCovered: measurement.isCovered
        )
        let previous = presentation.accessory
        guard previous != layout else { return }
        let shouldAnimate = previous?.style == .bar && !UIAccessibility.isReduceMotionEnabled && (
            previous?.isCovered != layout.isCovered
                || abs((previous?.frame.midX ?? 0) - layout.frame.midX) > 1
                || abs((previous?.frame.width ?? 0) - layout.frame.width) > 1
        )
        // The SwiftUI player animates the move. (Phase 4: a UIKit spring.)
        if shouldAnimate {
            withAnimation(.spring(duration: 0.35, bounce: 0)) { presentation.accessory = layout }
        } else {
            presentation.accessory = layout
        }
    }
}

/// The mini player's slot in a stack before iOS 26, above the tab bar: layout
/// only, reporting its window frame while its stack is on screen. The stack
/// reserves its room (36 points high, 8 above and below) in its safe area.
/// (Phase 4: the SwiftUI player overlay draws the mini player there.)
final class LegacyPlayerAccessoryMarkerView: UIView {
    static let height: CGFloat = 36
    static let horizontalInset: CGFloat = 12
    static let verticalInset: CGFloat = 8

    private let presentation: PlayerPresentationState
    private var isActive = false

    init(presentation: PlayerPresentationState) {
        self.presentation = presentation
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
        let layout = PlayerAccessoryLayout(frame: frame, compactProgress: 0)
        if presentation.accessory != layout { presentation.accessory = layout }
    }
}
