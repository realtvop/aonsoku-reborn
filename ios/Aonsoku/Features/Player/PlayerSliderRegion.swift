import Perception
import SwiftUI

nonisolated enum PlayerSliderRegion: Hashable {
    case progress
    case volume
}

extension View {
    /// Exclude the whole slider touch target before a container pan begins.
    func playerSliderRegion(_ region: PlayerSliderRegion) -> some View {
        modifier(PlayerSliderRegionModifier(region: region))
    }
}

private struct PlayerSliderRegionModifier: ViewModifier {
    let region: PlayerSliderRegion
    @Environment(PlayerPresentationState.self) private var presentation

    func body(content: Content) -> some View {
        WithPerceptionTracking {
            content
                .onGeometryChange(for: CGRect.self, of: {
                    $0.frame(in: .named(PlayerArtworkLocation.containerCoordinateSpace))
                }) {
                    presentation.sliderFrames[region] = $0
                }
                .onDisappear { presentation.sliderFrames.removeValue(forKey: region) }
        }
    }
}
