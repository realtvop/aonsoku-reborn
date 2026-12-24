import AonsokuKit
import UIKit

/// What a stack asks of the shell that shows it.
@MainActor
protocol RouteStackShell: AnyObject {
    /// The Back button, its menu or a key is about to take `stack` back to
    /// its page at `index`, 0 being the root. Returns true when the shell
    /// takes the pop over: it changes the router, which pops the stack.
    func stack(_ stack: RouteStackController, shouldTakeOverPopTo index: Int) -> Bool
    /// `stack` started a pop, with a transition coordinator if it animates.
    func stackDidStartPop(_ stack: RouteStackController)
    /// `stack` finished a push or pop and may follow the router again.
    func stackDidSettle(_ stack: RouteStackController)
}

/// One tab's navigation stack. It follows the router's path for its tab
/// (`follow(_:animated:)`, which the shell calls) and tells the router of
/// the pops it makes itself: the Back button, its menu, a key or the swipe
/// back, as soon as the pop is certain. Its root and pages are hosted
/// SwiftUI until they are rewritten.
final class RouteStackController: UINavigationController, UINavigationControllerDelegate {
    /// The tab whose path the stack follows.
    let appTab: AppTab
    weak var shell: RouteStackShell?

    private let environment: ShellEnvironment
    /// The route of each page above the root, by page.
    private var pageRoutes: [ObjectIdentifier: AppRoute] = [:]
    /// The router's path is waiting for a transition under way to end.
    private var needsFollow = false
    /// The stack is popping for the router, not for its own Back button.
    private var isFollowing = false
    /// `pushViewController` is running.
    private var isPushing = false
    /// A swipe back let its page go and UIKit animates the rest, which a
    /// push may interrupt.
    private var isSwipeFinishing = false
    /// How many pages the stack showed when it last settled, or started a
    /// pop that is certain to finish.
    private var settledCount = 1
    /// Whether UIKit sees the delegate's animator method; see `offerAnimator(_:)`.
    private nonisolated(unsafe) var offersAnimator = false
    private let rootHeader: ScrollingRootHeader?
    private let statusBarBlur = StatusBarBlurView()
    private var playerSlot: PlayerSlot = .none

    private enum PlayerSlot {
        case none
        case padBar(PlayerBarDockSlot, bottom: NSLayoutConstraint)
        case legacyMini(LegacyMiniPlayerDockMarker)
    }

    /// Where a stack keeps the player's place.
    enum PlayerSlotKind: Equatable {
        /// The native tab bar accessory carries it, or nothing does.
        case none
        /// The iPad bar floats over the bottom of the content column.
        case padBar
        /// The mini player sits above the tab bar before iOS 26.
        case legacyMini
    }

    init(tab: AppTab, environment: ShellEnvironment) {
        appTab = tab
        rootHeader = tab == .home || tab == .library ? ScrollingRootHeader() : nil
        self.environment = environment
        super.init(nibName: nil, bundle: nil)
        delegate = self
        navigationBar.prefersLargeTitles = true
        setViewControllers([environment.makeRoot(for: tab, header: rootHeader)], animated: false)
    }

    @available(*, unavailable)
    required init?(coder aDecoder: NSCoder) {
        fatalError("init(coder:) is not supported")
    }

    override func viewDidLoad() {
        super.viewDidLoad()
        view.backgroundColor = .clear
        statusBarBlur.isHidden = true
        view.addSubview(statusBarBlur)
    }

    override func viewDidLayoutSubviews() {
        super.viewDidLayoutSubviews()
        // Home and Library draw their scrolling title in the same row as the account button.
        if let rootHeader, traitCollection.horizontalSizeClass == .compact,
           viewControllers.count == 1, let window = view.window, navigationBar.bounds.height > 0 {
            let bar = navigationBar.convert(navigationBar.bounds, to: window)
            let band = bar.minY...bar.maxY
            if rootHeader.compactTitleBand != band {
                Task { @MainActor in
                    rootHeader.compactTitleBand = band
                }
            }
        }
        // Above the pages and the bar, as high as the status bar plus the
        // top of the bar; the view itself blurs only the status bar.
        view.bringSubviewToFront(statusBarBlur)
        let height = view.safeAreaInsets.top + 48
        let frame = CGRect(x: 0, y: 0, width: view.bounds.width, height: height)
        if statusBarBlur.frame != frame { statusBarBlur.frame = frame }
        let leading = view.effectiveUserInterfaceLayoutDirection == .rightToLeft
            ? view.safeAreaInsets.right : view.safeAreaInsets.left
        if statusBarBlur.leadingInset != leading {
            statusBarBlur.leadingInset = leading
            statusBarBlur.setNeedsLayout()
        }
    }

