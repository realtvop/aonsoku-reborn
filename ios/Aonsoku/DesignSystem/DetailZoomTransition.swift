import SwiftUI
import UIKit

// MARK: - Keys

/// The album or playlist page that the artwork zoom opens.
enum DetailZoomKey: Hashable {
    case album(String)
    case playlist(String)
}

extension AppRoute {
    /// The page this route opens with the artwork zoom, when it shows one.
    var detailZoomKey: DetailZoomKey? {
        switch self {
        case let .album(id, _): .album(id)
        case let .playlist(id): .playlist(id)
        default: nil
        }
    }
}

// MARK: - Modifiers

extension EnvironmentValues {
    @Entry var albumZoomSlot: AlbumZoomSlot?
}

struct AlbumZoomSlot {
    let key: DetailZoomKey
    var isDestination = false

    func host<Content: View>(
        coverID: String?, @ViewBuilder content: () -> Content
    ) -> some View {
        let configuration = UIHostingConfiguration(content: content).margins(.all, 0)
        return DetailZoomAnchor(
            role: isDestination ? .destination : .source, key: key,
            setArtworkHidden: nil, artwork: AlbumZoomArtwork(coverID: coverID, configuration: configuration)
        )
    }
}

extension View {
    /// Marks the artwork a link to `key` zooms out of. The page grows from
    /// this artwork with its own cover lined up on it, as the mini player
    /// grows into Now Playing. Earlier systems than iOS 18 push as before.
    @ViewBuilder
    func detailZoomSource(_ key: DetailZoomKey) -> some View {
        if DetailZoom.isSupported, case .album = key {
            environment(\.albumZoomSlot, AlbumZoomSlot(key: key))
        } else {
            modifier(DetailZoomSourceModifier(key: key))
        }
    }

    /// Marks the cover that the zoom into `key`'s page lands on.
    @ViewBuilder
    func detailZoomDestination(_ key: DetailZoomKey) -> some View {
        if DetailZoom.isSupported, case .album = key {
            environment(\.albumZoomSlot, AlbumZoomSlot(key: key, isDestination: true))
        } else {
            background {
                if DetailZoom.isSupported {
                    DetailZoomAnchor(role: .destination, key: key, setArtworkHidden: nil)
                }
            }
        }
    }
}

private struct DetailZoomSourceModifier: ViewModifier {
    let key: DetailZoomKey
    /// Hidden while the page zooms back into this artwork, so the artwork
    /// does not show twice while the page is dragged away from it.
    @State private var isArtworkHidden = false

    func body(content: Content) -> some View {
        content
            .opacity(isArtworkHidden ? 0 : 1)
            .background {
                if DetailZoom.isSupported {
                    DetailZoomAnchor(role: .source, key: key, setArtworkHidden: { hidden in
                        var transaction = Transaction()
                        transaction.disablesAnimations = true
                        withTransaction(transaction) { isArtworkHidden = hidden }
                    })
                }
            }
    }
}

/// Entry points available on every system. The zoom itself needs iOS 18.
enum DetailZoom {
    static let isSupported: Bool = {
        if #available(iOS 18.0, *) { return true }
        return false
    }()

    /// Records that a link appended `route` to a navigation stack, just
    /// before the stack pushes its page.
    static func noteLinkPush(_ route: AppRoute) {
        if #available(iOS 18.0, *) {
            DetailZoomTransitions.shared.noteLinkPush(route.detailZoomKey)
        }
    }
}

// MARK: - Anchors

private struct AlbumZoomArtwork {
    let coverID: String?
    let configuration: any UIContentConfiguration
}

/// Album slots host the artwork surface. Playlist anchors only supply geometry.
private final class DetailZoomAnchorView: UIView {
    enum Role {
        case source
        case destination
    }

    var role = Role.source
    var key: DetailZoomKey?
    /// Hides or shows the SwiftUI artwork in front of a source anchor.
    var setArtworkHidden: ((Bool) -> Void)?
    private(set) var artwork: AlbumZoomArtwork?
    private(set) var artworkView: (UIView & UIContentView)?

    override init(frame: CGRect) {
        super.init(frame: frame)
        isUserInteractionEnabled = false
        accessibilityElementsHidden = true
        layer.cornerCurve = .continuous
    }

