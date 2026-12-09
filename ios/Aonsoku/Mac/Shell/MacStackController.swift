import AonsokuKit
import AppKit

/// Told when a link or `navigate(to:)` pushes onto a sidebar section's
/// stack (`Router.sidebarPushObserver`).
@MainActor
protocol MacSidebarPushObserver: AnyObject {
    func sidebarWillPush(in section: SidebarSection, from path: [AppRoute])
}

/// One sidebar section's stack: its root page and a page for each route of
/// `Router.sectionPaths[section]`, which it follows. A push or a pop shows
/// its page at once, as a desktop app does. A two-finger swipe to the right
/// goes back with the previous page following the fingers, and once they
/// lift the swipe ends at once. Pages below the top keep their state, as in
/// a navigation stack.
final class MacStackController: NSViewController {
    let section: SidebarSection
    private let shell: MacShellEnvironment
    private var router: Router { shell.context.router }
    private(set) var pages: [MacPage] = []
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
            DispatchQueue.main.async { [weak self] in self?.sync(to: path) }
        }
    }

    // MARK: Following the router

    private func sync(to path: [AppRoute]) {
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
        // A swipe's previous page may still be in the view.
        for subview in view.subviews where subview !== top.view {
            subview.removeFromSuperview()
        }
        if previousTop !== top { previousTop.view.removeFromSuperview() }
        show(top)
        for page in removed where !pages.contains(page) {
            page.view.removeFromSuperview()
            page.removeFromParent()
        }
    }

    private func show(_ page: MacPage) {
        page.view.frame = view.bounds
        page.view.autoresizingMask = [.width, .height]
        if page.view.superview !== view { view.addSubview(page.view) }
        onTopPageChange?(page)
    }

    // MARK: Back swipe

    /// Whether a swipe can go back now: in the key window, over its root
    /// layer with no sheet up, with a previous page.
    fileprivate var canSwipeBack: Bool {
        guard swipe == nil, pages.count > 1, let window = view.window,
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
                // Once the fingers lift, the swipe has ended: the rest of
                // AppKit's settling animation changes nothing.
                guard let self, var swipe = self.swipe else { return }
                if phase == .ended || phase == .cancelled {
                    swipe.willGoBack = phase == .ended
                    self.swipe = swipe
                    self.finishSwipe()
                    return
                }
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
        } else {
            swipe.below.view.removeFromSuperview()
            swipe.top.view.frame = view.bounds
        }
        // Where the router is now, the previous page included.
        sync(to: peek { router.sectionPaths[section] ?? [] })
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
