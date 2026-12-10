import AonsokuKit
import CoreGraphics
import QuartzCore

// Synced lyrics following the song, without UIKit or AppKit.
// `LyricsMotionEngine` (Features/Player/LyricsMotion.swift) decides where
// every line is and how it looks; the follower feeds it measurements and the
// playback clock once per frame and moves the scroll view it asks for. The
// platform view draws the lines and runs a display link while `isRunning`.

/// The scroll view the lyrics follow, in points from the content's top.
@MainActor
protocol LyricsScrollSurface: AnyObject {
    var lyricsOffset: CGFloat { get }
    var lyricsMaximumOffset: CGFloat { get }
    func scrollLyrics(to offset: CGFloat)
}

@MainActor
final class LyricsFollower {
    /// How long scrolling by hand holds the following back, as on the web.
    static let browseWindow: TimeInterval = 5
    /// How long blur stays off after a scroll ends, as on the web.
    static let blurResume: TimeInterval = 0.5

    let engine: LyricsMotionEngine
    weak var scroll: LyricsScrollSurface?
    /// After the engine changed: `layoutChanged` asks to read every line
    /// again (places, heights, appearance), else the lines in `moved`
    /// changed offset or scale. Read `offsetCorrection` and the dots too.
    var onUpdate: ((_ layoutChanged: Bool, _ moved: [Int]) -> Void)?

    /// Following the song: the view runs its display link and calls `tick()`.
    private(set) var isRunning = false
    /// Lines stay hidden until their first layout.
    private(set) var isReady = false
    /// Where the content is drawn against the scroll offset, while the
    /// scroll view's range lags a layout pass behind the engine's.
    private(set) var offsetCorrection: CGFloat = 0

    private let position: () -> TimeInterval
    private let samplePosition: () -> TimeInterval
    private var lastTick: CFTimeInterval = 0
    private var lastTime: TimeInterval?
    private var seekRequested = false
    private var pendingOffset: Double?
    private var isInteracting = false
    private var lastManualScroll = -Double.infinity
    private var lastInteractionEnd = -Double.infinity
    private var heights: [Double]
    private var unmeasuredLines: Int
    private var viewport = CGSize.zero
    private var dotsHeight = 0.0
    private var revision = -1
    private var measurePending = false

    /// `position` is the playback position for every frame and
    /// `samplePosition` a fresh sample for a jump, both with the lyrics'
    /// offset applied.
    init(
        lyrics: SongLyrics,
        position: @escaping () -> TimeInterval,
        samplePosition: @escaping () -> TimeInterval
    ) {
        engine = LyricsMotionEngine(timings: lyrics.lines.map {
            LyricsLineTiming(start: $0.start, end: $0.end)
        })
        heights = Array(repeating: 0, count: lyrics.lines.count)
        unmeasuredLines = lyrics.lines.count
        self.position = position
        self.samplePosition = samplePosition
    }

    var contentHeight: CGFloat { CGFloat(engine.contentHeight) }
    /// Where the credit goes, under the last line.
    var creditTop: CGFloat { CGFloat(engine.linesBottom) + 12 }

    // MARK: Inputs

    /// The page shows: run every frame, starting from the right place.
    func setActive(_ active: Bool) {
        guard active != isRunning else { return }
        isRunning = active
        guard active else { return }
        snapToPlayback()
    }

    /// Back from the background or a hidden window: jump to a fresh sample.
    func prepareForForeground() {
        isInteracting = false
        snapToPlayback()
    }

    func setReducedMotion(_ value: Bool) {
        engine.setReducedMotion(value)
        publish(all: true)
    }

    func setViewport(_ size: CGSize, dotsHeight: Double) {
        guard size != viewport || dotsHeight != self.dotsHeight else { return }
        viewport = size
        self.dotsHeight = dotsHeight
        scheduleMeasure()
    }

    /// A line's height, padding included, measured at the focused size.
    func setHeight(_ height: CGFloat, at index: Int) {
        guard height > 0, heights.indices.contains(index), heights[index] != Double(height) else { return }
        if heights[index] == 0 { unmeasuredLines -= 1 }
        heights[index] = Double(height)
        scheduleMeasure()
    }

    /// A tap or other jump: lines move quickly and following resumes.
    func noteSeek() {
        seekRequested = true
        lastManualScroll = -.infinity
    }

    /// The user started (`true`) or stopped scrolling by hand.
    func scrollPhaseChanged(isUserDriven: Bool) {
        let now = CACurrentMediaTime()
        if isUserDriven {
            isInteracting = true
            pendingOffset = nil
            setCorrection(0)
            lastManualScroll = now
        } else if isInteracting {
            isInteracting = false
            lastInteractionEnd = now
            lastManualScroll = now
        }
    }

    // MARK: Frames

    private var isBrowsing: Bool {
        isInteracting || CACurrentMediaTime() - lastManualScroll < Self.browseWindow
    }

    private var currentOffset: Double {
        guard let scroll else { return engine.followOffset }
        return Double(scroll.lyricsOffset - offsetCorrection)
    }

    private func snapToPlayback() {
        lastTick = 0
        lastTime = nil
        lastManualScroll = -.infinity
        seekRequested = false
        if let offset = engine.snapLayout(time: samplePosition()) { pendingOffset = offset }
        publish(all: true)
        applyPendingOffset()
    }

