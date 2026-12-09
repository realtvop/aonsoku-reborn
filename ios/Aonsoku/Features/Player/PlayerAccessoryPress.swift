#if os(iOS)
import SwiftUI
import UIKit
import UIKit.UIGestureRecognizerSubclass

/// Grows the collapsed player slightly the instant a finger touches it
/// anywhere, by the same amount however it then moves, and opens Now Playing
/// as soon as an upward pull reaches its threshold (or on release after an
/// upward flick). The presentation host applies the growth to the glass,
/// controls and shared artwork together.
///
/// Touches are observed by a UIKit recognizer on the window rather than a
/// SwiftUI gesture: SwiftUI only starts a gesture once the buttons, the tap
/// and the context menu's long press have settled who owns the touch, which
/// delays the press and lets a quick pull outrun it.
nonisolated enum PlayerAccessoryPress {
    /// Growth in points while a finger is down.
    static let pressGrowth: CGFloat = 10
    /// An upward pull this long opens Now Playing without waiting for release.
    static let openDistance: CGFloat = 40
    /// A quick tap keeps its growth this long, so the press still shows.
    static let minimumHold: Duration = .milliseconds(180)

    static func pull(translation: CGSize) -> CGFloat {
        abs(translation.height) > abs(translation.width) ? max(-translation.height, 0) : 0
    }

    /// An upward flick, projected the way SwiftUI predicts a drag's end.
    static func flicks(translation: CGSize, velocity: CGSize) -> Bool {
        let up = -translation.height
        guard up > 12, abs(translation.height) > abs(translation.width) else { return false }
        return up - velocity.height * 0.2 > 120
    }
}

private struct PlayerAccessoryPressGesture: ViewModifier {
    let isEnabled: Bool
    let open: () -> Void

    @Environment(PlayerPresentationState.self) private var presentation
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var press: Press?

    private struct Press {
        let start = ContinuousClock.now
        var hasOpened = false
    }

    private static let pressAnimation = Animation.spring(duration: 0.18, bounce: 0.2)
    private static let releaseAnimation = Animation.spring(duration: 0.3, bounce: 0.35)

    func body(content: Content) -> some View {
        content.background {
            PlayerAccessoryTouchObserver(
                isEnabled: isEnabled,
                began: began, moved: moved, ended: ended, cancelled: release
            )
            .allowsHitTesting(false)
            .accessibilityHidden(true)
        }
    }

    private func began() {
        press = Press()
        setGrowth(PlayerAccessoryPress.pressGrowth, Self.pressAnimation)
    }

    private func moved(_ translation: CGSize) {
        guard var current = press, !current.hasOpened,
              PlayerAccessoryPress.pull(translation: translation) >= PlayerAccessoryPress.openDistance
        else { return }
        current.hasOpened = true
        press = current
        open()
        release()
    }

    private func ended(_ translation: CGSize, _ velocity: CGSize) {
        if press?.hasOpened == false,
           PlayerAccessoryPress.flicks(translation: translation, velocity: velocity) {
            open()
        }
        release()
    }

    private func release() {
        guard let current = press else { return }
        press = nil
        let remaining = PlayerAccessoryPress.minimumHold - (ContinuousClock.now - current.start)
        guard remaining > .zero else {
            setGrowth(0, Self.releaseAnimation)
            return
        }
        Task { @MainActor in
            try? await Task.sleep(for: remaining)
            // A newer press owns the growth now.
            guard press == nil else { return }
            setGrowth(0, Self.releaseAnimation)
        }
    }

    private func setGrowth(_ growth: CGFloat, _ animation: Animation) {
        withAnimation(animation) { presentation.accessoryGrowth = reduceMotion ? 0 : growth }
    }
}

/// A layout-only view whose bounds are the touch region. Its recognizer
/// watches the whole window, as `PlayerArtworkPointerRegion` does for hover.
private struct PlayerAccessoryTouchObserver: UIViewRepresentable {
    let isEnabled: Bool
    let began: () -> Void
    let moved: (CGSize) -> Void
    let ended: (CGSize, CGSize) -> Void
    let cancelled: () -> Void

    func makeUIView(context: Context) -> RegionView { RegionView() }

    func updateUIView(_ view: RegionView, context: Context) {
        view.isEnabled = isEnabled
        let touch = view.touch
        touch.began = began
        touch.moved = moved
        touch.ended = ended
        touch.cancelled = cancelled
        if !isEnabled { touch.cancelTracking() }
    }

