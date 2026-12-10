import AppKit
import SwiftUI

/// Where the floating player bar sits in the Mac window: centered in the
/// detail column a little above the window's bottom edge, with the iPad's
/// widths scaled to the Mac's compact size. Its controls and cover scale
/// with it (`PlayerBarLayout.scale`).
///
/// The shell reports the column's leading edge as the sidebar resizes; the
/// column's trailing edge is the window's.
enum MacPlayerBarPlacement {
    static let bottomMargin: CGFloat = 16
    static let height = PlayerBarLayout.height * PlayerBarLayout.scale

    /// What a page keeps free under its content: the bar, the margin below it
    /// and the iPad's gap above it.
    static var pageRoom: CGFloat { height + PlayerBarLayout.topPadding + bottomMargin }

    /// The bar's frame in `bounds`, the player's whole area from the top
    /// left, with the detail column starting at `columnLeading`.
    static func frame(in bounds: CGRect, columnLeading: CGFloat) -> CGRect? {
        guard bounds.width > 0, bounds.height > 0 else { return nil }
        let leading = min(max(columnLeading, bounds.minX), bounds.maxX)
        let column = bounds.maxX - leading
        let width = PlayerBarLayout.width(inColumn: column, isSidebarDocked: true) * PlayerBarLayout.scale
        return CGRect(
            x: leading + (column - width) / 2,
            y: bounds.maxY - bottomMargin - height,
            width: width, height: height
        )
    }
}

extension View {
    /// Keeps what a page centers above the floating player bar, as on the iPad.
    /// Content that scrolls has the room for the bar at its own end
    /// (`AppPageScroll`, `AppList`).
    func padPlayerBarInset() -> some View {
        safeAreaInset(edge: .bottom, spacing: 0) {
            Color.clear
                .frame(height: MacPlayerBarPlacement.pageRoom)
                .frame(maxWidth: .infinity)
                .allowsHitTesting(false)
                .accessibilityHidden(true)
        }
    }
}
