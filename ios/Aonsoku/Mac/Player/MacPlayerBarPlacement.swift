import SwiftUI

/// Where the floating player bar sits in the Mac window: centered in the
/// content column a little above the window's bottom edge, with the iPad's
/// widths scaled to the Mac's compact size. The presentation host draws the
/// bar, its glass and cover.
///
/// The split view reports the column's leading edge as the sidebar resizes.
/// The column's own width can lag behind, and its trailing edge is the window's.
@MainActor
final class MacPlayerBarPlacement {
    private static let bottomMargin: CGFloat = 16
    private static let height = PadPlayerBarLayout.height * PadPlayerBarLayout.scale

    /// What a page keeps free under its content: the bar, the margin below it
    /// and the iPad's gap above it.
    static var pageRoom: CGFloat { height + PadPlayerBarLayout.topPadding + bottomMargin }

    private var window: CGRect?
    private var columnLeading: CGFloat?

    func windowChanged(to frame: CGRect, in presentation: PlayerPresentationState) {
        window = frame
        publish(to: presentation)
    }

    /// A reopened window is where it was, so its geometry does not change.
    func windowAppeared(in presentation: PlayerPresentationState) {
        publish(to: presentation)
    }

    func columnMoved(to leading: CGFloat, in presentation: PlayerPresentationState) {
        // A window that opens reports the sidebar's width twice over for a
        // moment, and not always where the column ends up. No sidebar is as
        // wide as two narrow ones.
        guard leading < MacSidebar.widths.lowerBound * 2 else { return }
        columnLeading = leading
        // Reported while the split view lays out its columns, which would skip
        // a layout that starts meanwhile.
        Task { publish(to: presentation) }
    }

    private func publish(to presentation: PlayerPresentationState) {
        guard let window, let columnLeading, window.width > 0, window.height > 0 else { return }
        let leading = min(max(columnLeading, window.minX), window.maxX)
        let column = window.maxX - leading
        let width = PadPlayerBarLayout.width(inColumn: column, isSidebarDocked: true) * PadPlayerBarLayout.scale
        let layout = PlayerAccessoryLayout(
            frame: CGRect(
                x: leading + (column - width) / 2,
                y: window.maxY - Self.bottomMargin - Self.height,
                width: width, height: Self.height
            ),
            compactProgress: 0,
            style: .bar
        )
        guard presentation.accessory != layout else { return }
        // The geometry already moves with the window and the sidebar.
        var transaction = Transaction()
        transaction.disablesAnimations = true
        withTransaction(transaction) { presentation.accessory = layout }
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