    static func dismantleUIView(_ view: RegionView, coordinator: ()) {
        view.touch.cancelTracking()
        view.touch.view?.removeGestureRecognizer(view.touch)
    }

    final class RegionView: UIView {
        var isEnabled = false
        let touch = PlayerAccessoryTouchRecognizer()

        init() {
            super.init(frame: .zero)
            isUserInteractionEnabled = false
            touch.accepts = { [weak self] touch in
                guard let self, self.isEnabled, let window = self.window,
                      // A sheet or alert over the player owns its touches.
                      window.rootViewController?.presentedViewController == nil
                else { return false }
                return self.bounds.contains(touch.location(in: self))
            }
        }

        required init?(coder: NSCoder) { nil }

        override func didMoveToWindow() {
            super.didMoveToWindow()
            guard touch.view !== window else { return }
            touch.cancelTracking()
            touch.view?.removeGestureRecognizer(touch)
            window?.addGestureRecognizer(touch)
        }
    }
}

/// Reports one touch from the moment it lands without ever recognizing, so it
/// never delays, cancels or prevents the buttons, taps and menus beneath.
final class PlayerAccessoryTouchRecognizer: UIGestureRecognizer, UIGestureRecognizerDelegate {
    var accepts: (UITouch) -> Bool = { _ in false }
    var began: () -> Void = {}
    var moved: (CGSize) -> Void = { _ in }
    var ended: (CGSize, CGSize) -> Void = { _, _ in }
    var cancelled: () -> Void = {}

    private weak var tracked: UITouch?
    private var start: CGPoint = .zero
    private var last: (point: CGPoint, time: TimeInterval) = (.zero, 0)
    private var velocity: CGSize = .zero

    init() {
        super.init(target: nil, action: nil)
        cancelsTouchesInView = false
        delaysTouchesBegan = false
        delaysTouchesEnded = false
        delegate = self
    }

    /// Callers include SwiftUI view updates, where a state change can be
    /// dropped; report the cancellation on the next main-loop turn instead.
    func cancelTracking() {
        guard tracked != nil else { return }
        tracked = nil
        let cancelled = cancelled
        DispatchQueue.main.async { cancelled() }
    }

    override func touchesBegan(_ touches: Set<UITouch>, with event: UIEvent) {
        guard tracked == nil else { return }
        guard let touch = touches.first, accepts(touch) else {
            state = .failed
            return
        }
        tracked = touch
        start = touch.location(in: nil)
        last = (start, touch.timestamp)
        velocity = .zero
        began()
    }

    override func touchesMoved(_ touches: Set<UITouch>, with event: UIEvent) {
        guard let touch = tracked, touches.contains(touch) else { return }
        sample(touch)
        moved(translation(of: touch))
    }

    override func touchesEnded(_ touches: Set<UITouch>, with event: UIEvent) {
        guard let touch = tracked, touches.contains(touch) else {
            // Tracking was cancelled while the finger stayed down.
            if tracked == nil { state = .failed }
            return
        }
        sample(touch)
        tracked = nil
        ended(translation(of: touch), velocity)
        state = .failed
    }

    override func touchesCancelled(_ touches: Set<UITouch>, with event: UIEvent) {
        if let touch = tracked, touches.contains(touch) { cancelTracking() }
        if tracked == nil { state = .failed }
    }

    override func reset() {
        super.reset()
        cancelTracking()
    }

    private func translation(of touch: UITouch) -> CGSize {
        let point = touch.location(in: nil)
        return CGSize(width: point.x - start.x, height: point.y - start.y)
    }

    private func sample(_ touch: UITouch) {
        let point = touch.location(in: nil)
        let elapsed = touch.timestamp - last.time
        if elapsed > 0 {
            velocity = CGSize(
                width: (point.x - last.point.x) / elapsed,
                height: (point.y - last.point.y) / elapsed
            )
        }
        last = (point, touch.timestamp)
    }

    override func canPrevent(_ preventedGestureRecognizer: UIGestureRecognizer) -> Bool { false }
    override func canBePrevented(by preventingGestureRecognizer: UIGestureRecognizer) -> Bool { false }

    func gestureRecognizer(
        _ gestureRecognizer: UIGestureRecognizer,
        shouldRecognizeSimultaneouslyWith otherGestureRecognizer: UIGestureRecognizer
    ) -> Bool { true }
}

extension View {
    func playerAccessoryPress(isEnabled: Bool, open: @escaping () -> Void) -> some View {
        modifier(PlayerAccessoryPressGesture(isEnabled: isEnabled, open: open))
    }
}
#endif
