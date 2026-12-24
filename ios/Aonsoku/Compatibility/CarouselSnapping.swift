#if canImport(UIKit)
import SwiftUI
import UIKit

/// The spring a carousel's card settles with: critically damped, so it goes
/// straight to its place, and starting at the speed the finger left it with.
struct CarouselSpring {
    static let response: Double = 0.35

    let target: CGFloat
    private let distance: CGFloat
    private let velocity: CGFloat
    private static let frequency = CGFloat(2 * Double.pi / response)

    init(from offset: CGFloat, to target: CGFloat, velocity: CGFloat) {
        self.target = target
        distance = offset - target
        // Any faster towards the target and it would run past it.
        let limit = Self.frequency * abs(distance)
        self.velocity = distance * velocity < 0 ? min(max(velocity, -limit), limit) : velocity
    }

    func offset(at time: TimeInterval) -> CGFloat {
        let time = CGFloat(max(0, time))
        return target + (distance + (velocity + Self.frequency * distance) * time) * exp(-Self.frequency * time)
    }
}

/// Pages the horizontal scroll view it is in the content of. The scroll view
/// keeps its own drag, and its touches; from the release on, `CarouselSpring`
/// moves it, as SwiftUI's aligned scrolling has no curve to set and coasts
/// into place. A release moves one page at most, and a touch stops the spring.
///
/// The first and last of several pages are copies of the last and first real
/// ones. It leaves them for those at rest and before a drag, so that a drag
/// always has a page on either side.
///
/// While the page resizes, as when an iPad's sidebar opens, it holds its page
/// in every frame. It measures the pages by its own width, the background of
/// their stack, so that stack must not be lazy: one estimates its width.
///
/// `selection` changes only once a page has settled, so nothing is rebuilt
/// under the finger. Setting it with an animation springs to the page.
struct CarouselSnapper: UIViewRepresentable {
    let pageCount: Int
    @Binding var selection: Int?
    let spacing: CGFloat
    let onScrollingChange: (Bool) -> Void

    func makeUIView(context: Context) -> SnapView { SnapView() }

    func updateUIView(_ view: SnapView, context: Context) {
        view.pageCount = pageCount
        view.spacing = spacing
        view.onSettle = { selection = $0 }
        view.onScrollingChange = onScrollingChange
        view.show(selection ?? 0, animated: context.transaction.animation != nil)
    }

    static func dismantleUIView(_ view: SnapView, coordinator: ()) { view.detach() }

    final class SnapView: UIView {
        var pageCount = 0
        var spacing: CGFloat = 0
        var onSettle: (Int) -> Void = { _ in }
        var onScrollingChange: (Bool) -> Void = { _ in }

        /// Slower releases go to the nearest page, in points per second.
        private static let flickVelocity: CGFloat = 250
        /// How long after a resize an offset it did not set is part of it.
        private static let resizeGrace: CFTimeInterval = 0.3

        private weak var scroll: UIScrollView?
        private var observations: [NSKeyValueObservation] = []
        private var link: ViewUpdateLink?
        private var spring: CarouselSpring?
        private var springStart: CFTimeInterval = 0
        /// The page it rests on or springs to.
        private var page = 0
        /// The selection last seen or reported, to tell a new one from an
        /// update for something else.
        private var selection: Int?
        private var dragStartPage = 0
        private var isScrolling = false
        private var isMovingScroll = false
        private var isPanning = false
        private var alignedLayout: Layout?
        private var layoutChangedAt: CFTimeInterval = 0
        private var strayScroll: DispatchWorkItem?

        private struct Layout: Equatable {
            let step: CGFloat
            let origin: CGFloat
        }

        override init(frame: CGRect) {
            super.init(frame: frame)
            isUserInteractionEnabled = false
        }

        @available(*, unavailable)
        required init?(coder: NSCoder) { nil }

        // MARK: Attaching