    // MARK: Following the router

    /// The routes of the pages above the root, bottom first.
    var routes: [AppRoute] {
        viewControllers.dropFirst().compactMap { pageRoutes[ObjectIdentifier($0)] }
    }

    /// Shows `path` above the root: one push or pop where it can, otherwise
    /// the pages that differ replaced at once. A transition under way
    /// finishes first, but a page opened from the one a pop uncovers does
    /// not wait: it interrupts UIKit's swipe back once the finger let go,
    /// and ends `DetailZoomAnimator`'s pop at once.
    func follow(_ path: [AppRoute], animated: Bool) {
        let current = routes
        guard current != path else {
            needsFollow = false
            return
        }
        let opensPage = path.count == current.count + 1 && path.starts(with: current)
        if let coordinator = transitionCoordinator, !(opensPage && isSwipeFinishing) {
            if !needsFollow {
                needsFollow = true
                coordinator.animate(alongsideTransition: nil) { [weak self] _ in
                    DispatchQueue.main.async { [weak self] in
                        guard let self, needsFollow else { return }
                        needsFollow = false
                        shell?.stackDidSettle(self)
                    }
                }
            }
            if opensPage, #available(iOS 18, *) { DetailZoomTransitions.shared.finishClosing(in: self) }
            return
        }
        needsFollow = false
        let animated = animated && viewIfLoaded?.window != nil
        let common = zip(current, path).prefix { $0 == $1 }.count
        if common == current.count, path.count == current.count + 1, let route = path.last {
            push(NavigationSignposts.measure("Make page") { makePage(for: route) }, animated: animated)
        } else if common == path.count {
            isFollowing = true
            prepareToClose(animated: animated)
            NavigationSignposts.measure("Pop call") {
                _ = super.popToViewController(viewControllers[path.count], animated: animated)
            }
            isFollowing = false
        } else {
            let kept = Array(viewControllers.prefix(common + 1))
            let added = path[common...].map(makePage(for:))
            if added.count == 1, kept.count == viewControllers.count, let page = added.first {
                push(page, animated: animated)
            } else {
                isFollowing = true
                super.setViewControllers(kept + added, animated: animated)
                isFollowing = false
            }
        }
    }

    private func makePage(for route: AppRoute) -> UIViewController {
        let page = environment.makePage(for: route, in: appTab)
        pageRoutes[ObjectIdentifier(page)] = route
        return page
    }

