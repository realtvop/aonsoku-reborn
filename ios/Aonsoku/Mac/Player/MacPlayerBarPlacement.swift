import SwiftUI

/// Where the floating player bar sits in the Mac window: centered in the
/// content column a little above the window's bottom edge, with the iPad's
/// widths. The presentation host draws the bar, its glass and cover.
///
/// Of the column only the leading edge is used. A split view reports it while
/// the sidebar slides, but the column's own width can lag behind the window's,
/// and the column ends where the window does.
@MainActor
final class MacPlayerBarPlacement {
    private static let bottomMargin: CGFloat = 16

    /// What a page keeps free under its content: the bar, the margin below it
    /// and the iPad's gap above it.
    static var pageRoom: CGFloat { PadPlayerBarLayout.reservedHeight(bottomPadding: bottomMargin) }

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
        // Between the two widths while the sidebar slides in or out.
        let docked = min((leading - window.minX) / MacSidebar.widths.lowerBound, 1)
        let wide = PadPlayerBarLayout.width(inColumn: column, isSidebarDocked: false)
        let beside = PadPlayerBarLayout.width(inColumn: column, isSidebarDocked: true)
        let width = wide + (beside - wide) * docked
        let layout = PlayerAccessoryLayout(
            frame: CGRect(
                x: leading + (column - width) / 2,
                y: window.maxY - Self.bottomMargin - PadPlayerBarLayout.height,
                width: width, height: PadPlayerBarLayout.height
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
    /// Keeps room for the floating player bar under a page, as the iPad's
    /// pages do.
    func padPlayerBarInset() -> some View {
        modifier(MacPlayerBarRoom())
    }
}

private struct MacPlayerBarRoom: ViewModifier {
    func body(content: Content) -> some View {
        if #available(macOS 26, *) {
            content.safeAreaBar(edge: .bottom, spacing: 0) { room }
        } else {
            content.safeAreaInset(edge: .bottom, spacing: 0) { room }
        }
    }

    private var room: some View {
        Color.clear
            .frame(height: MacPlayerBarPlacement.pageRoom)
            .frame(maxWidth: .infinity)
            .allowsHitTesting(false)
            .accessibilityHidden(true)
    }
}