    /// Rounded as the cover it stands for, by the size it is laid out at.
    override func layoutSubviews() {
        super.layoutSubviews()
        layer.cornerRadius = Layout.artworkRadius(side: min(bounds.width, bounds.height))
    }

    override func didMoveToWindow() {
        super.didMoveToWindow()
        restoreDestinationArtwork()
    }

    func updateArtwork(_ artwork: AlbumZoomArtwork?, key: DetailZoomKey, role: Role) {
        if self.key != key || self.role != role || self.artwork?.coverID != artwork?.coverID {
            installArtwork(nil)
        }
        self.key = key
        self.role = role
        self.artwork = artwork
        if let artworkView, let artwork {
            artworkView.configuration = artwork.configuration
        } else {
            installArtwork(artwork?.configuration.makeContentView())
        }
        restoreDestinationArtwork()
    }

    /// Keep both slots ready for UIKit's snapshots while carrying the original
    /// live surface into the page and back.
    func swapArtwork(with other: DetailZoomAnchorView) {
        guard let ours = artworkView, let theirs = other.artworkView else { return }
        ours.removeFromSuperview()
        theirs.removeFromSuperview()
        installArtwork(theirs)
        other.installArtwork(ours)
    }

    func installArtwork(_ view: (UIView & UIContentView)?) {
        if artworkView?.superview === self { artworkView?.removeFromSuperview() }
        artworkView = view
        guard let view, let artwork else { return }
        view.configuration = artwork.configuration
        view.clipsToBounds = false
        view.frame = bounds
        view.autoresizingMask = [.flexibleWidth, .flexibleHeight]
        addSubview(view)
        view.layoutIfNeeded()
    }

    private func restoreDestinationArtwork() {
        guard #available(iOS 18.0, *), window != nil, role == .destination, artwork != nil else { return }
        DetailZoomTransitions.shared.restoreDestinationArtwork(in: self)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }
}

private struct DetailZoomAnchor: UIViewRepresentable {
    let role: DetailZoomAnchorView.Role
    let key: DetailZoomKey
    let setArtworkHidden: ((Bool) -> Void)?
    var artwork: AlbumZoomArtwork? = nil

    func makeUIView(context: Context) -> DetailZoomAnchorView {
        let view = DetailZoomAnchorView(frame: .zero)
        if #available(iOS 18.0, *) {
            DetailZoomTransitions.shared.register(view)
        }
        return view
    }

    func updateUIView(_ view: DetailZoomAnchorView, context: Context) {
        view.setArtworkHidden = setArtworkHidden
        view.updateArtwork(artwork, key: key, role: role)
    }
}

// MARK: - Transition

/// Opens album and playlist pages from the tapped artwork and closes them
/// back into it. `DetailZoomAnimator` runs the push and the pops no finger
/// drives; UIKit's zoom transition runs the swipe back, which it can follow.
/// UIKit asks for an animator only while the page has no
/// `preferredTransition`, so the page has the zoom only while it rests
/// (`pageDidSettle(_:)`). `RouteStackController` prepares each page it pushes
/// (`prepareZoom(for:pushedOnto:)`) or pops (`prepareToClose(_:in:)`), and
/// `AppWindow` reports where links are tapped (`noteTouch(at:in:)`).
@available(iOS 18.0, *)
final class DetailZoomTransitions {
    static let shared = DetailZoomTransitions()

    /// A zoom from one artwork into one page, and back.
    private final class Zoom {
        let key: DetailZoomKey
        weak var source: DetailZoomAnchorView?
        /// Where the artwork was, in window coordinates, to find it again
        /// after a list recreated its view.
        var sourceFrame: CGRect
        private let albumCoverID: String?
        private let sharedArtwork: (UIView & UIContentView)?
        private var artworkReturned = false
        /// The animator to give UIKit for the push or pop about to start.
        var next: Move?
        /// When UIKit let a swipe back begin.
        var swipeBegan: CFTimeInterval = -.infinity
        /// The page is zooming back without a finger on it, also once a
        /// swipe back let it go: no touch catches it on the way.
        var isPoppingOnItsOwn = false

