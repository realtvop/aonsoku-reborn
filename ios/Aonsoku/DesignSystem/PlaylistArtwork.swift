import AonsokuKit
import Perception
import SwiftUI
#if canImport(UIKit)
import UIKit
#endif

/// Cover artwork for a playlist: the fixed heart badge for the auto-generated
/// Favorite Songs playlist, or the server cover art otherwise.
struct PlaylistArtwork: View {
    let playlistId: String
    let coverArt: String?
    var size: ArtworkSize = .medium
    var cornerRadius: CGFloat = Layout.artworkRadius

    var body: some View {
        WithPerceptionTracking {
            if playlistId == Playlist.favoritesID {
                FavoriteSongsArtwork(cornerRadius: cornerRadius)
            } else {
                ArtworkImage(
                    id: coverArt,
                    size: size,
                    cornerRadius: cornerRadius,
                    placeholder: "music.note.list"
                )
            }
        }
    }

    static let favoritesPalette = ArtworkPalette(
        colors: [RGBColor(red: 0.85, green: 0.22, blue: 0.38)],
        isDark: true,
        average: RGBColor(red: 0.82, green: 0.20, blue: 0.36)
    )

    #if canImport(UIKit)
    @MainActor
    static let favoritesSidebarImage: UIImage = {
        let side = Layout.sidebarArtworkSize
        let size = CGSize(width: side, height: side)
        let renderer = UIGraphicsImageRenderer(size: size)
        let image = renderer.image { context in
            let rect = CGRect(origin: .zero, size: size)
            let path = UIBezierPath(roundedRect: rect, cornerRadius: Layout.rowArtworkRadius)
            path.addClip()

            let colors = [
                UIColor(red: 0.93, green: 0.28, blue: 0.44, alpha: 1).cgColor,
                UIColor(red: 0.74, green: 0.14, blue: 0.30, alpha: 1).cgColor
            ] as CFArray
            if let gradient = CGGradient(
                colorsSpace: CGColorSpaceCreateDeviceRGB(),
                colors: colors,
                locations: [0, 1]
            ) {
                context.cgContext.drawLinearGradient(
                    gradient,
                    start: .zero,
                    end: CGPoint(x: size.width, y: size.height),
                    options: []
                )
            }

            let config = UIImage.SymbolConfiguration(pointSize: side * 0.46, weight: .semibold)
            if let heart = UIImage(systemName: "heart.fill", withConfiguration: config)?
                .withTintColor(.white, renderingMode: .alwaysOriginal) {
                let heartSize = heart.size
                let origin = CGPoint(
                    x: (side - heartSize.width) / 2,
                    y: (side - heartSize.height) / 2
                )
                heart.draw(in: CGRect(origin: origin, size: heartSize))
            }
        }
        return image.withRenderingMode(.alwaysOriginal)
    }()
    #endif
}

private struct FavoriteSongsArtwork: View {
    let cornerRadius: CGFloat

    var body: some View {
        let shape = RoundedRectangle(cornerRadius: cornerRadius, style: .continuous)
        LinearGradient(
            colors: [
                Color(red: 0.93, green: 0.28, blue: 0.44),
                Color(red: 0.74, green: 0.14, blue: 0.30)
            ],
            startPoint: .topLeading,
            endPoint: .bottomTrailing
        )
        .overlay {
            GeometryReader { proxy in
                Image(systemName: "heart.fill")
                    .font(.system(size: max(proxy.size.width * 0.44, 11), weight: .semibold))
                    .foregroundStyle(.white)
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            }
        }
        .aspectRatio(1, contentMode: .fit)
        .clipShape(shape)
        .overlay {
            shape.stroke(.primary.opacity(0.08), lineWidth: 0.5)
        }
        .accessibilityHidden(true)
    }
}

extension Playlist {
    @MainActor
    func displayName(_ t: Localizer) -> String {
        isFavorites ? t("native.favorites.playlistTitle") : name
    }

    @MainActor
    static func favoritesSummary(favorites: FavoritesStore, t: Localizer) -> Playlist {
        Playlist.favorites(
            name: t("native.favorites.playlistTitle"),
            songCount: favorites.songIds.count
        )
    }

    func isEditable(by username: String?) -> Bool {
        !isFavorites && isOwned(by: username)
    }
}
