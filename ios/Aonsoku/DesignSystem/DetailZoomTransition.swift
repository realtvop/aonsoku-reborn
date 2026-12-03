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
        coverID: String?, cornerRadius: CGFloat, @ViewBuilder content: () -> Content
    ) -> some View {
        let configuration = UIHostingConfiguration(content: content).margins(.all, 0)
        return DetailZoomAnchor(
            role: isDestination ? .destination : .source, key: key, cornerRadius: cornerRadius,
            setArtworkHidden: nil, artwork: AlbumZoomArtwork(coverID: coverID, configuration: configuration)
        )
    }
}

extension View {
    /// Marks the artwork a link to `key` zooms out of. The page grows from
    /// this artwork with its own cover lined up on it, as the mini player
    /// grows into Now Playing. Earlier systems than iOS 18 push as before.
    @ViewBuilder
    func detailZoomSource(_ key: DetailZoomKey, cornerRadius: CGFloat) -> some View {
        if DetailZoom.isSupported, case .album = key {
            environment(\.albumZoomSlot, AlbumZoomSlot(key: key))
        } else {
            modifier(DetailZoomSourceModifier(key: key, cornerRadius: cornerRadius))
        }
    }

    /// Marks the cover that the zoom into `key`'s page lands on.
    @ViewBuilder
    func detailZoomDestination(_ key: DetailZoomKey, cornerRadius: CGFloat) -> some View {
        if DetailZoom.isSupported, case .album = key {
            environment(\.albumZoomSlot, AlbumZoomSlot(key: key, isDestination: true))
        } else {
            background {
                if DetailZoom.isSupported {
                    DetailZoomAnchor(role: .destination, key: key, cornerRadius: cornerRadius, setArtworkHidden: nil)
                }
            }
        }
    }
}

private struct DetailZoomSourceModifier: ViewModifier {
    let key: DetailZoomKey
    let cornerRadius: CGFloat
    /// Hidden while the page zooms back into this artwork, so the artwork
    /// does not show twice while the page is dragged away from it.
    @State private var isArtworkHidden = false

