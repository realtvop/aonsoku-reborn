import CoreGraphics
import Foundation

// The player's timings and springs, without UIKit or AppKit, so that the
// iOS and Mac players move alike. Springs follow SwiftUI's
// `spring(duration:bounce:)`: mass 1, stiffness (2π / duration)² and
// damping 4π(1 − bounce) / duration.

/// A spring by its perceptual duration and bounce, as SwiftUI and Core
/// Animation (`CASpringAnimation(perceptualDuration:bounce:)`) define them.
nonisolated struct PlayerSpring: Equatable, Sendable {
    var duration: Double
    var bounce: Double = 0

    var mass: Double { 1 }
    var stiffness: Double { pow(2 * .pi / duration, 2) }
    var damping: Double {
        bounce >= 0 ? 4 * .pi * (1 - bounce) / duration : 4 * .pi / (duration * (1 + bounce))
    }

    /// How far a move from 0 to 1 that starts at rest has gone after `time`.
    func progress(at time: Double) -> Double {
        guard time > 0 else { return 0 }
        let (offset, _) = Self.step(offset: -1, velocity: 0, time: time, spring: self)
        return 1 + offset
    }

    /// When a move that starts at rest is within `epsilon` of its end.
    func settlingTime(epsilon: Double = 0.001) -> Double {
        var time = 0.0
        while time < 10 {
            time += 1.0 / 120
            if abs(1 - progress(at: time)) < epsilon { return time }
        }
        return time
    }

    /// The displacement and velocity, `time` later, of a spring released
    /// `offset` away from its target at `velocity`.
    static func step(offset: Double, velocity: Double, time: Double, spring: PlayerSpring) -> (Double, Double) {
        let mass = spring.mass
        let stiffness = spring.stiffness
        let damping = spring.damping
        let discriminant = 4 * mass * stiffness - damping * damping
        if discriminant > 1e-9 {
            // Underdamped.
            let omega = discriminant.squareRoot() / (2 * mass)
            let alpha = -damping / (2 * mass)
            let b = (velocity - alpha * offset) / omega
            let decay = exp(alpha * time)
            let cosine = cos(omega * time)
            let sine = sin(omega * time)
            let value = decay * (offset * cosine + b * sine)
            let slope = decay * ((alpha * offset + omega * b) * cosine + (alpha * b - omega * offset) * sine)
            return (value, slope)
        }
        if discriminant < -1e-9 {
            // Overdamped.
            let root = (-discriminant).squareRoot() / (2 * mass)
            let alpha = -damping / (2 * mass)
            let r1 = alpha + root
            let r2 = alpha - root
            let c2 = (velocity - r1 * offset) / (r2 - r1)
            let c1 = offset - c2
            let value = c1 * exp(r1 * time) + c2 * exp(r2 * time)
            let slope = c1 * r1 * exp(r1 * time) + c2 * r2 * exp(r2 * time)
            return (value, slope)
        }
        // Critically damped.
        let rate = -damping / (2 * mass)
        let b = velocity - rate * offset
        let decay = exp(rate * time)
        let value = (offset + b * time) * decay
        let slope = (b + rate * (offset + b * time)) * decay
        return (value, slope)
    }
}

/// Several numbers moved together by one spring toward a target that may
/// change at any time. A new target keeps the current velocity, as SwiftUI's
/// springs do when an animation is interrupted. Step it every frame.
nonisolated struct PlayerSpringValue: Equatable, Sendable {
    private(set) var value: [Double]
    private(set) var target: [Double]
    private var velocity: [Double]
    var spring: PlayerSpring
    /// How close to the target, and how slow, counts as arrived: points for
    /// frames, less for fractions.
    var epsilon: Double

    init(_ value: [Double], spring: PlayerSpring, epsilon: Double = 0.01) {
        self.value = value
        target = value
        velocity = Array(repeating: 0, count: value.count)
        self.spring = spring
        self.epsilon = epsilon
    }

    var isSettled: Bool {
        for index in value.indices
        where abs(value[index] - target[index]) > epsilon || abs(velocity[index]) > epsilon {
            return false
        }
        return true
    }

    mutating func retarget(_ newTarget: [Double], spring newSpring: PlayerSpring? = nil) {
        if let newSpring { spring = newSpring }
        if newTarget.count != value.count {
            snap(to: newTarget)
            return
        }
        target = newTarget
    }

    mutating func snap(to newValue: [Double]) {
        value = newValue
        target = newValue
        velocity = Array(repeating: 0, count: newValue.count)
    }

    /// Moves `dt` seconds on; returns whether anything moved.
    @discardableResult
    mutating func advance(_ dt: Double) -> Bool {
        guard dt > 0, !isSettled else {
            if isSettled, value != target {
                value = target
                velocity = Array(repeating: 0, count: value.count)
                return true
            }
            return false
        }
        for index in value.indices {
            let (offset, speed) = PlayerSpring.step(
                offset: value[index] - target[index], velocity: velocity[index], time: dt, spring: spring
            )
            value[index] = target[index] + offset
            velocity[index] = speed
        }
        if isSettled {
            value = target
            velocity = Array(repeating: 0, count: value.count)
        }
        return true
    }
}

