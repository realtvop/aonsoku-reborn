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

extension View {
    /// Marks the artwork a link to `key` zooms out of. The page grows from
    /// this artwork with its own cover lined up on it, as the mini player
    /// grows into Now Playing. Earlier systems than iOS 18 push as before.
    func detailZoomSource(_ key: DetailZoomKey, cornerRadius: CGFloat) -> some View {
        background {
            if DetailZoom.isSupported {
                DetailZoomAnchor(role: .source, key: key, cornerRadius: cornerRadius)
            }
        }
    }

    /// Marks the cover that the zoom into `key`'s page lands on.
    func detailZoomDestination(_ key: DetailZoomKey, cornerRadius: CGFloat) -> some View {
        background {
            if DetailZoom.isSupported {
                DetailZoomAnchor(role: .destination, key: key, cornerRadius: cornerRadius)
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

/// A transparent view behind an artwork. UIKit's zoom transition takes the
/// artwork's frame and corner shape from it.
private final class DetailZoomAnchorView: UIView {
    enum Role {
        case source
        case destination
    }

    var role = Role.source
    var key: DetailZoomKey?

    override init(frame: CGRect) {
        super.init(frame: frame)
        isUserInteractionEnabled = false
        accessibilityElementsHidden = true
        layer.cornerCurve = .continuous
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

    func makeUIView(context: Context) -> DetailZoomAnchorView {
        let view = DetailZoomAnchorView()
        if #available(iOS 18.0, *) {
            DetailZoomTransitions.shared.register(view)
        }
        return view
    }

    func updateUIView(_ view: DetailZoomAnchorView, context: Context) {
        view.role = role
        view.key = key
        view.layer.cornerRadius = cornerRadius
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

    /// A zoom from one artwork into one page.
    private final class Zoom {
        let key: DetailZoomKey
        weak var source: DetailZoomAnchorView?

        init(key: DetailZoomKey, source: DetailZoomAnchorView) {
            self.key = key
            self.source = source
        }
    }

    private let anchors = NSHashTable<DetailZoomAnchorView>.weakObjects()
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
    fileprivate func willPush(_ page: UIViewController, onto navigationController: UINavigationController) {
        guard let pending = pendingPush else { return }
        pendingPush = nil
        guard CACurrentMediaTime() - pending.time < 1,
              let sourceController = navigationController.topViewController, sourceController !== page,
              let container = sourceController.viewIfLoaded,
              let source = tappedSource(for: pending.key, in: container)
        else { return }
        page.preferredTransition = transition(Zoom(key: pending.key, source: source))
    }

    private func transition(_ zoom: Zoom) -> UIViewController.Transition {
        let options = UIViewController.Transition.ZoomOptions()
        options.alignmentRectProvider = { context in
            self.coverFrame(for: zoom.key, in: context.zoomedViewController)
        }
        return .zoom(options: options) { context in
            self.sourceView(for: zoom, in: context)
        }
    }

    private func sourceView(
        for zoom: Zoom, in context: UIViewController.Transition.ZoomSourceViewProviderContext
    ) -> UIView? {
        guard let source = zoom.source, let container = context.sourceViewController.viewIfLoaded,
              source.isDescendant(of: container)
        else { return nil }
        return source
    }

    /// The page's cover in the page's own coordinates, which UIKit lines up
    /// with the artwork. Without it, the whole page grows from the artwork.
    private func coverFrame(for key: DetailZoomKey, in page: UIViewController) -> CGRect? {
        guard let view = page.viewIfLoaded else { return nil }
        view.layoutIfNeeded()
        guard let cover = anchors(.destination, for: key, in: view).first else { return nil }
        let frame = cover.convert(cover.bounds, to: view)
        let visible = frame.intersection(view.bounds)
        guard frame.width > 1, frame.height > 1, !visible.isNull,
              visible.width * visible.height >= frame.width * frame.height / 2
        else { return nil }
        return frame
    }

    /// The artwork the user tapped. Several links on a page can open the
    /// same album, so the touch decides between them.
    private func tappedSource(for key: DetailZoomKey, in container: UIView) -> DetailZoomAnchorView? {
        let visible = anchors(.source, for: key, in: container).compactMap { anchor in
            Self.visibleFrame(of: anchor).map { (anchor: anchor, frame: $0) }
        }
        if let touch = lastTouch, CACurrentMediaTime() - touch.time < 1.5 {
            let touched = visible.filter { $0.anchor.window === lastTouchWindow }
            if let hit = touched.first(where: { $0.frame.insetBy(dx: -4, dy: -4).contains(touch.point) }) {
                return hit.anchor
            }
            // A card links from beside its artwork too.
            let nearest = touched.min { first, second in
                Self.distance(from: touch.point, to: first.frame) < Self.distance(from: touch.point, to: second.frame)
            }
            if let nearest { return nearest.anchor }
        }
        // Without a touch (from a keyboard, say), only a single artwork is unambiguous.
        return visible.count == 1 ? visible[0].anchor : nil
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

    private static func distance(from point: CGPoint, to rect: CGRect) -> CGFloat {
        let dx = max(rect.minX - point.x, 0, point.x - rect.maxX)
        let dy = max(rect.minY - point.y, 0, point.y - rect.maxY)
        return hypot(dx, dy)
    }

    // MARK: Hooks

    /// SwiftUI creates and pushes the pages, and links do not report where
    /// they were tapped, so pushes and touches are observed at the UIKit level.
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
        if #available(iOS 18.0, *), animated {
            DetailZoomTransitions.shared.willPush(viewController, onto: self)
        }
        aonsoku_pushViewController(viewController, animated: animated)
    }

    /// Exchanged with `setViewControllers(_:animated:)`. Only a stack that
    /// gains one page on top counts as a push.
    @objc fileprivate dynamic func aonsoku_setViewControllers(_ viewControllers: [UIViewController], animated: Bool) {
        if #available(iOS 18.0, *), animated, let page = viewControllers.last,
           viewControllers.count == self.viewControllers.count + 1,
           zip(viewControllers, self.viewControllers).allSatisfy({ $0 === $1 }) {
            DetailZoomTransitions.shared.willPush(page, onto: self)
        }
        aonsoku_setViewControllers(viewControllers, animated: animated)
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