    func body(content: Content) -> some View {
        content
            .opacity(isArtworkHidden ? 0 : 1)
            .background {
                if DetailZoom.isSupported {
                    DetailZoomAnchor(role: .source, key: key, cornerRadius: cornerRadius, setArtworkHidden: { hidden in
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
    /// before SwiftUI pushes its page.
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
    let cornerRadius: CGFloat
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
        view.layer.cornerRadius = cornerRadius
        view.setArtworkHidden = setArtworkHidden
        view.updateArtwork(artwork, key: key, role: role)
    }
}

// MARK: - Transition

/// Opens album and playlist pages from the tapped artwork with UIKit's zoom
/// transition. SwiftUI's own zoom navigation transition cannot line the
/// page's cover up with the artwork, and SwiftUI pushes its hosting
/// controllers itself, so the transition is attached as they are pushed.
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
    private var lastTouch: (point: CGPoint, time: CFTimeInterval)?
    private weak var lastTouchWindow: UIWindow?
    private var isInstalled = false

    private init() {}

    fileprivate func register(_ anchor: DetailZoomAnchorView) {
        installIfNeeded()
        anchors.add(anchor)
    }

    func noteLinkPush(_ key: DetailZoomKey?) {
        pendingPush = key.map { (key: $0, time: CACurrentMediaTime()) }
    }

    fileprivate func noteTouch(at point: CGPoint, in window: UIWindow) {
        lastTouch = (point, CACurrentMediaTime())
        lastTouchWindow = window
    }

    /// Attaches the zoom to the page a link is pushing.
    fileprivate func willPush(
        _ page: UIViewController, onto navigationController: UINavigationController, animated: Bool
    ) {
        if zoomedPages.object(forKey: page) != nil {
            // A page pushed again starts without its earlier zoom.
            zoomedPages.removeObject(forKey: page)
            page.preferredTransition = nil
        }
        guard let pending = pendingPush else { return }
        pendingPush = nil
        guard animated, CACurrentMediaTime() - pending.time < 1,
              let sourceController = navigationController.topViewController, sourceController !== page,
              let container = sourceController.viewIfLoaded,
              let source = tappedSource(for: pending.key, in: container)
        else { return }
        let zoom = Zoom(key: pending.key, source: source.anchor, sourceFrame: source.frame)
        page.preferredTransition = transition(zoom)
        zoomedPages.setObject(zoom, forKey: page)
    }

    /// SwiftUI clears the transition of the pages it pushes, on later
    /// updates too. A page that opened with the zoom keeps it, so that it
    /// zooms back into its artwork when popped.
    fileprivate func keepsTransition(of page: UIViewController) -> Bool {
        zoomedPages.object(forKey: page) != nil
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
            context.willBegin && abs(context.velocity.dy) <= abs(context.velocity.dx)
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
        guard let source = returningSource(for: zoom, in: container) else { return nil }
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
        view.layoutIfNeeded()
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

    // MARK: Hooks

    /// SwiftUI creates, configures and pushes the pages, and links do not
    /// report where they were tapped, so pushes, touches and transition
    /// changes are observed at the UIKit level.
    private func installIfNeeded() {
        guard !isInstalled else { return }
        isInstalled = true
        Self.exchange(
            UINavigationController.self,
            #selector(UINavigationController.pushViewController(_:animated:)),
            #selector(UINavigationController.aonsoku_pushViewController(_:animated:))
        )
        Self.exchange(
            UINavigationController.self,
            #selector(UINavigationController.setViewControllers(_:animated:)),
            #selector(UINavigationController.aonsoku_setViewControllers(_:animated:))
        )
        Self.exchange(UIWindow.self, #selector(UIWindow.sendEvent(_:)), #selector(UIWindow.aonsoku_sendEvent(_:)))
        Self.exchange(
            UIViewController.self,
            #selector(setter: UIViewController.preferredTransition),
            #selector(UIViewController.aonsoku_setPreferredTransition(_:))
        )
    }

    private static func exchange(_ type: AnyClass, _ original: Selector, _ replacement: Selector) {
        guard let originalMethod = class_getInstanceMethod(type, original),
              let replacementMethod = class_getInstanceMethod(type, replacement)
        else { return }
        if class_addMethod(
            type, original, method_getImplementation(replacementMethod), method_getTypeEncoding(replacementMethod)
        ) {
            class_replaceMethod(
                type, replacement, method_getImplementation(originalMethod), method_getTypeEncoding(originalMethod)
            )
        } else {
            method_exchangeImplementations(originalMethod, replacementMethod)
        }
    }
}

extension UINavigationController {
    /// Exchanged with `pushViewController(_:animated:)`, so calling it runs
    /// the original.
    @objc fileprivate dynamic func aonsoku_pushViewController(_ viewController: UIViewController, animated: Bool) {
        if #available(iOS 18.0, *) {
            DetailZoomTransitions.shared.willPush(viewController, onto: self, animated: animated)
        }
        aonsoku_pushViewController(viewController, animated: animated)
    }

    /// Exchanged with `setViewControllers(_:animated:)`. Only a stack that
    /// gains one page on top counts as a push.
    @objc fileprivate dynamic func aonsoku_setViewControllers(_ viewControllers: [UIViewController], animated: Bool) {
        if #available(iOS 18.0, *), let page = viewControllers.last,
           viewControllers.count == self.viewControllers.count + 1,
           zip(viewControllers, self.viewControllers).allSatisfy({ $0 === $1 }) {
            DetailZoomTransitions.shared.willPush(page, onto: self, animated: animated)
        }
        aonsoku_setViewControllers(viewControllers, animated: animated)
    }
}

extension UIViewController {
    /// Exchanged with the `preferredTransition` setter, so that a zoomed
    /// page keeps its zoom when SwiftUI clears the transition.
    @available(iOS 18.0, *)
    @objc fileprivate dynamic func aonsoku_setPreferredTransition(_ transition: UIViewController.Transition?) {
        if DetailZoomTransitions.shared.keepsTransition(of: self) { return }
        aonsoku_setPreferredTransition(transition)
    }
}

extension UIWindow {
    /// Exchanged with `sendEvent(_:)` to see where links are tapped.
    @objc fileprivate dynamic func aonsoku_sendEvent(_ event: UIEvent) {
        if #available(iOS 18.0, *), event.type == .touches, let touches = event.allTouches {
            for touch in touches where touch.phase == .began || touch.phase == .ended {
                DetailZoomTransitions.shared.noteTouch(at: touch.location(in: self), in: self)
            }
        }
        aonsoku_sendEvent(event)
    }
}
