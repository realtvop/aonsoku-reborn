import AonsokuKit
import CoreGraphics
import Foundation

// What the sliders show and send, without UIKit or AppKit.

/// A seek the player has been asked for but has not settled at yet. Until
/// playback runs from the seek's position the sliders show that position;
/// for a second after, they ignore reports that disagree with it, as stale
/// ones from before the seek can still arrive. A seek is given up after 5
/// seconds or when the song changes.
nonisolated struct PendingSeek: Equatable, Sendable {
    static let hold: TimeInterval = 5
    static let settle: TimeInterval = 1
    static let tolerance: TimeInterval = 1

    var position: TimeInterval
    var songID: String?
    var at: Date
    /// The first report of playback at the seek's position.
    var settled: PlaybackClock?
    var settledAt: Date?

    init(position: TimeInterval, songID: String?, at: Date = .now) {
        self.position = position
        self.songID = songID
        self.at = at
    }

    /// Takes a clock report; false once the seek is over and the clock can be
    /// shown as it is.
    mutating func follow(
        _ clock: PlaybackClock,
        isPlaying: Bool,
        songID: String?,
        now: Date = .now
    ) -> Bool {
        guard songID == self.songID else { return false }
        if let settledAt { return now.timeIntervalSince(settledAt) < Self.settle }
        guard now.timeIntervalSince(at) < Self.hold else { return false }
        // While playback is wanted, a stopped clock is the seek still on its
        // way, even when it already reports the new position.
        guard abs(clock.position() - position) < Self.tolerance,
              clock.rate != 0 || !isPlaying else { return true }
        settled = clock
        settledAt = now
        return true
    }

    /// The position to show for the clock's report.
    func shown(for clock: PlaybackClock) -> TimeInterval {
        guard let settled else { return position }
        let expected = settled.position()
        let reported = clock.position()
        return abs(reported - expected) < Self.tolerance ? reported : expected
    }
}

nonisolated enum PlaybackDisplay {
    /// The position a scrubber shows: where it is dragged, a seek on its way,
    /// or the clock's.
    static func position(
        clock: PlaybackClock,
        dragProgress: Double?,
        pending: PendingSeek?
    ) -> TimeInterval {
        if let dragProgress {
            return dragProgress * clock.duration
        }
        if let pending {
            return pending.shown(for: clock)
        }
        return clock.position()
    }

    static func progress(position: TimeInterval, duration: TimeInterval) -> Double {
        duration > 0 ? min(max(position / duration, 0), 1) : 0
    }

    /// Elapsed and remaining time, as both scrubbers label them.
    static func times(position: TimeInterval, duration: TimeInterval) -> (elapsed: TimeInterval, remaining: TimeInterval) {
        (max(position, 0), max(duration - position, 0))
    }

    /// The step of the accessibility increment and decrement actions.
    static let accessibilityStep: TimeInterval = 10
}

/// How the volume slider talks to the player: a drag sends a value only
/// when it moved a whole percent, then the exact value 100ms after it stops;
/// the chosen value stays for 1.5 seconds more, through a remote device's
/// delayed echo.
nonisolated enum VolumeSendPolicy {
    static let threshold: Double = 0.01
    static let trailingDelay: TimeInterval = 0.1
    static let echoHold: TimeInterval = 1.5
    static let accessibilityStep: Double = 0.1

    static func shouldSend(_ value: Double, lastSent: Double?, current: Double) -> Bool {
        abs(value - (lastSent ?? current)) >= threshold
    }
}

/// The web player's buffering sign: once this device has waited 800ms while
/// meant to play, bands 6 points across at 45° move over the part of the
/// progress track still to play, and stand still under Reduce Motion.
nonisolated enum BufferingStripeModel {
    static let delay: TimeInterval = 0.8
    /// One light and one dark band, measured along the track.
    static let period: CGFloat = 12 * CGFloat(2).squareRoot()
    /// The time one period takes to pass.
    static let cycle: TimeInterval = 0.6
    static let lightAlpha: CGFloat = 0.26
    static let darkAlpha: CGFloat = 0.3

    /// Whether the player waits for audio on this device.
    @MainActor
    static func isBuffering(_ player: PlayerStore) -> Bool {
        player.remoteNowPlaying == nil && player.isPlaying && player.isBuffering
    }

    /// The bands over a track `size` large, moved `phase` along: the light
    /// bands and the dark ones, each a list of four-point polygons leaning
    /// forward like "/".
    static func bands(size: CGSize, phase: CGFloat) -> (light: [[CGPoint]], dark: [[CGPoint]]) {
        let half = period / 2
        var light: [[CGPoint]] = []
        var dark: [[CGPoint]] = []
        var x = phase - period - size.height
        while x < size.width {
            light.append(band(at: x, width: half, height: size.height))
            dark.append(band(at: x + half, width: half, height: size.height))
            x += period
        }
        return (light, dark)
    }

    /// The phase `elapsed` seconds in.
    static func phase(elapsed: TimeInterval) -> CGFloat {
        CGFloat(elapsed.truncatingRemainder(dividingBy: cycle) / cycle) * period
    }

    private static func band(at x: CGFloat, width: CGFloat, height: CGFloat) -> [CGPoint] {
        [
            CGPoint(x: x, y: height),
            CGPoint(x: x + width, y: height),
            CGPoint(x: x + width + height, y: 0),
            CGPoint(x: x + height, y: 0),
        ]
    }
}
