import AppKit
import QuartzCore
import SwiftUI

@MainActor
protocol MacSidebarPushObserver: AnyObject {
    func sidebarWillPush(in section: SidebarSection, from path: [AppRoute])
}

/// Recognizes a back swipe from the trackpad's phased scroll events.
nonisolated struct MacBackSwipeGesture {
    private(set) var distance: CGFloat = 0
    private var horizontal: CGFloat = 0
    private var vertical: CGFloat = 0
    private var tracking = false
    private(set) var rejected = false

    mutating func reject() { rejected = true }

    /// Positive horizontal motion moves toward the back destination.
    mutating func record(horizontal delta: CGFloat, vertical verticalDelta: CGFloat) -> Bool {
        guard !rejected else { return false }
        if tracking {
            distance = max(0, distance + delta)
            return true
        }
        horizontal += delta
        vertical += abs(verticalDelta)
        guard max(abs(horizontal), vertical) >= 8 else { return false }
        guard horizontal >= 8, horizontal > vertical * 1.35 else {
            if -horizontal >= 8 || vertical >= 8 { reject() }
            return false
        }
        tracking = true
        distance = horizontal
        return true
    }

    func shouldReturn(pageWidth: CGFloat) -> Bool {
        tracking && !rejected && pageWidth > 0 && distance >= min(64, pageWidth * 0.18)
    }
}

/// Tracks two-finger back swipes in the detail column.
struct MacBackSwipe: NSViewRepresentable {
    let section: SidebarSection