    /// Measurements arrive one line at a time; lay out once.
    private func scheduleMeasure() {
        if !engine.isLaidOut {
            measure()
            return
        }
        guard !measurePending else { return }
        measurePending = true
        Task { @MainActor [weak self] in
            guard let self else { return }
            measurePending = false
            measure()
        }
    }

    private func measure() {
        guard viewport.height > 0, unmeasuredLines == 0 else { return }
        engine.blurScale = viewport.width <= 1_024 ? 0.8 : 1
        if !engine.isLaidOut {
            _ = engine.update(time: samplePosition(), seeking: true, followsScroll: true, currentOffset: 0)
        }
        if let offset = engine.setMeasurements(
            heights: heights, viewportHeight: Double(viewport.height), dotsHeight: dotsHeight,
            followsScroll: !isBrowsing
        ) {
            pendingOffset = offset
        }
        isReady = true
        publish(all: true)
        applyPendingOffset()
    }

    /// One frame of following.
    func tick() {
        guard isRunning, engine.isLaidOut else { return }
        let now = CACurrentMediaTime()
        let dt = lastTick == 0 ? 0 : min(max(now - lastTick, 0), 0.05)
        lastTick = now
        let time = position()
        var seeking = seekRequested
        seekRequested = false
        // A jump in the clock is a seek, like the web's 500ms rule.
        if let lastTime, abs(time - lastTime) > 0.5 { seeking = true }
        lastTime = time
        if seeking, !isInteracting { lastManualScroll = -.infinity }

        engine.setBlurEnabled(!isInteracting && now - lastInteractionEnd > Self.blurResume)
        if let offset = engine.update(
            time: time, seeking: seeking, followsScroll: !isBrowsing, currentOffset: currentOffset
        ) {
            pendingOffset = offset
        }
        let moved = engine.advance(dt)
        publish(all: false, moved: moved)
        applyPendingOffset()
    }

    private func publish(all: Bool, moved: [Int] = []) {
        let layoutChanged = all || engine.revision != revision
        revision = engine.revision
        onUpdate?(layoutChanged, moved)
    }

    /// The scroll range can lag by a layout pass. The content is placed at
    /// the target at once, and the correction goes as the scroll catches up.
    func applyPendingOffset() {
        guard let pendingOffset, !isInteracting else { return }
        let target = CGFloat(pendingOffset)
        if let scroll, target <= scroll.lyricsMaximumOffset + 0.5 {
            scroll.scrollLyrics(to: target)
            if abs(scroll.lyricsOffset - target) <= 0.5 {
                self.pendingOffset = nil
                setCorrection(0)
                return
            }
        }
        setCorrection((scroll?.lyricsOffset ?? 0) - target)
    }

    private func setCorrection(_ correction: CGFloat) {
        guard offsetCorrection != correction else { return }
        offsetCorrection = correction
        onUpdate?(false, [])
    }
}

/// Sizes of one line's parts, from the web's `1.16em`/`.5em` rules, for a
/// lyrics view `size` large with the base size `base`.
nonisolated struct LyricsLineMetrics: Equatable {
    let base: Double
    let main: CGFloat
    let sub: CGFloat
    let horizontal: CGFloat
    let vertical: CGFloat
    let dotDiameter: CGFloat
    let dotsHeight: Double

    init(size: CGSize, base: Double) {
        let width = Double(size.width)
        let height = Double(size.height)
        self.base = base
        main = LyricsMetrics.mainSize(base: base)
        sub = LyricsMetrics.subSize(base: base)
        horizontal = LyricsMetrics.horizontalPadding(width: width, base: base)
        vertical = LyricsMetrics.verticalPadding(base: base)
        dotDiameter = LyricsMetrics.dotDiameter(base: base, containerHeight: height)
        dotsHeight = LyricsMetrics.dotsHeight(base: base, width: width, containerHeight: height)
    }

    #if os(macOS)
    /// The Mac's sizes: AMLL's web rules on the lyrics view, at most 40pt.
    static func desktop(size: CGSize) -> LyricsLineMetrics {
        LyricsLineMetrics(
            size: size,
            base: LyricsMetrics.desktopBaseSize(
                containerWidth: Double(size.width), containerHeight: Double(size.height)
            )
        )
    }
    #endif

    /// The original text's line spacing; translations and romanizations
    /// add 31% of their size.
    var subLineSpacing: CGFloat { sub * 0.31 }
    /// Space between the interlude dots.
    var dotSpacing: CGFloat { CGFloat(base) * 0.25 + 4 }
}

/// Scrolling lyrics by hand down 20 points hides the player's controls in
/// the compact layout, and up 20 points shows them again; reaching the top
/// always shows them. Small movements cancel out, so jitter does nothing.
/// Only the user's scrolling counts, never following or a resized view.
nonisolated struct LyricsFooterTravel: Equatable {
    static let threshold: CGFloat = 20
    private var travel: CGFloat = 0

    mutating func reset() {
        travel = 0
    }

    /// The user scrolled from `old` to `new`: true hides the controls, false
    /// shows them, nil leaves them.
    mutating func scrolled(from old: CGFloat, to new: CGFloat) -> Bool? {
        let delta = new - old
        guard delta != 0 else { return nil }
        if new <= 0 {
            travel = 0
            return false
        }
        travel = delta > 0 ? max(travel, 0) + delta : min(travel, 0) + delta
        guard abs(travel) >= Self.threshold else { return nil }
        let hides = travel > 0
        travel = 0
        return hides
    }
}
