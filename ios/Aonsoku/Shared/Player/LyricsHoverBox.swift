import CoreGraphics
import Foundation

// The web player's box behind the synced lyric line under the pointer
// (AMLL's `._lyricLine:has(>*):hover` and `:active`), shared by the iPad's
// pointer and Apple Pencil hover and the Mac's mouse.

/// How the box behind a synced lyric line shows. It fills the line's bounds,
/// which already carry the web's `.5em 1em` padding (20pt at the sides when
/// narrow), and moves and scales with the line.
nonisolated enum LyricsHoverBox {
    enum State: Equatable, Sendable {
        case hidden
        /// The pointer is over the line: `#fff1`.
        case hovered
        /// The pointer's button holds the line down: `#ffffff05`.
        case pressed
    }

    /// `transition: background-color .25s`.
    static let fadeDuration: TimeInterval = 0.25
    /// CSS `ease`: `cubic-bezier(.25, .1, .25, 1)`.
    static let fadeCurve: (x1: Float, y1: Float, x2: Float, y2: Float) = (0.25, 0.1, 0.25, 1)

    /// The white's alpha for `state`.
    static func alpha(_ state: State) -> CGFloat {
        switch state {
        case .hidden: 0
        case .hovered: 17.0 / 255.0
        case .pressed: 5.0 / 255.0
        }
    }

    /// `border-radius: .25em` of the lyrics' base size.
    static func cornerRadius(base: Double) -> CGFloat {
        CGFloat(base * 0.25)
    }
}
