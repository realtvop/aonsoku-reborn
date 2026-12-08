import SwiftUI

/// Every size, spacing and color the Now Playing widget uses, in one place.
/// Change a value here to tune the layout.
enum WidgetMetrics {
    enum Colors {
        static let background = Color(red: 0.11, green: 0.11, blue: 0.118)
        /// Aonsoku's green, lifted a little to read on the dark background.
        static let accent = Color(red: 0.204, green: 0.78, blue: 0.435)
        static let title = Color.white
        static let secondary = Color.white.opacity(0.55)
        static let buttonFill = Color.white.opacity(0.12)
        static let buttonText = Color.white
        static let artworkStroke = Color.white.opacity(0.08)
        static let artworkPlaceholder = Color.white.opacity(0.08)
        static let artworkPlaceholderLogo = Color.white.opacity(0.35)
    }

    /// "Now Playing" / "Recently Played".
    enum StateLabel {
        static let fontSize: CGFloat = 11
        static let weight: Font.Weight = .semibold
        static let kerning: CGFloat = 0.2
        static let uppercase = true
    }

    enum Small {
        static let artworkSize: CGFloat = 42
        static let artworkCornerRadius: CGFloat = 6
        static let logoSize: CGFloat = 18
        /// The artwork, text and button sit together, centered vertically.
        static let artworkToText: CGFloat = 8
        /// iOS 16 only: space under the state label.
        static let labelToTitle: CGFloat = 2
        static let titleSize: CGFloat = 13
        static let titleWeight: Font.Weight = .semibold
        static let artistSize: CGFloat = 12
        static let titleToArtist: CGFloat = 1
        static let artistToButton: CGFloat = 8
    }

    enum Medium {
        static let artworkCornerRadius: CGFloat = 9
        static let artworkToText: CGFloat = 14
        static let logoSize: CGFloat = 18
        /// The title and subtitle stay centered vertically; the state label
        /// sits this far above them and the button `subtitleToButton` below.
        static let labelToTitle: CGFloat = 2
        static let titleSize: CGFloat = 15
        static let titleWeight: Font.Weight = .semibold
        static let subtitleSize: CGFloat = 14
        static let titleToSubtitle: CGFloat = 1
        /// Small enough that the slim button mirrors the state label above.
        static let subtitleToButton: CGFloat = 4
        /// Keeps the text clear of the logo's column.
        static let textTrailingInset: CGFloat = 4
    }

    /// The Lock Screen rectangular widget.
    enum Rectangular {
        static let artworkSize: CGFloat = 38
        static let artworkCornerRadius: CGFloat = 5
        static let spacing: CGFloat = 8
        static let titleSize: CGFloat = 14
        static let titleWeight: Font.Weight = .semibold
        static let artistSize: CGFloat = 12
        static let iconSize: CGFloat = 16
        static let iconWeight: Font.Weight = .medium
        static let buttonWidth: CGFloat = 28
    }

    /// The play/pause capsule. `compact` is the small widget's.
    struct Button {
        let iconSize: CGFloat
        let iconWeight: Font.Weight
        let textSize: CGFloat
        let textWeight: Font.Weight
        let iconToText: CGFloat
        let horizontalPadding: CGFloat
        let verticalPadding: CGFloat

        static let compact = Button(
            iconSize: 9, iconWeight: .bold,
            textSize: 12, textWeight: .medium,
            iconToText: 4,
            horizontalPadding: 10, verticalPadding: 5
        )
        static let regular = Button(
            iconSize: 10, iconWeight: .bold,
            textSize: 13, textWeight: .medium,
            iconToText: 5,
            horizontalPadding: 12, verticalPadding: 3
        )
    }

    enum Empty {
        static let logoSize: CGFloat = 22
        static let titleSize: CGFloat = 13
        static let messageSize: CGFloat = 12
        static let rectangularLogoSize: CGFloat = 22
    }

    /// Padding around the small and medium widgets' content. The widget
    /// turns the system's content margins off and pads itself, so the
    /// layout is the same on every iOS version.
    static let contentMargin: CGFloat = 16
    /// The logo's distance from the widget's top and right edges (equal).
    static let logoInset: CGFloat = 14
}
