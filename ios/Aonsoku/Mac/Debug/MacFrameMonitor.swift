#if DEBUG
import AppKit
import QuartzCore

/// Counts the frames a window draws while a snapshot scene runs, and the
/// ones it missed: a frame that comes later than one and a half refresh
/// intervals after the last was a hitch.
@MainActor
final class MacFrameMonitor: NSObject {
    private var link: CADisplayLink?
    private var last: CFTimeInterval = 0
    private var intervals: [CFTimeInterval] = []
    private var expected: CFTimeInterval = 1.0 / 60

    func start(in view: NSView) {
        stop()
        intervals = []
        last = 0
        let link = view.displayLink(target: self, selector: #selector(step(_:)))
        link.add(to: .main, forMode: .common)
        self.link = link
    }

    @objc private func step(_ link: CADisplayLink) {
        let now = CACurrentMediaTime()
        expected = max(link.duration, 1.0 / 240)
        if last > 0 { intervals.append(now - last) }
        last = now
    }

    /// Stops counting and describes the frames counted.
    @discardableResult
    func stop() -> String {
        link?.invalidate()
        link = nil
        guard !intervals.isEmpty else { return "no frames" }
        let hitches = intervals.filter { $0 > expected * 1.5 }
        let missed = hitches.reduce(0) { $0 + Int(($1 / expected).rounded()) - 1 }
        let worst = (intervals.max() ?? 0) * 1000
        return String(
            format: "%d frames, %d hitches, %d missed, worst %.1f ms (refresh %.1f ms)",
            intervals.count, hitches.count, missed, worst, expected * 1000
        )
    }
}
#endif