        enum Move {
            case opening
            case closing
        }

        init(key: DetailZoomKey, source: DetailZoomAnchorView, sourceFrame: CGRect) {
            self.key = key
            self.source = source
            self.sourceFrame = sourceFrame
            albumCoverID = source.artwork?.coverID
            sharedArtwork = source.artworkView
        }

        func placeArtwork(in slot: DetailZoomAnchorView) {
            guard !artworkReturned, slot.key == key, let artwork = slot.artwork, artwork.coverID == albumCoverID,
                  let sharedArtwork, slot.artworkView !== sharedArtwork
            else { return }
            UIView.performWithoutAnimation {
                if let current = sharedArtwork.superview as? DetailZoomAnchorView {
                    current.swapArtwork(with: slot)
                } else {
                    slot.installArtwork(sharedArtwork)
                }
            }
        }

        func returnArtwork(to slot: DetailZoomAnchorView?) {
            if let slot { placeArtwork(in: slot) }
            artworkReturned = true
        }
    }

    private let anchors = NSHashTable<DetailZoomAnchorView>.weakObjects()
    /// Pages that opened with the zoom and keep it until they are popped.
    private let zoomedPages = NSMapTable<UIViewController, Zoom>.weakToStrongObjects()
    private var pendingPush: (key: DetailZoomKey, time: CFTimeInterval)?
    /// The pop under way that no finger holds, and the page it uncovers.
    private var runningPop: RunningPop?
    /// Closes the page of the last pop that UIKit's zoom did not run.
    private weak var closingAnimator: DetailZoomAnimator?

    private struct RunningPop {
        weak var navigation: UINavigationController?
        weak var destination: UIView?
    }
    private var lastTouch: (point: CGPoint, time: CFTimeInterval)?
    private weak var lastTouchWindow: UIWindow?

    private init() {}

    fileprivate func register(_ anchor: DetailZoomAnchorView) {
        anchors.add(anchor)
    }

    func noteLinkPush(_ key: DetailZoomKey?) {
        pendingPush = key.map { (key: $0, time: CACurrentMediaTime()) }
    }

    /// A touch began or ended at `point` in `window`: links do not report
    /// where they were tapped.
    func noteTouch(at point: CGPoint, in window: UIWindow) {
        lastTouch = (point, CACurrentMediaTime())
        lastTouchWindow = window
    }

    /// Gives the page a link is pushing the zoom out of the tapped artwork.
    /// The stack calls it for every page it pushes, just before the push.
    /// Returns whether `openingAnimator(for:)` has an animator for it.
    func prepareZoom(
        for page: UIViewController, pushedOnto navigationController: UINavigationController, animated: Bool
    ) -> Bool {
        // The touches go to the new page, also when it opens during a pop.
        if runningPop?.navigation === navigationController { runningPop = nil }
        guard let pending = pendingPush else { return false }
        pendingPush = nil
        guard animated, CACurrentMediaTime() - pending.time < 1,
              let sourceController = navigationController.topViewController, sourceController !== page,
              let container = sourceController.viewIfLoaded,
              let source = tappedSource(for: pending.key, in: container)
        else { return false }
        let zoom = Zoom(key: pending.key, source: source.anchor, sourceFrame: source.frame)
        zoom.next = .opening
        zoomedPages.setObject(zoom, forKey: page)
        return true
    }

    /// The stack is about to pop `page`, its top page. Unless a swipe back
    /// drives the pop, the page closes with `DetailZoomAnimator`: returns
    /// whether `closingAnimator(for:in:)` has one for it.
    func prepareToClose(_ page: UIViewController, in navigationController: UINavigationController) -> Bool {
        guard let zoom = zoomedPages.object(forKey: page), navigationController.transitionCoordinator == nil,
              CACurrentMediaTime() - zoom.swipeBegan > 0.25, !Self.isSwipingBack(in: navigationController)
        else { return false }
        zoom.next = .closing
        page.preferredTransition = nil
        return true
    }

    /// `page` is at rest on top of its stack: the swipe back zooms it back
    /// into its artwork. Setting the transition adds its gesture.
    func pageDidSettle(_ page: UIViewController) {
        guard let zoom = zoomedPages.object(forKey: page) else { return }
        zoom.next = nil
        if page.preferredTransition == nil { page.preferredTransition = transition(zoom) }
    }

