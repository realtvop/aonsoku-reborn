import SwiftUI

/// Grows the collapsed player slightly while a finger is down anywhere on it,
/// a little more as the finger pulls upward, and opens Now Playing when an
/// upward pull is released. The presentation host applies the growth to the
/// glass, controls and shared artwork together.
nonisolated struct PlayerAccessoryPress: Equatable {
    /// Growth in points while pressed, before any upward pull.
    static let pressGrowth: CGFloat = 10
    /// The most an upward pull adds on top of the press growth.
    static let pullGrowth: CGFloat = 12

    var pull: CGFloat = 0

    var growth: CGFloat {
        // Rubber-band the pull so it only ever adds a little.
        Self.pressGrowth + Self.pullGrowth * pull / (pull + 80)
    }

    static func commits(translation: CGSize, predicted: CGSize) -> Bool {
        let up = -translation.height
        guard up > 0, abs(translation.height) > abs(translation.width) else { return false }
        return up > 40 || (up > 12 && -predicted.height > 120)
    }
}

private struct PlayerAccessoryPressGesture: ViewModifier {
    let open: () -> Void

    @Environment(PlayerPresentationState.self) private var presentation
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @GestureState private var press: PlayerAccessoryPress?

    func body(content: Content) -> some View {
        content
            .simultaneousGesture(
                DragGesture(minimumDistance: 0, coordinateSpace: .global)
                    .updating($press) { value, state, _ in
                        let up = -value.translation.height
                        let isVertical = abs(value.translation.height) > abs(value.translation.width)
                        state = PlayerAccessoryPress(pull: isVertical ? max(up, 0) : 0)
                    }
                    .onEnded { value in
                        let commits = PlayerAccessoryPress.commits(
                            translation: value.translation, predicted: value.predictedEndTranslation
                        )
                        if commits { open() }
                    }
            )
            .appOnChange(of: press) { old, new in
                let growth = reduceMotion ? 0 : new?.growth ?? 0
                if (old == nil) != (new == nil) {
                    // Touch down and release spring; the pull follows the finger.
                    withAnimation(.spring(duration: 0.3, bounce: 0.35)) {
                        presentation.accessoryGrowth = growth
                    }
                } else {
                    presentation.accessoryGrowth = growth
                }
            }
    }
}

extension View {
    func playerAccessoryPress(open: @escaping () -> Void) -> some View {
        modifier(PlayerAccessoryPressGesture(open: open))
    }
}
