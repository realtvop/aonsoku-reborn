import SwiftUI

/// Grows the collapsed player slightly from the moment a finger touches it
/// anywhere, by the same amount however it then moves, and lets it follow the
/// finger with damping, as interactive Liquid Glass does. Opens Now Playing as
/// soon as an upward pull reaches its threshold (or on release after an upward
/// flick). The presentation host applies the growth and offset to the glass,
/// controls and shared artwork together.
nonisolated enum PlayerAccessoryPress {
    /// Growth in points while a finger is down.
    static let pressGrowth: CGFloat = 10
    /// An upward pull this long opens Now Playing without waiting for release.
    static let openDistance: CGFloat = 40
    /// A quick tap keeps its growth this long, so the press still shows.
    static let minimumHold: Duration = .milliseconds(180)
    /// The farthest the glass follows the finger, approached asymptotically.
    static let followLimit: CGFloat = 14

    /// The glass follows the finger, damped so it only ever moves a little.
    static func follow(_ translation: CGSize) -> CGSize {
        func damp(_ value: CGFloat) -> CGFloat {
            followLimit * value / (abs(value) + followLimit * 4)
        }
        return CGSize(width: damp(translation.width), height: damp(translation.height))
    }

    static func pull(translation: CGSize) -> CGFloat {
        abs(translation.height) > abs(translation.width) ? max(-translation.height, 0) : 0
    }

    static func flicks(translation: CGSize, predicted: CGSize) -> Bool {
        let up = -translation.height
        guard up > 12, abs(translation.height) > abs(translation.width) else { return false }
        return -predicted.height > 120
    }
}

private struct PlayerAccessoryPressGesture: ViewModifier {
    let open: () -> Void

    @Environment(PlayerPresentationState.self) private var presentation
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    /// Resets on its own when the system cancels the touch (a context menu).
    @GestureState private var isTouching = false
    @State private var press: Press?

    private struct Press {
        let start = ContinuousClock.now
        var hasOpened = false
    }

    private static let spring = Animation.spring(duration: 0.25, bounce: 0.3)

    func body(content: Content) -> some View {
        content
            .simultaneousGesture(
                DragGesture(minimumDistance: 0, coordinateSpace: .global)
                    .updating($isTouching) { _, state, _ in state = true }
                    .onChanged { value in changed(value.translation) }
                    .onEnded { value in
                        if press?.hasOpened == false, PlayerAccessoryPress.flicks(
                            translation: value.translation, predicted: value.predictedEndTranslation
                        ) {
                            open()
                        }
                        release()
                    }
            )
            .appOnChange(of: isTouching) { _, touching in
                if !touching { release() }
            }
    }

    private func changed(_ translation: CGSize) {
        guard var current = press else {
            press = Press()
            setGrowth(PlayerAccessoryPress.pressGrowth)
            return
        }
        guard !current.hasOpened else { return }
        if !reduceMotion {
            // Direct manipulation: no animation between finger samples.
            presentation.accessoryOffset = PlayerAccessoryPress.follow(translation)
        }
        guard PlayerAccessoryPress.pull(translation: translation) >= PlayerAccessoryPress.openDistance
        else { return }
        current.hasOpened = true
        press = current
        open()
    }

    private func release() {
        guard let current = press else { return }
        press = nil
        withAnimation(Self.spring) { presentation.accessoryOffset = .zero }
        let held = ContinuousClock.now - current.start
        let remaining = PlayerAccessoryPress.minimumHold - held
        guard remaining > .zero else {
            setGrowth(0)
            return
        }
        Task { @MainActor in
            try? await Task.sleep(for: remaining)
            // A newer press owns the growth now.
            guard press == nil else { return }
            setGrowth(0)
        }
    }

    private func setGrowth(_ growth: CGFloat) {
        withAnimation(Self.spring) { presentation.accessoryGrowth = reduceMotion ? 0 : growth }
    }
}

extension View {
    func playerAccessoryPress(open: @escaping () -> Void) -> some View {
        modifier(PlayerAccessoryPressGesture(open: open))
    }
}
