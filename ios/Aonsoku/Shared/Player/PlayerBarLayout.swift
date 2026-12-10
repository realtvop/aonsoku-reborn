import CoreGraphics

// The collapsed player's geometry, without UIKit or AppKit: the floating bar
// of the iPad and the Mac, where it sits, and what the pointer is over.

/// Geometry of the floating player bar. The bar and the player's one cover
/// both read these numbers, so the cover lands exactly on the bar's
/// thumbnail without measuring a view that is scaled while expanded.
///
/// The bar is laid out at `width` × `height` and drawn at `scale`: the Mac
/// draws the iPad's bar at 85%, controls and cover included.
nonisolated struct PlayerBarLayout: Equatable {
    static let height: CGFloat = 68
    /// The gap between a page's content and the bar.
    static let topPadding: CGFloat = 16
    static let horizontalPadding: CGFloat = 16
    static let clusterSpacing: CGFloat = 14
    #if os(macOS)
    static let scale: CGFloat = 0.85
    static let artworkSide: CGFloat = 40
    #else
    static let scale: CGFloat = 1
    static let artworkSide: CGFloat = 48
    #endif
    static let actionWidth: CGFloat = 40
    static let actionSpacing: CGFloat = 2
    static let transportSpacing: CGFloat = 2
    static let modeButtonWidth: CGFloat = 36
    static let skipButtonWidth: CGFloat = 44
    static let playButtonWidth: CGFloat = 52
    static let buttonHeight: CGFloat = 44
    /// Between the cover's place and the titles.
    static let songSpacing: CGFloat = 12
    /// After the titles, before the song's actions.
    static let songTrailing: CGFloat = 6
    /// The band at the bottom of the song's area where the pointer turns the
    /// progress line into a scrubber, as the web bar's.
    static let scrubberHoverBand: CGFloat = 12
    /// The expanded scrubber's height, below its times, as the web bar's.
    static let scrubberHeight: CGFloat = 14

    /// With a home indicator the bar rests on the bottom safe-area edge: the
    /// indicator is centered in that inset, so its gap to the bar matches its
    /// gap to the screen edge. Without one the bar keeps a small margin.
    static func bottomPadding(hasBottomInset: Bool) -> CGFloat {
        hasBottomInset ? 0 : 12
    }

    static func reservedHeight(bottomPadding: CGFloat) -> CGFloat {
        height + topPadding + bottomPadding
    }

    /// The width the bar is laid out at, before `scale`.
    var width: CGFloat

    init(width: CGFloat) {
        self.width = width
    }

    /// The layout of a bar drawn `frameWidth` points wide.
    init(frameWidth: CGFloat) {
        self.init(width: frameWidth / Self.scale)
    }

    /// Gives the bar more of the content column while the sidebar is docked,
    /// or in a portrait window, where the column is narrow.
    static func width(
        inColumn column: CGFloat, isSidebarDocked: Bool, isPortrait: Bool = false
    ) -> CGFloat {
        let fraction: CGFloat = isSidebarDocked ? 0.85 : (isPortrait ? 0.9 : 0.64)
        let minimum: CGFloat = isSidebarDocked ? 660 : 600
        let preferred = min(max(column * fraction, minimum), 900)
        return max(min(preferred, column - 32), 0)
    }

    /// Shuffle and Repeat beside the transport.
    var showsModeButtons: Bool { width >= 560 }
    /// Favorite and Devices join More, Lyrics and Queue.
    var showsSecondaryActions: Bool { width >= 660 }

    /// Shuffle 36, Previous 44, Play 52, Next 44, Repeat 36, with 2pt spacing.
    var transportWidth: CGFloat {
        let core = Self.skipButtonWidth * 2 + Self.playButtonWidth + Self.transportSpacing * 2
        guard showsModeButtons else { return core }
        return core + (Self.modeButtonWidth + Self.transportSpacing) * 2
    }

    /// Where the song's area starts, in the bar's own (unscaled) coordinates.
    var songLeading: CGFloat {
        Self.horizontalPadding + transportWidth + Self.clusterSpacing
    }

    /// The thumbnail inside a bar drawn at `bar`.
    static func artworkFrame(in bar: CGRect) -> CGRect {
        let layout = Self(frameWidth: bar.width)
        let side = artworkSide * scale
        return CGRect(
            x: bar.minX + layout.songLeading * scale,
            y: bar.midY - side / 2,
            width: side,
            height: side
        )
    }
}

/// The collapsed player: the mini player above the tab bar (iPhone and
/// narrow iPad windows), or the floating bar (iPad in regular width, Mac).
nonisolated enum PlayerDockStyle: Hashable, Sendable {
    case mini
    case bar
}

/// Where the collapsed player is, in the player's coordinates from the top
/// left. The full player opens from it and closes into it.
nonisolated struct PlayerDockLayout: Equatable, Sendable {
    var frame: CGRect
    /// How far a minimizing tab bar accessory has shrunk the mini player.
    var compactProgress: CGFloat = 0
    var style: PlayerDockStyle = .bar
    /// A sidebar floats over the bar's place; the bar steps aside.
    var isCovered = false
}

/// What the pointer is over in the floating bar: the cover, which then shows
/// the expansion icon, or the band under the song, which turns the progress
/// line into a scrubber.
nonisolated enum PlayerBarHoverTarget: Hashable, Sendable {
    case none
    case artwork
    case scrubber

    /// The web bar's 150ms ease-out.
    static let duration: Double = 0.15
    /// The song and its cover behind the scrubber's times.
    static let dimmedOpacity: Float = 0.6

    /// The target under `point`, in the song area's coordinates from its top
    /// left: the cover is at its leading edge, centered in `height`. As on
    /// the web, the band at the bottom expands the scrubber, and it stays
    /// only while the pointer is over the band or the expanded scrubber:
    /// moving up onto its times collapses it.
    static func resolve(
        point: CGPoint?,
        height: CGFloat,
        artworkSide: CGFloat = PlayerBarLayout.artworkSide,
        hasMedia: Bool,
        canScrub: Bool,
        current: PlayerBarHoverTarget
    ) -> PlayerBarHoverTarget {
        guard let point else { return .none }
        if canScrub {
            let band = current == .scrubber
                ? max(PlayerBarLayout.scrubberHoverBand, PlayerBarLayout.scrubberHeight)
                : PlayerBarLayout.scrubberHoverBand
            if point.y >= height - band { return .scrubber }
        }
        let artwork = CGRect(x: 0, y: (height - artworkSide) / 2, width: artworkSide, height: artworkSide)
        if hasMedia, artwork.contains(point) { return .artwork }
        return .none
    }
}
