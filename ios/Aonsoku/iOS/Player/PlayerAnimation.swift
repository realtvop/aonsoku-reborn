import QuartzCore
import UIKit

// UIKit running the shared player timings (`PlayerMotion`,
// `PlayerRevealTiming`): a frame callback for the surfaces the player moves
// itself, a progress clock for transitions with a completion that an
// interruption invalidates, and UIView animations for the rest.

/// Calls `action` once per frame while enabled: through `UIUpdateLink` from
/// iOS 18, on the view's own display while it is on screen, through a
/// `CADisplayLink` before.
@MainActor
final class PlayerFrameLink {
    private var modern: AnyObject?
    private var legacy: CADisplayLink?
    private let target: Target

    var isEnabled = false {
        didSet {
            guard isEnabled != oldValue else { return }
            if #available(iOS 18, *), let modern = modern as? UIUpdateLink { modern.isEnabled = isEnabled }
            legacy?.isPaused = !isEnabled
        }
    }

    init(view: UIView, action: @escaping @MainActor () -> Void) {
        target = Target(action: action)
        if #available(iOS 18, *) {
            let target = target
            let link = UIUpdateLink(view: view) { _, _ in target.tick() }
            link.requiresContinuousUpdates = true
            link.isEnabled = false
            modern = link
        } else {
            let link = CADisplayLink(target: target, selector: #selector(Target.tick))
            link.isPaused = true
            link.add(to: .main, forMode: .common)
            legacy = link
        }
    }

    func invalidate() {
        isEnabled = false
        legacy?.invalidate()
        legacy = nil
        modern = nil
    }

    private final class Target: NSObject {
        let action: @MainActor () -> Void
        init(action: @escaping @MainActor () -> Void) { self.action = action }
        @objc func tick() { MainActor.assumeIsolated { action() } }
    }
}

/// A transition's clock: progress from 0 to 1 along the presentation spring,
/// or linearly under Reduce Motion. Starting a new one invalidates the
/// completion of the one before.
@MainActor
final class PlayerTransitionClock {
    private(set) var revision = 0
    private var start: CFTimeInterval = 0
    private var spring: PlayerSpring?
    private var linearDuration: Double = 0
    private var settle: Double = 0
    private var completion: (() -> Void)?

    var isRunning: Bool { completion != nil || (spring != nil || linearDuration > 0) && elapsed < settle }

    private var elapsed: Double { CACurrentMediaTime() - start }

    /// Starts over; returns the new revision.
    @discardableResult
    func begin(spring: PlayerSpring, reduceMotion: Bool, completion: @escaping () -> Void) -> Int {
        revision += 1
        start = CACurrentMediaTime()
        if reduceMotion {
            self.spring = nil
            linearDuration = PlayerMotion.reducedDuration
            settle = linearDuration
        } else {
            self.spring = spring
            linearDuration = 0
            settle = spring.settlingTime()
        }
        self.completion = completion
        return revision
    }

    /// The progress now. Past the end it calls the completion, once.
    func progress() -> CGFloat {
        let time = elapsed
        if time >= settle {
            if let completion {
                self.completion = nil
                completion()
            }
            return 1
        }
        if let spring { return CGFloat(spring.progress(at: time)) }
        return linearDuration > 0 ? CGFloat(time / linearDuration) : 1
    }

    /// Drops the running transition without its completion.
    func cancel() {
        revision += 1
        completion = nil
        settle = 0
    }
}

extension CALayer {
    /// Updates `keyPath` to `toValue`, copying the active UIKit view animation
    /// from `hostLayer` when called inside an animated transition (e.g. rotation),
    /// or committing without implicit Core Animation actions otherwise.
    func animateMatchingView(_ hostLayer: CALayer, keyPath: String, to toValue: Any?, fallbackFrom: Any? = nil) {
        guard UIView.inheritedAnimationDuration > 0 else {
            CATransaction.begin()
            CATransaction.setDisableActions(true)
            setValue(toValue, forKeyPath: keyPath)
            CATransaction.commit()
            return
        }
        let template = hostLayer.animation(forKey: "bounds.size")
            ?? hostLayer.animation(forKey: "position")
            ?? hostLayer.animation(forKey: "bounds")
        let fromValue = (presentation() ?? self).value(forKeyPath: keyPath) ?? fallbackFrom
        let animation: CABasicAnimation
        if let spring = template as? CASpringAnimation {
            let copy = CASpringAnimation(keyPath: keyPath)
            copy.mass = spring.mass
            copy.stiffness = spring.stiffness
            copy.damping = spring.damping
            copy.initialVelocity = spring.initialVelocity
            copy.duration = spring.duration
            copy.timingFunction = spring.timingFunction
            animation = copy
        } else {
            let copy = CABasicAnimation(keyPath: keyPath)
            copy.duration = template?.duration ?? UIView.inheritedAnimationDuration
            copy.timingFunction = template?.timingFunction ?? CAMediaTimingFunction(name: .easeInEaseOut)
            animation = copy
        }
        if let template {
            animation.beginTime = template.beginTime
            animation.speed = template.speed
            animation.fillMode = template.fillMode
        }
        animation.fromValue = fromValue
        animation.toValue = toValue
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        setValue(toValue, forKeyPath: keyPath)
        CATransaction.commit()
        add(animation, forKey: keyPath)
    }
}

