import AonsokuKit
import Perception
import SwiftUI
import UIKit

/// Layout only, like the native bottom accessory on iPhone: reports where the
/// bar floats, centered in the part of that column a sidebar leaves free. Each
/// page inside `NavigationStack` reserves its clearance via `padPlayerBarInset()`;
/// the presentation host draws the bar, its glass and cover.
struct PadPlayerBarSlot: View {
    let isActive: Bool
    var bottomPadding: CGFloat = 0

    @Environment(PlayerPresentationState.self) private var presentation
    @Environment(PadNavigationChromeState.self) private var padChrome
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var measurement = PadPlayerColumnProbe.Measurement()

    var body: some View {
        WithPerceptionTracking {
            Color.clear
                .frame(height: PadPlayerBarLayout.height)
                .frame(maxWidth: .infinity)
                .background {
                    PadPlayerColumnProbe(
                        isActive: isActive, isSidebarShown: padChrome.isSidebarShown,
                        sidebarLayoutRevision: padChrome.sidebarLayoutRevision
                    ) { next in
                        measurement = next
                        publish()
                    }
                }
                .appOnChange(of: isActive, initial: true) { publish() }
                .padding(.top, PadPlayerBarLayout.topPadding)
                .padding(.bottom, bottomPadding)
                .allowsHitTesting(false)
                .accessibilityHidden(true)
        }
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
        let shouldAnimate = previous?.style == .bar && !reduceMotion && (
            previous?.isCovered != layout.isCovered
                || abs((previous?.frame.midX ?? 0) - layout.frame.midX) > 1
                || abs((previous?.frame.width ?? 0) - layout.frame.width) > 1
        )
        if shouldAnimate {
            withAnimation(.spring(duration: 0.35, bounce: 0)) { presentation.accessory = layout }
        } else {
            presentation.accessory = layout
        }
    }
}

extension View {
    /// Reserves bottom clearance for the floating `PadPlayerBar` on each page
    /// inside `NavigationStack` while keeping backgrounds full-bleed.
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

/// Measures the main content column in window coordinates so `PadPlayerBar`
/// stays centered inside the column even when UIKit tiles a sidebar beside it.
private struct PadPlayerColumnProbe: UIViewRepresentable {
    struct Measurement: Equatable {
        var column: CGRect = .zero
        var isSidebarDocked: Bool = false
        var isPortrait: Bool = false
        var isCovered: Bool = false
    }

    let isActive: Bool
    let isSidebarShown: Bool
    let sidebarLayoutRevision: Int
    let onChange: (Measurement) -> Void

    func makeUIView(context: Context) -> ProbeView {
        ProbeView(isActive: isActive, isSidebarShown: isSidebarShown, onChange: onChange)
    }

    func updateUIView(_ view: ProbeView, context: Context) {
        view.update(
            isActive: isActive, isSidebarShown: isSidebarShown,
            sidebarLayoutRevision: sidebarLayoutRevision, onChange: onChange
        )
    }

    static func dismantleUIView(_ view: ProbeView, coordinator: ()) {
        view.invalidate()
    }

    final class ProbeView: UIView {
        private var isActive: Bool
        private var isSidebarShown: Bool
        private var sidebarLayoutRevision = 0
        private var onChange: (Measurement) -> Void
        private var lastMeasurement: Measurement?
        private var measurePending = false

        init(isActive: Bool, isSidebarShown: Bool, onChange: @escaping (Measurement) -> Void) {
            self.isActive = isActive
            self.isSidebarShown = isSidebarShown
            self.onChange = onChange
            super.init(frame: .zero)
            isUserInteractionEnabled = false
        }

        required init?(coder: NSCoder) { nil }

        func invalidate() {
            isActive = false
            onChange = { _ in }
            lastMeasurement = nil
        }

        func update(
            isActive: Bool, isSidebarShown: Bool, sidebarLayoutRevision: Int,
            onChange: @escaping (Measurement) -> Void
        ) {
            let activeChanged = self.isActive != isActive
            let sidebarChanged = self.isSidebarShown != isSidebarShown
                || self.sidebarLayoutRevision != sidebarLayoutRevision
            self.isActive = isActive
            self.isSidebarShown = isSidebarShown
            self.sidebarLayoutRevision = sidebarLayoutRevision
            self.onChange = onChange
            if !isActive {
                lastMeasurement = nil
                return
            }
            if activeChanged || sidebarChanged {
                enqueueMeasure()
            }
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
                self.measurePending = false
                self.measure()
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
            onChange(next)
        }
    }
}