/// The player's springs and durations.
nonisolated enum PlayerMotion {
    /// Opening and closing the full player, and the cover moving between
    /// its places.
    static let presentation = PlayerSpring(duration: 0.32)
    /// The wide layout's playback column sliding between centered and split.
    static let wideSlide = PlayerSpring(duration: 0.38)
    /// The full player's cover shrinking while paused.
    static let pausedCover = PlayerSpring(duration: 0.45)
    static let pausedCoverScale: CGFloat = 0.8
    /// The background following a new cover's colors (SwiftUI's `.smooth`).
    static let palette = PlayerSpring(duration: 0.6)
    /// What Reduce Motion uses instead of movement: a short linear fade.
    static let reducedDuration: Double = 0.15
    /// A pressed button dims and shrinks.
    static let press = PlayerSpring(duration: 0.25)
    /// Selection and mode buttons changing their look.
    static let toggleDuration: Double = 0.2

    /// The full player's content as it opens on a Mac: it rises 44 points,
    /// grows from 96% and fades in over the last 85% of the opening.
    /// `progress` is the opening spring's, 0 closed and 1 open.
    struct ExpandedContent: Equatable {
        var opacity: Double
        var offsetY: CGFloat
        var scale: CGFloat

        init(progress: Double, reduceMotion: Bool) {
            let clamped = min(max(progress, 0), 1)
            opacity = reduceMotion ? clamped : min(max((clamped - 0.15) / 0.85, 0), 1)
            offsetY = reduceMotion ? 0 : CGFloat(1 - clamped) * 44
            scale = reduceMotion ? 1 : 0.96 + 0.04 * CGFloat(clamped)
        }
    }

    /// The floating bar as the full player opens over it: it shrinks to 96%,
    /// sinks 8 points and fades out.
    struct RecedingBar: Equatable {
        var opacity: Double
        var offsetY: CGFloat
        var scale: CGFloat

        init(progress: Double, reduceMotion: Bool) {
            let clamped = min(max(progress, 0), 1)
            opacity = 1 - clamped
            offsetY = reduceMotion ? 0 : CGFloat(clamped) * 8
            scale = reduceMotion ? 1 : 1 - 0.04 * CGFloat(clamped)
        }
    }
}

/// How the full player's pages come and go. Content waits for the outgoing
/// page, then floats up while fading in; outgoing content fades downward.
/// Metadata crossfades in place between lyrics and queue, and moves only
/// when the cover page comes back.
nonisolated enum PlayerRevealTiming: Equatable, Sendable {
    case spring(PlayerSpring, delay: Double)
    case easeOut(duration: Double)
    case easeInOut(duration: Double, delay: Double)
    case linear(duration: Double)

    /// Before incoming content starts.
    static let entranceDelay: Double = 0.14
    /// Before the compact metadata comes in when a panel opens from the cover.
    static let metadataEntranceDelay: Double = 0.16
    static let entrance = PlayerSpring(duration: 0.38)
    static let exitDuration: Double = 0.18
    static let metadataDuration: Double = 0.22
    /// Lyrics, queue rows and section headers rise this far.
    static let panelRise: CGFloat = 24
    /// The compact metadata goes down this far toward the cover page, and
    /// the cover page's title comes up from this far.
    static let coverMetadataRise: CGFloat = 64
    /// The wide layout's side panel slides in this far from its side.
    static let wideSlide: CGFloat = 16
    /// The cover page's title shrinks to this as it leaves for the header.
    static let coverExitScale: CGFloat = 0.85
    /// The compact metadata row is the title row at 17/20 of its size.
    static let compactTitleScale: CGFloat = 17.0 / 20.0

    static func timing(
        isVisible: Bool,
        isMetadata: Bool = false,
        entranceDelay: Double = entranceDelay,
        reduceMotion: Bool
    ) -> PlayerRevealTiming {
        if reduceMotion { return .linear(duration: PlayerMotion.reducedDuration) }
        if isMetadata {
            return .easeInOut(duration: metadataDuration, delay: isVisible ? entranceDelay : 0)
        }
        return isVisible ? .spring(entrance, delay: entranceDelay) : .easeOut(duration: exitDuration)
    }

    /// The offset of content at `progress` (0 hidden, 1 shown).
    static func offset(progress: Double, rise: CGFloat, slide: CGFloat, reduceMotion: Bool) -> CGPoint {
        guard !reduceMotion else { return .zero }
        let remaining = CGFloat(1 - progress)
        return CGPoint(x: remaining * slide, y: remaining * rise)
    }
}