func playerMix(_ from: CGFloat, _ to: CGFloat, _ progress: CGFloat) -> CGFloat {
    from + (to - from) * progress
}

func playerMix(_ from: CGRect, _ to: CGRect, _ progress: CGFloat) -> CGRect {
    CGRect(
        x: playerMix(from.minX, to.minX, progress),
        y: playerMix(from.minY, to.minY, progress),
        width: playerMix(from.width, to.width, progress),
        height: playerMix(from.height, to.height, progress)
    )
}

extension UIView {
    /// A spring as SwiftUI's `.spring(duration:bounce:)`.
    static func animate(
        _ spring: PlayerSpring,
        delay: Double = 0,
        options: UIView.AnimationOptions = [.beginFromCurrentState, .allowUserInteraction],
        animations: @escaping () -> Void,
        completion: ((Bool) -> Void)? = nil
    ) {
        if #available(iOS 17, *) {
            UIView.animate(
                springDuration: spring.duration, bounce: spring.bounce, initialSpringVelocity: 0,
                delay: delay, options: options, animations: animations, completion: completion
            )
        } else {
            let animator = UIViewPropertyAnimator(
                duration: spring.settlingTime(),
                timingParameters: UISpringTimingParameters(
                    mass: spring.mass, stiffness: spring.stiffness, damping: spring.damping,
                    initialVelocity: .zero
                )
            )
            animator.isUserInteractionEnabled = options.contains(.allowUserInteraction)
            animator.addAnimations(animations)
            if let completion {
                animator.addCompletion { position in completion(position == .end) }
            }
            animator.startAnimation(afterDelay: delay)
        }
    }

    /// Runs `animations` with a page reveal's timing.
    static func animate(
        _ timing: PlayerRevealTiming,
        animations: @escaping () -> Void,
        completion: ((Bool) -> Void)? = nil
    ) {
        let options: UIView.AnimationOptions = [.beginFromCurrentState, .allowUserInteraction]
        switch timing {
        case let .spring(spring, delay):
            animate(spring, delay: delay, options: options, animations: animations, completion: completion)
        case let .easeOut(duration):
            UIView.animate(
                withDuration: duration, delay: 0, options: options.union(.curveEaseOut),
                animations: animations, completion: completion
            )
        case let .easeInOut(duration, delay):
            UIView.animate(
                withDuration: duration, delay: delay, options: options.union(.curveEaseInOut),
                animations: animations, completion: completion
            )
        case let .linear(duration):
            UIView.animate(
                withDuration: duration, delay: 0, options: options.union(.curveLinear),
                animations: animations, completion: completion
            )
        }
    }

    /// The presentation spring, or a short linear fade under Reduce Motion.
    static func animatePlayer(
        _ spring: PlayerSpring = PlayerMotion.presentation,
        animations: @escaping () -> Void,
        completion: ((Bool) -> Void)? = nil
    ) {
        if UIAccessibility.isReduceMotionEnabled {
            UIView.animate(
                withDuration: PlayerMotion.reducedDuration, delay: 0,
                options: [.beginFromCurrentState, .allowUserInteraction, .curveLinear],
                animations: animations, completion: completion
            )
        } else {
            animate(spring, animations: animations, completion: completion)
        }
    }
}

/// How a player page's content comes and goes: it floats up after a short
/// pause while fading in, and fades out downward; page metadata crossfades.
/// Hidden content keeps its state but gives up touches and accessibility at
/// once.
@MainActor
enum PlayerContentReveal {
    static func apply(
        to view: UIView,
        visible: Bool,
        isMetadata: Bool = false,
        rise: CGFloat = PlayerRevealTiming.panelRise,
        slide: CGFloat = 0,
        entranceDelay: Double = PlayerRevealTiming.entranceDelay,
        animated: Bool
    ) {
        let reduceMotion = UIAccessibility.isReduceMotionEnabled
        view.isUserInteractionEnabled = visible
        view.accessibilityElementsHidden = !visible
        let offset = PlayerRevealTiming.offset(
            progress: visible ? 1 : 0, rise: rise, slide: slide, reduceMotion: reduceMotion
        )
        let transform = CGAffineTransform(translationX: offset.x, y: offset.y)
        let alpha: CGFloat = visible ? 1 : 0
        guard view.transform != transform || view.alpha != alpha else { return }
        guard animated else {
            view.layer.removeAllAnimations()
            view.transform = transform
            view.alpha = alpha
            return
        }
        let timing = PlayerRevealTiming.timing(
            isVisible: visible, isMetadata: isMetadata, entranceDelay: entranceDelay, reduceMotion: reduceMotion
        )
        UIView.animate(timing) {
            view.transform = transform
            view.alpha = alpha
        }
    }
}
