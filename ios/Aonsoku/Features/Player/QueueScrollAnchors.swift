import Foundation
import CoreGraphics

/// Scroll destinations use the row's actual layout, including Dynamic Type.
nonisolated struct QueueScrollAnchors {
    /// Which side the queue last rested on. A release between the anchors
    /// goes back there within 44pt and otherwise on to the other anchor.
    enum Rest { case current, history, between }

    let current: CGFloat
    /// Below the compact current-track row. The wide queue has no such row,
    /// so its upcoming rows scroll freely past the single resting position.
    let upcoming: CGFloat?
    let history: CGFloat?
    let historyPadding: CGFloat

    init(
        header: CGRect, viewportHeight: CGFloat, contentHeight: CGFloat,
        topInset: CGFloat, bottomInset: CGFloat,
        hasHistory: Bool, appliedHistoryPadding: CGFloat,
        restingInset: CGFloat = 8, hasUpcomingAnchor: Bool = true
    ) {
        let minimum = -topInset
        let maximum = max(minimum, contentHeight + bottomInset - viewportHeight)
        func clamped(_ value: CGFloat) -> CGFloat { min(max(value, minimum), maximum) }
        let currentTop = header.minY - topInset - restingInset
        current = clamped(currentTop)
        upcoming = hasUpcomingAnchor ? clamped(currentTop + header.height + 16) : nil
        // Place even the row's first pixel below the viewport. Short histories
        // get real leading content space rather than relying on rubber banding.
        history = hasHistory ? clamped(header.minY - viewportHeight) : nil
        historyPadding = hasHistory
            ? max(viewportHeight - header.minY - topInset + appliedHistoryPadding, 0) : 0
    }

    func nearest(to offset: CGFloat) -> CGFloat {
        ([current] + [upcoming, history].compactMap { $0 })
            .min { abs($0 - offset) < abs($1 - offset) } ?? current
    }

    func rest(at offset: CGFloat) -> Rest {
        guard let history else { return .current }
        if offset >= current - 0.75 { return .current }
        if offset <= history + 0.75 { return .history }
        return .between
    }

    func snapTarget(for offset: CGFloat, from rest: Rest = .current) -> CGFloat? {
        if let history, offset < current, offset > history {
            // Moving more than 44pt from where the queue rested commits to the
            // other anchor, in either direction; never leave the current track
            // partially visible at the bottom after the pan settles.
            switch rest {
            case .current: return current - offset <= 44 ? current : history
            case .history: return offset - history <= 44 ? history : current
            case .between: return current - offset <= offset - history ? current : history
            }
        }
        // Once the current row is fully below the viewport, older history
        // retains its native scrolling and resting positions.
        if let history, offset <= history { return nil }
        // Without an upcoming anchor only History is magnetic.
        guard upcoming != nil else { return nil }
        let target = nearest(to: offset)
        let distance = abs(target - offset)
        return distance > 0.75 && distance <= 44 ? target : nil
    }

    static func easedProgress(_ progress: CGFloat) -> CGFloat {
        let t = min(max(progress, 0), 1)
        return t * t * (3 - 2 * t)
    }
}
