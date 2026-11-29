import SwiftUI

// The Mac side of the player container's platform hooks. A window clips its
// own corners, and a Mac has no finger to pull the player down: the grabber,
// the toolbar's button, Esc and the View menu close it.

/// Reports nothing, so the player's surface keeps square corners under the
/// window's own rounding.
struct PlayerViewportCornerReader: View {
    var onChange: (CGFloat) -> Void

    var body: some View {
        Color.clear
    }
}

extension View {
    func playerDismissGesture(
        presentation: PlayerPresentationState, isEnabled: Bool,
        settle: @escaping (Bool) -> Void
    ) -> some View {
        self
    }
}
