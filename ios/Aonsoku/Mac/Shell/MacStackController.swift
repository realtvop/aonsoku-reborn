import AonsokuKit
import AppKit
import QuartzCore

/// Told when a link or `navigate(to:)` pushes onto a sidebar section's
/// stack (`Router.sidebarPushObserver`).
@MainActor
protocol MacSidebarPushObserver: AnyObject {
    func sidebarWillPush(in section: SidebarSection, from path: [AppRoute])
}

/// One sidebar section's stack: its root page and a page for each route of
/// `Router.sectionPaths[section]`, which it follows. A push slides the new
/// page in over the last, a pop slides it back out, and a two-finger swipe
/// to the right goes back with the previous page following the fingers.
/// Pages below the top keep their state, as in a navigation stack.
final class MacStackController: NSViewController {
    let section: SidebarSection
    private let shell: MacShellEnvironment
    private var router: Router { shell.context.router }
    private(set) var pages: [MacPage] = []
    private var animationGeneration = 0
    private var isAnimating = false
    private var swipe: BackSwipe?

    /// The page on top changed.
    var onTopPageChange: ((MacPage) -> Void)?

    private struct BackSwipe {
        let top: MacPage
        let below: MacPage
        var willGoBack = false
    }

    init(section: SidebarSection, shell: MacShellEnvironment) {
        self.section = section
        self.shell = shell
        super.init(nibName: nil, bundle: nil)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) is not supported")
    }

    var topPage: MacPage? { pages.last }

    override func loadView() {
        let view = MacStackView()
        view.controller = self
        view.wantsLayer = true
        view.layer?.masksToBounds = true
        self.view = view
    }

    override func viewDidLoad() {
        super.viewDidLoad()
        let root = MacPage(route: nil, section: section, shell: shell)
        pages = [root]
        addChild(root)
        show(root)
        let router = router
        let section = section
        observe { [weak self] in
            let path = router.sectionPaths[section] ?? []
            DispatchQueue.main.async { [weak self] in self?.sync(to: path, animated: true) }
        }
    }

    // MARK: Following the router

    private func sync(to path: [AppRoute], animated: Bool) {
        guard swipe == nil else { return }
        let routes = pages.dropFirst().compactMap(\.route)
        var common = 0
        while common < min(path.count, routes.count), path[common] == routes[common] {
            common += 1
        }
        guard common < path.count || common < routes.count else { return }
        let previousTop = pages.last
        let removed = pages[(1 + common)...]
        let added = path[common...].map { MacPage(route: $0, section: section, shell: shell) }
        added.forEach(addChild)
        pages = Array(pages.prefix(1 + common)) + added
        guard let top = pages.last, let previousTop else { return }
        let isPop = added.isEmpty
        let canAnimate = animated && view.window != nil && previousTop !== top
        transition(from: previousTop, to: top, isPop: isPop, animated: canAnimate) {
            for page in removed where !self.pages.contains(page) {
                page.view.removeFromSuperview()
                page.removeFromParent()
            }
        }
    }

    private func show(_ page: MacPage) {
        page.view.frame = view.bounds
        page.view.autoresizingMask = [.width, .height]
        if page.view.superview !== view { view.addSubview(page.view) }
        onTopPageChange?(page)
    }

    private func transition(from old: MacPage, to new: MacPage, isPop: Bool, animated: Bool, completion: @escaping () -> Void) {
        animationGeneration += 1
        let generation = animationGeneration
        // A transition still running ends where it was going.
        for subview in view.subviews where subview !== old.view && subview !== new.view {
            subview.removeFromSuperview()
        }
        guard animated else {
            isAnimating = false
            old.view.removeFromSuperview()
            show(new)
            completion()
            return
        }
        let bounds = view.bounds
        let reduceMotion = NSWorkspace.shared.accessibilityDisplayShouldReduceMotion
        new.view.frame = bounds
        new.view.autoresizingMask = [.width, .height]
        if isPop {
            view.addSubview(new.view, positioned: .below, relativeTo: old.view)
        } else {
            view.addSubview(new.view, positioned: .above, relativeTo: old.view)
        }
        onTopPageChange?(new)
        let width = bounds.width
        if reduceMotion {
            new.view.alphaValue = 0
        } else if isPop {
            new.view.frame.origin.x = -width * 0.25
        } else {
            new.view.frame.origin.x = width
        }
        isAnimating = true
        NSAnimationContext.runAnimationGroup { animation in
            animation.duration = reduceMotion ? 0.2 : 0.3
            animation.timingFunction = CAMediaTimingFunction(name: .easeOut)
            animation.allowsImplicitAnimation = true
            if reduceMotion {
                new.view.animator().alphaValue = 1
                old.view.animator().alphaValue = 0
            } else {
                new.view.animator().frame = bounds
                old.view.animator().frame = bounds.offsetBy(dx: isPop ? width : -width * 0.25, dy: 0)
            }
        } completionHandler: {
            MainActor.assumeIsolated {
                old.view.alphaValue = 1
                new.view.alphaValue = 1
                if generation == self.animationGeneration {
                    self.isAnimating = false
                    if old !== self.pages.last { old.view.removeFromSuperview() }
                    new.view.frame = self.view.bounds
                }
                completion()
            }
        }
    }

    // MARK: Back swipe

    /// Whether a swipe can go back now: in the key window, over its root
    /// layer with no sheet up, with a previous page.
    fileprivate var canSwipeBack: Bool {
        guard !isAnimating, swipe == nil, pages.count > 1, let window = view.window,
              window.isKeyWindow, window.attachedSheet == nil else { return false }
        let router = router
        return peek { router.section == section && router.topLayer == .root && router.sheet == nil && router.canGoBack }
    }

    fileprivate func trackBackSwipe(_ event: NSEvent) {
        guard pages.count > 1 else { return }
        let top = pages[pages.count - 1]
        let below = pages[pages.count - 2]
        let reduceMotion = NSWorkspace.shared.accessibilityDisplayShouldReduceMotion
        swipe = BackSwipe(top: top, below: below)
        let width = view.bounds.width
        if !reduceMotion {
            below.view.frame = view.bounds.offsetBy(dx: -width * 0.25, dy: 0)
            below.view.autoresizingMask = [.width, .height]
            view.addSubview(below.view, positioned: .below, relativeTo: top.view)
        }
        event.trackSwipeEvent(
            options: [.lockDirection, .clampGestureAmount],
            dampenAmountThresholdMin: 0,
            max: 1
        ) { [weak self] amount, phase, isComplete, _ in
            MainActor.assumeIsolated {
                guard let self, var swipe = self.swipe else { return }
                if phase == .ended {
                    swipe.willGoBack = true
                } else if phase == .cancelled {
                    swipe.willGoBack = false
                }
                self.swipe = swipe
                if !reduceMotion {
                    let offset = width * max(0, min(amount, 1))
                    swipe.top.view.frame.origin.x = offset
                    swipe.below.view.frame.origin.x = -width * 0.25 + offset * 0.25
                }
                if isComplete { self.finishSwipe() }
            }
        }
    }

    private func finishSwipe() {
        guard let swipe else { return }
        self.swipe = nil
        if swipe.willGoBack {
            router.goBack()
            let path = peek { router.sectionPaths[section] ?? [] }
            let reduceMotion = NSWorkspace.shared.accessibilityDisplayShouldReduceMotion
            // The previous page is in place already, unless nothing moved.
            sync(to: path, animated: reduceMotion)
        } else {
            swipe.below.view.removeFromSuperview()
            swipe.top.view.frame = view.bounds
            // What changed meanwhile.
            sync(to: peek { router.sectionPaths[section] ?? [] }, animated: false)
        }
    }
}

/// The stack's view: it takes the horizontal swipes the pages' scroll
/// views pass on, as the trackpad's Swipe between pages setting allows.
private final class MacStackView: NSView {
    weak var controller: MacStackController?

    override func wantsScrollEventsForSwipeTracking(on axis: NSEvent.GestureAxis) -> Bool {
        axis == .horizontal && controller?.canSwipeBack == true
    }

    override func scrollWheel(with event: NSEvent) {
        // The swipe's own threshold only lets it go back.
        guard event.phase == .began, NSEvent.isSwipeTrackingFromScrollEventsEnabled,
              abs(event.scrollingDeltaX) > abs(event.scrollingDeltaY),
              let controller, controller.canSwipeBack
        else {
            super.scrollWheel(with: event)
            return
        }
        controller.trackBackSwipe(event)
    }
}