    /// The stack to pop when UIKit dismisses `page` because a swipe back
    /// just began on it. UIKit's zoom learns that its page is in a stack
    /// only by running one of its transitions. `DetailZoomAnimator` runs the
    /// push, so the zoom takes the page for a presented one, and its first
    /// swipe calls `dismiss` where it would pop. The pop it gets instead is
    /// interactive all the same: the zoom's gesture is active by then.
    func stackForSwipeBack(of page: UIViewController) -> UINavigationController? {
        guard let zoom = zoomedPages.object(forKey: page), CACurrentMediaTime() - zoom.swipeBegan < 0.25,
              page.presentedViewController == nil,
              let stack = page.navigationController, stack.topViewController === page,
              stack.viewControllers.count > 1, stack.transitionCoordinator == nil
        else { return nil }
        return stack
    }

    /// The animator for a push of `page`, when a link opens it from artwork.
    func openingAnimator(for page: UIViewController) -> DetailZoomAnimator? {
        guard let zoom = zoomedPages.object(forKey: page), zoom.next == .opening else { return nil }
        zoom.next = nil
        return DetailZoomAnimator(isOpening: true) { [weak self] context in
            guard let self else { return .init() }
            return .init(
                artwork: zoom.source.flatMap { Self.frame(of: $0, in: context.containerView) },
                cover: coverFrame(for: zoom, in: page)
            )
        } completion: { _ in }
    }

    /// The animator for a pop of `page` that no gesture drives.
    func closingAnimator(
        for page: UIViewController, in navigationController: UINavigationController
    ) -> DetailZoomAnimator? {
        guard let zoom = zoomedPages.object(forKey: page), zoom.next == .closing else { return nil }
        zoom.next = nil
        let animator = DetailZoomAnimator(isOpening: false) { [weak self, weak navigationController] context in
            guard let self, let list = context.view(forKey: .to) else { return .init() }
            runningPop = RunningPop(navigation: navigationController, destination: list)
            let source = NavigationSignposts.measure("Zoom source lookup") {
                self.returningSource(for: zoom, in: list)
            }
            return .init(
                artwork: source.flatMap { Self.frame(of: $0, in: context.containerView) },
                cover: coverFrame(for: zoom, in: page)
            )
        } completion: { [weak self, weak navigationController] finished in
            guard let self else { return }
            if runningPop?.navigation === navigationController { runningPop = nil }
            if finished { zoom.returnArtwork(to: zoom.source) }
        }
        closingAnimator = animator
        return animator
    }

    /// A link opened a page while another closes in `navigationController`:
    /// the closing page is gone at once, so that the new one need not wait.
    func finishClosing(in navigationController: UINavigationController) {
        guard runningPop?.navigation === navigationController else { return }
        closingAnimator?.finishNow()
    }

    /// Whether `page` opened with the zoom, which its swipe back runs too.
    func isZoomed(_ page: UIViewController) -> Bool {
        zoomedPages.object(forKey: page) != nil
    }

    private static func isSwipingBack(in navigationController: UINavigationController) -> Bool {
        var gestures = [navigationController.interactivePopGestureRecognizer]
        if #available(iOS 26, *) { gestures.append(navigationController.interactiveContentPopGestureRecognizer) }
        return gestures.contains { $0?.state == .began || $0?.state == .changed }
    }

    /// All of `anchor` in `container`, if any of it is on screen.
    private static func frame(of anchor: DetailZoomAnchorView, in container: UIView) -> CGRect? {
        visibleFrame(of: anchor) == nil ? nil : anchor.convert(anchor.bounds, to: container)
    }

    /// The SwiftUI header can recreate its slot when the window changes size.
    fileprivate func restoreDestinationArtwork(in slot: DetailZoomAnchorView) {
        var responder = slot.next
        while let current = responder {
            if let page = current as? UIViewController, let zoom = zoomedPages.object(forKey: page),
               zoom.key == slot.key {
                zoom.placeArtwork(in: slot)
                return
            }
            responder = current.next
        }
    }

