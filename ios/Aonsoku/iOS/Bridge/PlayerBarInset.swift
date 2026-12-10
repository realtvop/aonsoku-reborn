import AonsokuKit
import Perception
import SwiftUI

extension View {
    /// Reserves bottom clearance for the floating iPad bar on each page of a
    /// shell stack while keeping backgrounds full-bleed (`safeAreaBar` on
    /// iOS 26, `safeAreaInset` before), so lists keep scrolling under it.
    func padPlayerBarInset() -> some View {
        modifier(PadPlayerBarInsetModifier())
    }
}

private struct PadPlayerBarInsetModifier: ViewModifier {
    @Environment(PadNavigationChromeState.self) private var padChrome: PadNavigationChromeState?
    @Environment(TabWindowState.self) private var windowState: TabWindowState?

    @ViewBuilder
    func body(content: Content) -> some View {
        WithPerceptionTracking {
            if padChrome?.isPadRegular == true {
                let padding = PlayerBarLayout.bottomPadding(hasBottomInset: windowState?.hasBottomInset ?? true)
                let height = PlayerBarLayout.reservedHeight(bottomPadding: padding)
                if #available(iOS 26, *) {
                    content.safeAreaBar(edge: .bottom, spacing: 0) {
                        spacer(height: height)
                    }
                } else {
                    content.safeAreaInset(edge: .bottom, spacing: 0) {
                        spacer(height: height)
                    }
                }
            } else {
                content
            }
        }
    }

    private func spacer(height: CGFloat) -> some View {
        Color.clear
            .frame(height: height)
            .allowsHitTesting(false)
            .accessibilityHidden(true)
    }
}
