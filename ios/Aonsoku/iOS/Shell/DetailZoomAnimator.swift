import UIKit

/// Opens an album or playlist page out of the artwork that was tapped, and
/// closes it back into it for the Back button and the router. (UIKit's zoom
/// carries the swipe back.) One spring without bounce moves everything, so
/// the page's cover goes straight from the artwork's size to its own and
/// never grows past it, which UIKit's zoom does on the way in.
///
/// The page moves inside `stage`, which has the transform, inside `clip`,
/// which has the card's bounds: a layout during the transition that puts the
/// page back at its place in the stack changes nothing on screen.
@available(iOS 18.0, *)
final class DetailZoomAnimator: NSObject, UIViewControllerAnimatedTransitioning {
    /// Where the page meets the artwork. Either is nil when it is out of
    /// sight.
    struct Geometry {
        /// The artwork's place in the list, in the container's coordinates.
        var artwork: CGRect?
        /// The page's own cover, in the page's coordinates.
        var cover: CGRect?
    }

    private static let spring = PlayerSpring(duration: 0.36)
    private static let springDuration = spring.settlingTime(epsilon: 0.002)

    private let isOpening: Bool
    private let measure: (UIViewControllerContextTransitioning) -> Geometry
    private let completion: (Bool) -> Void
    /// How long a closing page keeps following an artwork that moves.
    private static let followingTime: CFTimeInterval = 0.2
    /// Runs while the page follows the artwork it closes into.
    private var artworkLink: PlayerFrameLink?
    /// Counts the animations: only the last one ends the transition.
    private var animationID = 0
    /// Ends the transition under way.
    private var finish: (() -> Void)?

    /// `measure` runs once both pages are in the container and laid out, and
    /// again in the first frames of a close (`followArtwork`);
    /// `completion` runs, with whether the page opened or closed, before
    /// the container's views go.
    init(
        isOpening: Bool,
        measure: @escaping (UIViewControllerContextTransitioning) -> Geometry,
        completion: @escaping (Bool) -> Void
    ) {
        self.isOpening = isOpening
        self.measure = measure
        self.completion = completion
    }

    func transitionDuration(using transitionContext: (any UIViewControllerContextTransitioning)?) -> TimeInterval {
        UIAccessibility.isReduceMotionEnabled ? PlayerMotion.reducedDuration : Self.springDuration
    }

    func animateTransition(using context: any UIViewControllerContextTransitioning) {
        guard let from = context.view(forKey: .from), let to = context.view(forKey: .to),
              let toController = context.viewController(forKey: .to)
        else {
            completion(false)
            context.completeTransition(false)
            return
        }
        let container = context.containerView
        let page = isOpening ? to : from
        let bounds = context.finalFrame(for: toController)
        to.frame = bounds
        if isOpening {
            container.addSubview(to)
        } else {
            container.insertSubview(to, belowSubview: from)
        }
        to.layoutIfNeeded()
        let geometry = measure(context)

        let clip = UIView(frame: bounds)
        clip.clipsToBounds = true
        clip.layer.cornerCurve = .continuous
        let stage = UIView(frame: clip.bounds)
        container.insertSubview(clip, aboveSubview: page)
        clip.addSubview(stage)
        stage.addSubview(page)
        page.frame = stage.bounds

        let open = Placement(card: bounds, scale: 1, page: bounds, cornerRadius: 0, alpha: 1)
        let closed = closedPlacement(geometry, bounds: bounds)
        (isOpening ? closed : open).apply(clip: clip, stage: stage)
        finish = { [self] in
            finish = nil
            artworkLink?.invalidate()
            artworkLink = nil
            let finished = !context.transitionWasCancelled
            completion(finished)
            if isOpening == finished {
                // The page stays: it takes its place in the stack again.
                container.insertSubview(page, aboveSubview: clip)
                page.frame = bounds
            }
            clip.removeFromSuperview()
            context.completeTransition(finished)
        }
        let animate = { [self] (placement: Placement) in
            animationID += 1
            let id = animationID
            UIView.animatePlayer(Self.spring) {
                placement.apply(clip: clip, stage: stage)
            } completion: { _ in
                if id == self.animationID { self.finish?() }
            }
        }
        animate(isOpening ? open : closed)
        if !isOpening, !UIAccessibility.isReduceMotionEnabled {
            followArtwork(from: closed, in: container) { [self] in
                closedPlacement(measure(context), bounds: bounds)
            } move: { animate($0) }
        }
    }

