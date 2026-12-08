import SwiftUI
import WidgetKit

/// Xcode canvas previews of every size, playing, paused and empty. Tune the
/// layout in `WidgetMetrics.swift` and watch these update.
private enum PreviewEntries {
    static func entry(
        isPlaying: Bool,
        background: NowPlayingWidgetColor? = NowPlayingWidgetColor(
            red: 0.42, green: 0.24, blue: 0.33
        ),
        artwork: UIImage? = PreviewEntries.artwork
    ) -> NowPlayingEntry {
        let snapshot = NowPlayingWidgetSnapshot(
            title: "ALICE IN MELTY PATISSERIE",
            artist: "YUZY & Hatsune Miku",
            album: "Fukashigi Pralinage",
            isPlaying: isPlaying,
            artworkKey: "preview",
            hasArtwork: artwork != nil,
            background: background,
            updatedAt: Date(),
            strings: .english
        )
        return NowPlayingEntry(
            date: Date(), snapshot: snapshot, artwork: artwork, relevance: nil
        )
    }

    static var playing: NowPlayingEntry { entry(isPlaying: true) }
    static var paused: NowPlayingEntry { entry(isPlaying: false) }
    static var noArtwork: NowPlayingEntry {
        entry(isPlaying: false, background: nil, artwork: nil)
    }

    static var empty: NowPlayingEntry {
        NowPlayingEntry(
            date: Date(), snapshot: .empty, artwork: nil, relevance: nil
        )
    }

    /// A stand-in cover: two flat colors split diagonally.
    static let artwork: UIImage? = {
        let size = CGSize(width: 300, height: 300)
        return UIGraphicsImageRenderer(size: size).image { context in
            UIColor(red: 0.95, green: 0.62, blue: 0.72, alpha: 1).setFill()
            context.fill(CGRect(origin: .zero, size: size))
            UIColor(red: 0.55, green: 0.85, blue: 0.9, alpha: 1).setFill()
            let path = UIBezierPath()
            path.move(to: CGPoint(x: size.width, y: 0))
            path.addLine(to: CGPoint(x: size.width, y: size.height))
            path.addLine(to: CGPoint(x: 0, y: size.height))
            path.close()
            path.fill()
        }
    }()
}

@available(iOS 17.0, *)
#Preview("Small", as: .systemSmall) {
    NowPlayingWidget()
} timeline: {
    PreviewEntries.playing
    PreviewEntries.paused
    PreviewEntries.noArtwork
    PreviewEntries.empty
}

@available(iOS 17.0, *)
#Preview("Medium", as: .systemMedium) {
    NowPlayingWidget()
} timeline: {
    PreviewEntries.playing
    PreviewEntries.paused
    PreviewEntries.noArtwork
    PreviewEntries.empty
}

@available(iOS 17.0, *)
#Preview("Lock Screen", as: .accessoryRectangular) {
    NowPlayingWidget()
} timeline: {
    PreviewEntries.playing
    PreviewEntries.paused
    PreviewEntries.empty
}