    @Environment(Router.self) private var router
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.layoutDirection) private var layoutDirection
    @Environment(\.themeContext) private var theme

    func makeNSView(context: Context) -> SwipeView { SwipeView(frame: .zero) }

    func updateNSView(_ view: SwipeView, context: Context) {
        view.router = router
        view.section = section
        view.reduceMotion = reduceMotion
        view.direction = layoutDirection == .rightToLeft ? -1 : 1
        view.backgroundColor = NSColor(ThemeColor.page.color(in: theme.palette))
        view.observePushes()
    }

    static func dismantleNSView(_ view: SwipeView, coordinator: ()) {
        view.detach()
    }

    final class SwipeView: NSView, MacSidebarPushObserver {
        weak var router: Router?
        var section: SidebarSection?
        var reduceMotion = false
        var direction: CGFloat = 1
        var backgroundColor = NSColor.windowBackgroundColor

        private struct Snapshot {
            let path: [AppRoute]
            let size: CGSize
            let image: CGImage
        }

        private var monitor: Any?
        private var snapshots: [Snapshot] = []
        private var gesture = MacBackSwipeGesture()
        private var swipePath: [AppRoute]?
        private var suppressMomentum = false
        private var settling = false
        private var animationRevision = 0
        private let surface = CALayer()
        private let preview = CALayer()
        private let outgoing = CALayer()

        override init(frame: NSRect) {
            super.init(frame: frame)
            wantsLayer = true
            surface.masksToBounds = true
            surface.isHidden = true
            surface.addSublayer(preview)
            surface.addSublayer(outgoing)
            layer?.addSublayer(surface)
        }

        @available(*, unavailable)
        required init?(coder: NSCoder) { fatalError() }

        override func hitTest(_ point: NSPoint) -> NSView? { nil }

        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            guard window != nil else { return detach() }
            observePushes()
            guard monitor == nil else { return }
            monitor = NSEvent.addLocalMonitorForEvents(matching: .scrollWheel) { [weak self] event in
                // AppKit delivers local events on the main thread.
                nonisolated(unsafe) let wheelEvent = event
                let handled = MainActor.assumeIsolated { self?.handleScroll(wheelEvent) == true }
                return handled ? nil : event
            }
        }

        func observePushes() {
            guard window != nil, let router, router.section == section else { return }
            router.sidebarPushObserver = self
        }

        func detach() {
            if let monitor { NSEvent.removeMonitor(monitor) }
            monitor = nil
            if let router, router.sidebarPushObserver === self { router.sidebarPushObserver = nil }
            snapshots.removeAll()
            gesture = MacBackSwipeGesture()
            suppressMomentum = false
            finishSwipe()
        }

        func sidebarWillPush(in section: SidebarSection, from path: [AppRoute]) {
            guard section == self.section, !reduceMotion, swipePath == nil, let viewport else { return }
            snapshots.removeAll { $0.path == path || !path.starts(with: $0.path) }
            guard let image = capturePage(in: viewport) else { return }
            snapshots.append(Snapshot(path: path, size: viewport.size, image: image))
            if snapshots.count > 3 { snapshots.removeFirst() }
        }

        private var viewport: CGRect? {
            guard let window else { return nil }
            let rect = bounds.intersection(convert(window.contentLayoutRect, from: nil))
            return rect.width > 1 && rect.height > 1 ? rect : nil
        }

        private var detailColumn: NSView? {
            var view = superview
            while let current = view, let parent = current.superview {
                if parent is NSSplitView { return current }
                view = parent
            }
            return nil
        }

        private func capturePage(in viewport: CGRect) -> CGImage? {
            guard let detailColumn else { return nil }
            let rect = convert(viewport, to: detailColumn).intersection(detailColumn.bounds)
            guard !rect.isEmpty,
                  let bitmap = detailColumn.bitmapImageRepForCachingDisplay(in: rect)
            else { return nil }
            detailColumn.cacheDisplay(in: rect, to: bitmap)
            return bitmap.cgImage
        }

        private func hasHorizontalScroll(at point: CGPoint, in window: NSWindow) -> Bool {
            guard let root = window.contentView else { return false }
            let location = root.superview?.convert(point, from: nil) ?? point
            var view = root.hitTest(location)
            while let current = view {
                if let scroll = current as? NSScrollView, let document = scroll.documentView,
                   document.bounds.width > scroll.contentView.bounds.width + 1 {
                    return true
                }
                view = current.superview
            }
            return false
        }

        private func handleScroll(_ event: NSEvent) -> Bool {
            guard let window,
                  event.window === window || (event.window == nil
                    && (event.windowNumber <= 0 || event.windowNumber == window.windowNumber))
            else { return false }

            if !event.momentumPhase.isEmpty {
                // Some devices start momentum immediately after the fingers lift.
                if swipePath != nil, !settling { releaseSwipe(in: window, cancelled: false) }
                return suppressMomentum
            }
            if event.phase.contains(.mayBegin) || event.phase.contains(.began) {
                if swipePath != nil { finishSwipe() }
                gesture = MacBackSwipeGesture()
                suppressMomentum = false
            }
            if settling { return suppressMomentum }
            let cancelled = event.phase.contains(.cancelled)
            if cancelled || event.phase.contains(.ended) {
                let wasTracking = swipePath != nil
                if wasTracking { releaseSwipe(in: window, cancelled: cancelled) }
                gesture = MacBackSwipeGesture()
                return wasTracking
            }

            let modifiers = event.modifierFlags.intersection([.command, .control, .option, .shift])
            guard event.phase.contains(.began) || event.phase.contains(.changed),
                  event.hasPreciseScrollingDeltas, modifiers.isEmpty, !gesture.rejected
            else { return false }

            guard let path = backPath(in: window), swipePath == nil || swipePath == path else {
                if swipePath != nil { finishSwipe() }
                gesture.reject()
                return false
            }
            if swipePath == nil, !canStart(at: event, in: window) {
                gesture.reject()
                return false
            }
            // Match the leading-edge swipe even with Natural Scrolling disabled.
            let horizontal = event.scrollingDeltaX * (event.isDirectionInvertedFromDevice ? direction : -direction)
            guard gesture.record(horizontal: horizontal, vertical: event.scrollingDeltaY) else { return false }
            if swipePath == nil { beginSwipe(from: path) }
            if !surface.isHidden {
                positionPages(progress: min(gesture.distance / surface.bounds.width, 1))
            }
            return true
        }

        private func backPath(in window: NSWindow) -> [AppRoute]? {
            guard window.isKeyWindow, window.attachedSheet == nil, let router, let section,
                  router.section == section, router.topLayer == .root, router.sheet == nil,
                  let path = router.sectionPaths[section], !path.isEmpty
            else { return nil }
            return path
        }

        private func detailFrame(in window: NSWindow) -> CGRect {
            let column = detailColumn.map { $0.convert($0.bounds, to: nil) }
            let marker = convert(bounds, to: nil)
            return (column ?? marker).intersection(window.contentLayoutRect)
        }

        private func canStart(at event: NSEvent, in window: NSWindow) -> Bool {
            let point = event.window == nil
                ? window.convertPoint(fromScreen: NSEvent.mouseLocation)
                : event.locationInWindow
            let frame = detailFrame(in: window)
            guard frame.contains(point) else { return false }
            let edgeDistance = direction > 0 ? point.x - frame.minX : frame.maxX - point.x
            return edgeDistance <= 44 || !hasHorizontalScroll(at: point, in: window)
        }

        private func beginSwipe(from path: [AppRoute]) {
            swipePath = path
            suppressMomentum = true
            guard !reduceMotion, let viewport, let image = capturePage(in: viewport) else { return }
            let previous = Array(path.dropLast())
            CATransaction.begin()
            CATransaction.setDisableActions(true)
            preview.contents = snapshots.last { $0.path == previous && $0.size == viewport.size }?.image
            outgoing.contents = image
            surface.frame = viewport
            surface.backgroundColor = backgroundColor.cgColor
            positionPages(progress: 0)
            surface.isHidden = false
            CATransaction.commit()
        }

        private func releaseSwipe(in window: NSWindow, cancelled: Bool) {
            guard let path = swipePath else { return }
            let frame = detailFrame(in: window)
            let shouldReturn = !cancelled && backPath(in: window) == path
                && gesture.shouldReturn(pageWidth: frame.width)
            if shouldReturn, let router {
                var transaction = Transaction()
                transaction.disablesAnimations = reduceMotion || !surface.isHidden
                withTransaction(transaction) { router.goBack() }
                if preview.contents == nil {
                    CATransaction.begin()
                    CATransaction.setDisableActions(true)
                    surface.backgroundColor = nil
                    CATransaction.commit()
                }
            }
            guard !surface.isHidden else { return finishSwipe() }

            settling = true
            let revision = animationRevision
            let layers = [preview, outgoing]
            let positions = layers.map { $0.presentation()?.position.x ?? $0.position.x }
            CATransaction.begin()
            CATransaction.setCompletionBlock { [weak self] in
                Task { @MainActor in
                    guard let self, self.animationRevision == revision else { return }
                    self.finishSwipe()
                }
            }
            positionPages(progress: shouldReturn ? 1 : 0)
            for (layer, position) in zip(layers, positions) {
                let animation = CABasicAnimation(keyPath: "position.x")
                animation.fromValue = position
                animation.toValue = layer.position.x
                animation.duration = shouldReturn ? 0.26 : 0.22
                animation.timingFunction = CAMediaTimingFunction(name: .easeOut)
                layer.add(animation, forKey: "backSwipe")
            }
            CATransaction.commit()
        }

        private func positionPages(progress: CGFloat) {
            let bounds = surface.bounds
            let distance = bounds.width * direction
            CATransaction.begin()
            CATransaction.setDisableActions(true)
            preview.frame = bounds.offsetBy(dx: -0.25 * distance * (1 - progress), dy: 0)
            outgoing.frame = bounds.offsetBy(dx: distance * progress, dy: 0)
            CATransaction.commit()
        }

        private func finishSwipe() {
            animationRevision += 1
            swipePath = nil
            settling = false
            CATransaction.begin()
            CATransaction.setDisableActions(true)
            preview.removeAnimation(forKey: "backSwipe")
            outgoing.removeAnimation(forKey: "backSwipe")
            surface.isHidden = true
            preview.contents = nil
            outgoing.contents = nil
            CATransaction.commit()
        }
    }
}
