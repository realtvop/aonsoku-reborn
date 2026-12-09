import os
import QuartzCore
import UIKit

/// DEBUG-only signposts that time opening and closing a page, from the touch
/// to the transition's first frame, in Instruments' Points of Interest
/// (subsystem `github.realtvop.aonsoku`). Release builds emit nothing.
@MainActor
enum NavigationSignposts {
    #if DEBUG
    private static let signposter = OSSignposter(subsystem: "github.realtvop.aonsoku", category: .pointsOfInterest)
    private static var transition: (name: StaticString, state: OSSignpostIntervalState)?
    #endif

    /// A moment, as a touch ending or a transition beginning.
    static func event(_ name: StaticString) {
        #if DEBUG
        signposter.emitEvent(name)
        #endif
    }

    /// Starts timing a push or a pop, until the stack shows its page.
    static func beginTransition(_ name: StaticString) {
        #if DEBUG
        endTransition()
        transition = (name, signposter.beginInterval(name, id: signposter.makeSignpostID()))
        #endif
    }

    static func endTransition() {
        #if DEBUG
        guard let transition else { return }
        self.transition = nil
        signposter.endInterval(transition.name, transition.state)
        #endif
    }

    /// Times `work` as one step of a push or a pop.
    static func measure<T>(_ name: StaticString, _ work: () throws -> T) rethrows -> T {
        #if DEBUG
        return try signposter.withIntervalSignpost(name, around: work)
        #else
        return try work()
        #endif
    }

    /// Marks the next frame drawn: the first frame of a transition set up
    /// now, once the main thread is through the work queued before it.
    static func markNextFrame(_ name: StaticString) {
        #if DEBUG
        let link = CADisplayLink(target: NextFrame(name: name), selector: #selector(NextFrame.tick(_:)))
        link.add(to: .main, forMode: .common)
        #endif
    }
}

#if DEBUG
private final class NextFrame: NSObject {
    let name: StaticString

    init(name: StaticString) {
        self.name = name
    }

    @objc func tick(_ link: CADisplayLink) {
        link.invalidate()
        MainActor.assumeIsolated { NavigationSignposts.event(name) }
    }
}
#endif
