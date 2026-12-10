import AonsokuKit
import Perception
import SwiftUI

extension Color {
    nonisolated init(_ rgb: RGBColor) {
        self.init(.sRGB, red: rgb.red, green: rgb.green, blue: rgb.blue)
    }
}

extension ArtworkPalette {
    /// Text that reads on the dominant color.
    var foreground: Color {
        isDark ? .white : .black
    }
}

extension View {
    /// Extracts the palette of `coverArtId` into `palette`, without
    /// animation; nil clears it.
    func artworkPalette(_ coverArtId: String?, into palette: Binding<ArtworkPalette?>) -> some View {
        modifier(ArtworkPaletteModifier(coverArtId: coverArtId, palette: palette))
    }
}

private struct ArtworkPaletteModifier: ViewModifier {
    let coverArtId: String?
    @Binding var palette: ArtworkPalette?

    @Environment(AppModel.self) private var app

    func body(content: Content) -> some View {
        WithPerceptionTracking {
            content.task(id: coverArtId) {
                guard let coverArtId else {
                    palette = nil
                    return
                }
                let extracted = await app.artwork.palette(for: coverArtId)
                guard !Task.isCancelled, extracted != palette else { return }
                // Shown at once: the page's opening transition already
                // carries it in, and a page-wide animation would also
                // animate whatever layout lands with it.
                palette = extracted
            }
        }
    }
}