    private func transition(_ zoom: Zoom) -> UIViewController.Transition {
        let options = UIViewController.Transition.ZoomOptions()
        options.alignmentRectProvider = { context in
            self.coverFrame(for: zoom, in: context.zoomedViewController)
        }
        // Swiping back from the edge zooms the page back into its artwork. A
        // vertical drag keeps scrolling the page and pulling to refresh.
        options.interactiveDismissShouldBegin = { context in
            // A pop on its own runs to its end: a tap during it is meant
            // for the page it uncovers.
            let begins = !zoom.isPoppingOnItsOwn && context.willBegin
                && abs(context.velocity.dy) <= abs(context.velocity.dx)
            if begins { zoom.swipeBegan = CACurrentMediaTime() }
            return begins
        }
        return .zoom(options: options) { context in
            self.sourceView(for: zoom, in: context)
        }
    }

    private func sourceView(
        for zoom: Zoom, in context: UIViewController.Transition.ZoomSourceViewProviderContext
    ) -> UIView? {
        guard let container = context.sourceViewController.viewIfLoaded else { return nil }
        let page = context.zoomedViewController
        guard let coordinator = page.transitionCoordinator,
              coordinator.viewController(forKey: .from) === page
        else {
            return zoom.source.flatMap { $0.isDescendant(of: container) ? $0 : nil }
        }
        if let navigation = context.sourceViewController.navigationController {
            let letGo = { [weak self, weak navigation, weak container] in
                zoom.isPoppingOnItsOwn = true
                self?.runningPop = RunningPop(navigation: navigation, destination: container)
            }
            if coordinator.isInteractive {
                // Once the finger lets the page go, the list takes the touches.
                coordinator.notifyWhenInteractionChanges { context in
                    if !context.isInteractive, !context.isCancelled { letGo() }
                }
            } else {
                letGo()
            }
            coordinator.animate(alongsideTransition: nil) { [weak self, weak navigation] _ in
                zoom.isPoppingOnItsOwn = false
                if let self, runningPop?.navigation === navigation { runningPop = nil }
            }
        }
        let returning = NavigationSignposts.measure("Zoom source lookup") { returningSource(for: zoom, in: container) }
        guard let source = returning else { return nil }
        if source.artwork != nil {
            coordinator.animate(alongsideTransition: nil) { [weak container] context in
                guard !context.isCancelled else { return }
                zoom.returnArtwork(to: container.flatMap { self.returningSource(for: zoom, in: $0) })
            }
        } else {
            hideArtwork(of: source, during: coordinator, in: container)
        }
        return source
    }

    /// Where a touch that lands while a page zooms back with no finger on
    /// it (the Back button's pop, or a swipe back once let go) goes: on the
    /// shrinking page or the transition's own views it would catch the page
    /// on its way (UIKit's zoom is interruptible), so it goes to the page
    /// being uncovered, as after the pop. While an
    /// animator runs, UIKit takes no touches in the stack at all, and the
    /// hit is a view around it. `AppWindow` asks for every hit test.
    func hit(_ hit: UIView?, at point: CGPoint, in window: UIWindow, with event: UIEvent?) -> UIView? {
        guard let pop = runningPop, let hit else { return hit }
        guard let navigation = pop.navigation, let destination = pop.destination,
              navigation.transitionCoordinator != nil
        else {
            runningPop = nil
            return hit
        }
        let bar = navigation.navigationBar
        guard destination.window === window,
              hit.isDescendant(of: navigation.view) || navigation.view.isDescendant(of: hit),
              !hit.isDescendant(of: destination), !hit.isDescendant(of: bar),
              !bar.bounds.contains(bar.convert(point, from: window))
        else { return hit }
        return destination.hitTest(destination.convert(point, from: window), with: event) ?? hit
    }

