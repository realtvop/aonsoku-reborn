import AppKit
import QuartzCore
import SwiftUI

@MainActor
protocol MacSidebarPushObserver: AnyObject {
    func sidebarWillPush(in section: SidebarSection, from path: [AppRoute])
}

/// Tracks AppKit page swipes in the detail column.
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
        private var swipePath: [AppRoute]?
        private var didCommit = false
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
                let handled = MainActor.assumeIsolated { self?.startSwipe(with: wheelEvent) == true }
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
            finishSwipe()
        }

        func sidebarWillPush(in section: SidebarSection, from path: [AppRoute]) {
            guard section == self.section, !reduceMotion, swipePath == nil,
                  NSEvent.isSwipeTrackingFromScrollEventsEnabled, let viewport
            else { return }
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

        private func startSwipe(with event: NSEvent) -> Bool {
            let modifiers = event.modifierFlags.intersection([.command, .control, .option, .shift])
            guard swipePath == nil,
                  event.phase == .began, event.momentumPhase.isEmpty,
                  event.hasPreciseScrollingDeltas, modifiers.isEmpty,
                  NSEvent.isSwipeTrackingFromScrollEventsEnabled,
                  event.scrollingDeltaX * direction > abs(event.scrollingDeltaY) * 1.5,
                  let window, event.window === window, window.isKeyWindow, window.attachedSheet == nil,
                  let router, let section, router.section == section, router.topLayer == .root, router.sheet == nil,
                  let path = router.sectionPaths[section], !path.isEmpty,
                  let viewport, viewport.contains(convert(event.locationInWindow, from: nil)),
                  !hasHorizontalScroll(at: event.locationInWindow, in: window)
            else { return false }

            swipePath = path
            if !reduceMotion, let image = capturePage(in: viewport) {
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

            let sign = direction
            event.trackSwipeEvent(
                options: [.lockDirection, .clampGestureAmount],
                dampenAmountThresholdMin: sign > 0 ? 0 : -1,
                max: sign > 0 ? 1 : 0
            ) { [weak self] amount, phase, complete, stop in
                guard let self, self.updateSwipe(progress: min(max(amount * sign, 0), 1), phase: phase, complete: complete)
                else { stop.pointee = true; return }
            }
            return true
        }

        private func updateSwipe(progress: CGFloat, phase: NSEvent.Phase, complete: Bool) -> Bool {
            guard let path = swipePath, let router, let section, router.section == section,
                  (router.sectionPaths[section] ?? []) == path, router.topLayer == .root, router.sheet == nil,
                  let window, window.isKeyWindow, window.attachedSheet == nil,
                  surface.isHidden || viewport == surface.frame
            else { finishSwipe(); return false }

            if !surface.isHidden { positionPages(progress: progress) }
            if phase == .ended, !didCommit {
                didCommit = true
                swipePath = Array(path.dropLast())
                var transaction = Transaction()
                transaction.disablesAnimations = reduceMotion || !surface.isHidden
                withTransaction(transaction) { router.goBack() }
                if preview.contents == nil {
                    // A resized window may have no cached preview at this size.
                    CATransaction.begin()
                    CATransaction.setDisableActions(true)
                    surface.backgroundColor = nil
                    CATransaction.commit()
                }
            }
            if complete {
                // Let the live page settle behind the preview after the pop.
                if didCommit, !surface.isHidden {
                    DispatchQueue.main.async { [weak self] in self?.finishSwipe() }
                } else {
                    finishSwipe()
                }
            }
            return true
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
            swipePath = nil
            didCommit = false
            CATransaction.begin()
            CATransaction.setDisableActions(true)
            surface.isHidden = true
            preview.contents = nil
            outgoing.contents = nil
            CATransaction.commit()
        }
    }
}