    private func push(_ page: UIViewController, animated: Bool) {
        if #available(iOS 18, *) {
            // A link to an album or playlist zooms the page out of its artwork.
            offerAnimator(NavigationSignposts.measure("Prepare zoom") {
                DetailZoomTransitions.shared.prepareZoom(for: page, pushedOnto: self, animated: animated)
            })
        }
        isSwipeFinishing = false
        isPushing = true
        NavigationSignposts.measure("Push call") { super.pushViewController(page, animated: animated) }
        isPushing = false
    }

    /// An album or playlist opened from its artwork closes back into it.
    private func prepareToClose(animated: Bool) {
        guard #available(iOS 18, *), animated, viewControllers.count > 1, let page = topViewController else { return }
        offerAnimator(DetailZoomTransitions.shared.prepareToClose(page, in: self))
    }

    /// Shows UIKit the delegate's animator method only for a push or pop
    /// that has an animator. While a delegate has the method, whatever it
    /// returns, UIKit's own swipe back takes no touches once the stack's last
    /// transition was not UIKit's push or pop: a page an album closed onto
    /// could not be swiped away.
    private func offerAnimator(_ offers: Bool) {
        guard offers != offersAnimator else { return }
        offersAnimator = offers
        // UIKit looks up the delegate's methods only as it is set.
        delegate = nil
        delegate = self
    }

    override nonisolated func responds(to aSelector: Selector!) -> Bool {
        if aSelector == #selector(
            UINavigationControllerDelegate.navigationController(_:animationControllerFor:from:to:)
        ) {
            return offersAnimator
        }
        return super.responds(to: aSelector)
    }

    // MARK: Pops the stack makes itself

    override func popViewController(animated: Bool) -> UIViewController? {
        if !isFollowing { NavigationSignposts.beginTransition("Pop") }
        if !isFollowing, viewControllers.count > 1,
           shell?.stack(self, shouldTakeOverPopTo: viewControllers.count - 2) == true {
            return nil
        }
        prepareToClose(animated: animated)
        return super.popViewController(animated: animated)
    }

    override func popToViewController(_ viewController: UIViewController, animated: Bool) -> [UIViewController]? {
        if !isFollowing, let index = viewControllers.firstIndex(where: { $0 === viewController }),
           index < viewControllers.count - 1,
           shell?.stack(self, shouldTakeOverPopTo: index) == true {
            return nil
        }
        prepareToClose(animated: animated)
        return super.popToViewController(viewController, animated: animated)
    }

    override func popToRootViewController(animated: Bool) -> [UIViewController]? {
        if !isFollowing, viewControllers.count > 1, shell?.stack(self, shouldTakeOverPopTo: 0) == true {
            return nil
        }
        prepareToClose(animated: animated)
        return super.popToRootViewController(animated: animated)
    }

    // MARK: UINavigationControllerDelegate

    /// UIKit asks only for pages without a `preferredTransition`; nil keeps
    /// its own push and pop.
    func navigationController(
        _ navigationController: UINavigationController,
        animationControllerFor operation: UINavigationController.Operation,
        from fromVC: UIViewController, to toVC: UIViewController
    ) -> (any UIViewControllerAnimatedTransitioning)? {
        guard #available(iOS 18, *) else { return nil }
        return switch operation {
        case .push: DetailZoomTransitions.shared.openingAnimator(for: toVC)
        case .pop: DetailZoomTransitions.shared.closingAnimator(for: fromVC, in: self)
        default: nil
        }
    }

    func navigationController(
        _ navigationController: UINavigationController, willShow viewController: UIViewController, animated: Bool
    ) {
        if viewControllers.count < settledCount {
            shell?.stackDidStartPop(self)
        }
        NavigationSignposts.event("Transition begins")
        NavigationSignposts.markNextFrame("First frame")
        guard let coordinator = transitionCoordinator else { return }
        let isPop = viewControllers.count < settledCount
        /// The router's path before it learned of the swipe back.
        var swipedPath: [AppRoute]?
        if isPop, !coordinator.isInteractive {
            reportPop()
        } else if isPop {
            coordinator.notifyWhenInteractionChanges { [weak self] context in
                guard let self else { return }
                guard !context.isInteractive, !context.isCancelled else {
                    isSwipeFinishing = false
                    return
                }
                isSwipeFinishing = canInterruptSwipe(of: context.viewController(forKey: .from))
                guard swipedPath == nil else { return }
                swipedPath = environment.router.path(for: appTab)
                reportPop()
                environment.router.followPathsNow()
            }
        }
        coordinator.animate(alongsideTransition: nil) { [weak self] context in
            guard let self else { return }
            if isPop { isSwipeFinishing = false }
            // A cancelled swipe back shows no page, and the stack stays.
            guard context.isCancelled else { return }
            settledCount = viewControllers.count
            if let swipedPath { environment.router.restorePath(of: appTab, to: swipedPath) }
            shell?.stackDidSettle(self)
        }
    }

    /// Whether UIKit takes a push while its swipe back of `page` finishes:
    /// its zoom does from iOS 18, its plain pop from iOS 26.
    private func canInterruptSwipe(of page: UIViewController?) -> Bool {
        if #available(iOS 26, *) { return true }
        guard #available(iOS 18, *), let page else { return false }
        return DetailZoomTransitions.shared.isZoomed(page)
    }

    /// The router goes back with a pop the stack made itself, before a link
    /// on the uncovered page adds to its path: told only once the pop is
    /// done, it would drop the page that link opened.
    private func reportPop() {
        guard viewControllers.count < settledCount else { return }
        settledCount = viewControllers.count
        let path = environment.router.path(for: appTab)
        let current = routes
        if current.count < path.count, path.starts(with: current) {
            environment.router.popPath(of: appTab, toDepth: current.count)
        }
    }

    func navigationController(
        _ navigationController: UINavigationController, didShow viewController: UIViewController, animated: Bool
    ) {
        NavigationSignposts.endTransition()
        if #available(iOS 18, *) { DetailZoomTransitions.shared.pageDidSettle(viewController) }
        // The end of a pop that a push interrupts must not take the new
        // page's animator and route.
        if !isPushing {
            if viewController === topViewController { offerAnimator(false) }
            let shown = Set(viewControllers.map(ObjectIdentifier.init))
            pageRoutes = pageRoutes.filter { shown.contains($0.key) }
        }
        // A pop without a transition has yet to reach the router. (A path
        // that grew while a push ran is followed next, not undone.)
        reportPop()
        settledCount = viewControllers.count
        shell?.stackDidSettle(self)
    }

    // MARK: Chrome

    /// Hide the stack blur wherever the page draws its own soft top edge.
    func setStatusBarBlurHidden(_ hidden: Bool) {
        if statusBarBlur.isHidden != hidden { statusBarBlur.isHidden = hidden }
    }

    /// Keeps the player's place at the bottom of the stack. `isActive`: the
    /// stack is the one on screen, so its slot reports.
    func updatePlayerSlot(
        _ kind: PlayerSlotKind, isActive: Bool, isSidebarShown: Bool, sidebarLayoutRevision: Int,
        hasBottomInset: Bool
    ) {
        loadViewIfNeeded()
        switch (kind, playerSlot) {
        case let (.padBar, .padBar(slot, bottom)):
            let padding = PlayerBarLayout.bottomPadding(hasBottomInset: hasBottomInset)
            if bottom.constant != -padding { bottom.constant = -padding }
            slot.update(
                isActive: isActive, isSidebarShown: isSidebarShown, sidebarLayoutRevision: sidebarLayoutRevision
            )
        case let (.legacyMini, .legacyMini(marker)):
            marker.update(isActive: isActive)
        case (.none, .none):
            break
        default:
            removePlayerSlot()
            installPlayerSlot(kind)
            updatePlayerSlot(
                kind, isActive: isActive, isSidebarShown: isSidebarShown,
                sidebarLayoutRevision: sidebarLayoutRevision, hasBottomInset: hasBottomInset
            )
        }
    }

    private func removePlayerSlot() {
        switch playerSlot {
        case let .padBar(slot, _):
            slot.update(isActive: false, isSidebarShown: false, sidebarLayoutRevision: 0)
            slot.removeFromSuperview()
        case let .legacyMini(marker):
            marker.update(isActive: false)
            marker.removeFromSuperview()
            additionalSafeAreaInsets.bottom = 0
        case .none:
            break
        }
        playerSlot = .none
    }

    private func installPlayerSlot(_ kind: PlayerSlotKind) {
        let state = environment.nowPlaying
        switch kind {
        case .none:
            playerSlot = .none
        case .padBar:
            // The bar floats over the pages, each of which keeps room for it.
            let slot = PlayerBarDockSlot(state: state)
            slot.translatesAutoresizingMaskIntoConstraints = false
            view.addSubview(slot)
            let bottom = slot.bottomAnchor.constraint(equalTo: view.safeAreaLayoutGuide.bottomAnchor)
            NSLayoutConstraint.activate([
                slot.leadingAnchor.constraint(equalTo: view.leadingAnchor),
                slot.trailingAnchor.constraint(equalTo: view.trailingAnchor),
                slot.heightAnchor.constraint(equalToConstant: PlayerBarLayout.height),
                bottom,
            ])
            playerSlot = .padBar(slot, bottom: bottom)
        case .legacyMini:
            // The pages and the bottom toolbar end above the mini player.
            let room = LegacyMiniPlayerDockMarker.height + LegacyMiniPlayerDockMarker.verticalInset * 2
            additionalSafeAreaInsets.bottom = room
            let marker = LegacyMiniPlayerDockMarker(state: state)
            marker.translatesAutoresizingMaskIntoConstraints = false
            view.addSubview(marker)
            let guide = view.safeAreaLayoutGuide
            let inset = LegacyMiniPlayerDockMarker.horizontalInset
            NSLayoutConstraint.activate([
                marker.leadingAnchor.constraint(equalTo: guide.leadingAnchor, constant: inset),
                marker.trailingAnchor.constraint(equalTo: guide.trailingAnchor, constant: -inset),
                marker.heightAnchor.constraint(equalToConstant: LegacyMiniPlayerDockMarker.height),
                marker.bottomAnchor.constraint(
                    equalTo: guide.bottomAnchor, constant: room - LegacyMiniPlayerDockMarker.verticalInset
                ),
            ])
            playerSlot = .legacyMini(marker)
        }
    }
}