    /// Ends the transition where it is, for a page opened meanwhile.
    func finishNow() {
        finish?()
    }

    /// Sends a closing page after artwork that moves once the pop is under
    /// way. With the iPad's top bar, a pop to a tab's root moves the stack
    /// to that tab's container in the turn that starts the pop, and the list
    /// gets its final safe area only in the layout after it: the artwork
    /// measured at the start can be off by the height of a bar.
    private func followArtwork(
        from placement: Placement, in container: UIView,
        measure: @escaping () -> Placement, move: @escaping (Placement) -> Void
    ) {
        var target = placement
        let start = CACurrentMediaTime()
        let link = PlayerFrameLink(view: container) { [weak self] in
            guard CACurrentMediaTime() - start < Self.followingTime else {
                self?.artworkLink?.isEnabled = false
                return
            }
            let latest = measure()
            guard latest.isApart(from: target) else { return }
            target = latest
            move(latest)
        }
        artworkLink = link
        link.isEnabled = true
    }

    /// The page at the artwork: its cover exactly on it and nothing else of
    /// the page showing.
    private func closedPlacement(_ geometry: Geometry, bounds: CGRect) -> Placement {
        if UIAccessibility.isReduceMotionEnabled {
            return Placement(card: bounds, scale: 1, page: bounds, cornerRadius: 0, alpha: 0)
        }
        guard let artwork = geometry.artwork, artwork.width > 1, artwork.height > 1 else {
            // The artwork is gone or scrolled away: the page fades in place.
            let scale = 0.92
            let page = bounds.insetBy(dx: bounds.width * (1 - scale) / 2, dy: bounds.height * (1 - scale) / 2)
            return Placement(card: page, scale: scale, page: page, cornerRadius: 24, alpha: 0)
        }
        let radius = Layout.artworkRadius(side: min(artwork.width, artwork.height))
        guard let cover = geometry.cover, cover.width > 1 else {
            // The page's cover is scrolled away: the whole page shrinks
            // into the artwork and fades out over it.
            let scale = artwork.width / bounds.width
            let page = CGRect(
                x: artwork.minX, y: artwork.minY, width: artwork.width, height: bounds.height * scale
            )
            return Placement(card: artwork, scale: scale, page: page, cornerRadius: radius, alpha: 0)
        }
        let scale = artwork.width / cover.width
        let page = CGRect(
            x: artwork.minX - cover.minX * scale, y: artwork.minY - cover.minY * scale,
            width: bounds.width * scale, height: bounds.height * scale
        )
        return Placement(card: artwork, scale: scale, page: page, cornerRadius: radius, alpha: 1)
    }

    /// The card and the page in it, both in the container's coordinates.
    /// Every value moves linearly with the spring's progress, so the page's
    /// cover stays on its line from the artwork to its place.
    private struct Placement {
        var card: CGRect
        var scale: CGFloat
        var page: CGRect
        var cornerRadius: CGFloat
        var alpha: CGFloat

        /// Whether the two differ by enough to see.
        func isApart(from other: Placement) -> Bool {
            func differ(_ a: CGRect, _ b: CGRect) -> Bool {
                abs(a.minX - b.minX) > 0.5 || abs(a.minY - b.minY) > 0.5
                    || abs(a.width - b.width) > 0.5 || abs(a.height - b.height) > 0.5
            }
            return differ(card, other.card) || differ(page, other.page) || alpha != other.alpha
        }

        func apply(clip: UIView, stage: UIView) {
            clip.frame = card
            clip.layer.cornerRadius = cornerRadius
            clip.alpha = alpha
            stage.center = CGPoint(x: page.midX - card.minX, y: page.midY - card.minY)
            stage.transform = CGAffineTransform(scaleX: scale, y: scale)
        }
    }
}