    /// The artwork a page zooms back into: the one it opened from, or the
    /// same item's artwork nearest to where that was, when a list recreated
    /// its view in the meantime.
    private func returningSource(for zoom: Zoom, in container: UIView) -> DetailZoomAnchorView? {
        let candidates = anchors(.source, for: zoom.key, in: container)
        if let source = zoom.source, candidates.contains(where: { $0 === source }) {
            // The page shrinks on its own when the artwork is out of sight.
            return source.window == nil || Self.visibleFrame(of: source) != nil ? source : nil
        }
        let nearest = candidates
            .compactMap { anchor in Self.visibleFrame(of: anchor).map { (anchor: anchor, frame: $0) } }
            .min { first, second in
                Self.distance(between: first.frame, and: zoom.sourceFrame)
                    < Self.distance(between: second.frame, and: zoom.sourceFrame)
            }
        zoom.source = nearest?.anchor
        if let nearest { zoom.sourceFrame = nearest.frame }
        return nearest?.anchor
    }

    /// Hide the SwiftUI artwork in front of a transparent source until the
    /// page is gone or the swipe back is cancelled.
    private func hideArtwork(
        of source: DetailZoomAnchorView, during coordinator: UIViewControllerTransitionCoordinator,
        in container: UIView
    ) {
        guard let setArtworkHidden = source.setArtworkHidden else { return }
        setArtworkHidden(true)
        let isQueued = coordinator.animate(alongsideTransition: nil) { _ in
            setArtworkHidden(false)
            // Show the artwork in the frame that removes the page.
            container.layoutIfNeeded()
        }
        if !isQueued { setArtworkHidden(false) }
    }

    /// The page's cover in the page's own coordinates, which UIKit lines up
    /// with the artwork. Without it, the whole page grows from the artwork.
    private func coverFrame(for zoom: Zoom, in page: UIViewController) -> CGRect? {
        guard let view = page.viewIfLoaded else { return nil }
        NavigationSignposts.measure("Page layout for the zoom") { view.layoutIfNeeded() }
        guard let cover = anchors(.destination, for: zoom.key, in: view).first else { return nil }
        let frame = cover.convert(cover.bounds, to: view)
        let visible = frame.intersection(view.bounds)
        guard frame.width > 1, frame.height > 1, !visible.isNull,
              visible.width * visible.height >= frame.width * frame.height / 2
        else { return nil }
        zoom.placeArtwork(in: cover)
        return frame
    }

    /// The artwork the user tapped. Several links on a page can open the
    /// same album, so the touch decides between them.
    private func tappedSource(
        for key: DetailZoomKey, in container: UIView
    ) -> (anchor: DetailZoomAnchorView, frame: CGRect)? {
        let visible = anchors(.source, for: key, in: container).compactMap { anchor in
            Self.visibleFrame(of: anchor).map { (anchor: anchor, frame: $0) }
        }
        if let touch = lastTouch, CACurrentMediaTime() - touch.time < 1.5 {
            let touched = visible.filter { $0.anchor.window === lastTouchWindow }
            if let hit = touched.first(where: { $0.frame.insetBy(dx: -4, dy: -4).contains(touch.point) }) {
                return hit
            }
            // A card links from beside its artwork too.
            let nearest = touched.min { first, second in
                Self.distance(from: touch.point, to: first.frame) < Self.distance(from: touch.point, to: second.frame)
            }
            if let nearest { return nearest }
        }
        // Without a touch (from a keyboard, say), only a single artwork is unambiguous.
        return visible.count == 1 ? visible[0] : nil
    }

    private func anchors(
        _ role: DetailZoomAnchorView.Role, for key: DetailZoomKey, in container: UIView
    ) -> [DetailZoomAnchorView] {
        anchors.allObjects.filter { $0.role == role && $0.key == key && $0.isDescendant(of: container) }
    }

    /// The part of `view` inside its window, in window coordinates.
    private static func visibleFrame(of view: UIView) -> CGRect? {
        guard let window = view.window else { return nil }
        let frame = view.convert(view.bounds, to: window).intersection(window.bounds)
        return frame.isNull || frame.isEmpty ? nil : frame
    }

    private static func distance(between first: CGRect, and second: CGRect) -> CGFloat {
        hypot(first.midX - second.midX, first.midY - second.midY)
    }

    private static func distance(from point: CGPoint, to rect: CGRect) -> CGFloat {
        let dx = max(rect.minX - point.x, 0, point.x - rect.maxX)
        let dy = max(rect.minY - point.y, 0, point.y - rect.maxY)
        return hypot(dx, dy)
    }
}