        override func didMoveToWindow() {
            super.didMoveToWindow()
            guard window != nil else {
                // A page covers Home: do not leave the card halfway.
                if isScrolling { finish() }
                return
            }
            var ancestor = superview
            while let view = ancestor, !(view is UIScrollView) { ancestor = view.superview }
            if let found = ancestor as? UIScrollView, found !== scroll { attach(found) }
            // It may have been resized while it was away.
            alignedLayout = nil
            alignToLayout()
        }

        override func layoutSubviews() {
            super.layoutSubviews()
            alignToLayout()
        }

        private func attach(_ scroll: UIScrollView) {
            detach()
            self.scroll = scroll
            stopCoasting()
            scroll.panGestureRecognizer.addTarget(self, action: #selector(panChanged))
            observations = [
                scroll.observe(\.adjustedContentInset) { [weak self] _, _ in
                    MainActor.assumeIsolated { self?.alignToLayout() }
                },
                scroll.observe(\.contentOffset) { [weak self] _, _ in
                    MainActor.assumeIsolated { self?.offsetChanged() }
                },
            ]
        }

        func detach() {
            observations.removeAll()
            scroll?.panGestureRecognizer.removeTarget(self, action: #selector(panChanged))
            scroll = nil
            strayScroll?.cancel()
            stopSpring()
            isPanning = false
            alignedLayout = nil
        }

        /// The scroll view's own deceleration ends as it starts.
        private func stopCoasting() {
            scroll?.decelerationRate = UIScrollView.DecelerationRate(rawValue: 0)
        }

        // MARK: Pages

        private var layout: Layout? {
            guard let scroll, pageCount > 0, bounds.width > 0 else { return nil }
            return Layout(
                step: (bounds.width + spacing) / CGFloat(pageCount),
                origin: -scroll.adjustedContentInset.left
            )
        }

        private func offset(of page: Int, in layout: Layout) -> CGFloat {
            layout.origin + CGFloat(page) * layout.step
        }

        private func position(in layout: Layout) -> CGFloat {
            ((scroll?.contentOffset.x ?? 0) - layout.origin) / layout.step
        }

        private func clamped(_ page: Int) -> Int { min(max(page, 0), max(0, pageCount - 1)) }

        private func realPage(for page: Int) -> Int {
            guard pageCount > 2 else { return clamped(page) }
            if page <= 0 { return pageCount - 2 }
            return page >= pageCount - 1 ? 1 : page
        }

        private func move(to x: CGFloat) {
            guard let scroll, scroll.contentOffset.x != x else { return }
            isMovingScroll = true
            // The sidebar's animation block must not take the move in.
            UIView.performWithoutAnimation {
                scroll.setContentOffset(CGPoint(x: x, y: scroll.contentOffset.y), animated: false)
            }
            isMovingScroll = false
        }

        func show(_ newSelection: Int, animated: Bool) {
            guard newSelection != selection else { return }
            selection = newSelection
            let target = clamped(newSelection)
            if animated, window != nil, layout != nil, scroll?.isTracking == false {
                settle(on: target, velocity: 0)
            } else {
                stopSpring()
                page = target
                if let layout { move(to: offset(of: page, in: layout)) }
            }
        }

        private var isHeld: Bool { isPanning || scroll?.isTracking == true }

        /// Keeps the page in place when the window or its margins resize. A
        /// spring towards it ends: its distance no longer holds.
        private func alignToLayout() {
            guard let layout, layout != alignedLayout, !isHeld else { return }
            alignedLayout = layout
            layoutChangedAt = CACurrentMediaTime()
            strayScroll?.cancel()
            page = clamped(page)
            if spring != nil {
                finish()
            } else {
                move(to: offset(of: page, in: layout))
            }
        }

        // MARK: Dragging

        @objc private func panChanged(_ pan: UIPanGestureRecognizer) {
            isPanning = pan.state == .began || pan.state == .changed
            guard pageCount > 1, let layout else { return }
            switch pan.state {
            case .began:
                stopSpring()
                strayScroll?.cancel()
                stopCoasting()
                let nearest = clamped(Int(position(in: layout).rounded()))
                dragStartPage = realPage(for: nearest)
                if dragStartPage != nearest, let scroll {
                    move(to: scroll.contentOffset.x + CGFloat(dragStartPage - nearest) * layout.step)
                }
                setScrolling(true)
            case .ended:
                release(velocity: -pan.velocity(in: scroll).x, in: layout)
            case .cancelled, .failed:
                release(velocity: 0, in: layout)
            default:
                break
            }
        }

        private func release(velocity: CGFloat, in layout: Layout) {
            let position = position(in: layout)
            let target: Int
            if velocity > Self.flickVelocity {
                target = Int(position.rounded(.down)) + 1
            } else if velocity < -Self.flickVelocity {
                target = Int(position.rounded(.up)) - 1
            } else {
                target = Int(position.rounded())
            }
            settle(on: clamped(min(max(target, dragStartPage - 1), dragStartPage + 1)), velocity: velocity)
        }

        /// UIKit moves the content too when its insets change, which must not
        /// change the page. VoiceOver and mouse wheels scroll without a drag,
        /// and stop anywhere.
        private func offsetChanged() {
            guard !isMovingScroll, spring == nil, pageCount > 1, let layout, !isHeld else { return }
            if layout != alignedLayout {
                alignToLayout()
                return
            }
            if CACurrentMediaTime() - layoutChangedAt < Self.resizeGrace {
                move(to: offset(of: page, in: layout))
                return
            }
            strayScroll?.cancel()
            let work = DispatchWorkItem { [weak self] in
                guard let self, self.spring == nil, let layout = self.layout, !self.isHeld else { return }
                self.settle(on: self.clamped(Int(self.position(in: layout).rounded())), velocity: 0)
            }
            strayScroll = work
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.15, execute: work)
        }

        // MARK: Settling

        private func settle(on target: Int, velocity: CGFloat) {
            guard let scroll, let layout else { return }
            strayScroll?.cancel()
            page = target
            spring = CarouselSpring(
                from: scroll.contentOffset.x, to: offset(of: target, in: layout), velocity: velocity
            )
            springStart = CACurrentMediaTime()
            setScrolling(true)
            if link == nil {
                let link = ViewUpdateLink(view: scroll) { [weak self] in self?.tick() }
                link.requiresContinuousUpdates = true
                // As smooth as the drag it goes on from.
                link.preferredFrameRateRange = CAFrameRateRange(minimum: 80, maximum: 120, preferred: 120)
                self.link = link
            }
            link?.isEnabled = true
        }

        private func tick() {
            guard let scroll, let spring else { return stopSpring() }
            if scroll.isTracking {
                // A finger holds the card. It goes on when that lifts without
                // a drag, which stops this spring.
                self.spring = CarouselSpring(from: scroll.contentOffset.x, to: spring.target, velocity: 0)
                springStart = CACurrentMediaTime()
                return
            }
            let x = spring.offset(at: CACurrentMediaTime() - springStart)
            if abs(x - spring.target) < 0.3 {
                finish()
            } else {
                move(to: x)
            }
        }

        private func stopSpring() {
            spring = nil
            link?.isEnabled = false
            link = nil
        }

        private func finish() {
            stopSpring()
            page = realPage(for: page)
            if let layout { move(to: offset(of: page, in: layout)) }
            // Not from inside an update, when a page covers Home.
            DispatchQueue.main.async { [weak self] in
                guard let self, self.spring == nil, !self.isPanning else { return }
                if self.selection != self.page {
                    self.selection = self.page
                    self.onSettle(self.page)
                }
                self.setScrolling(false)
            }
        }

        private func setScrolling(_ value: Bool) {
            guard isScrolling != value else { return }
            isScrolling = value
            onScrollingChange(value)
        }
    }
}
#endif
