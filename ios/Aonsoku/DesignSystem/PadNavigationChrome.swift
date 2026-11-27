import Perception
import SwiftUI
import UIKit

@MainActor
@Perceptible
final class PadNavigationChromeState {
    var isPadRegular: Bool = false
    var isSidebarShown: Bool = false
    var windowStatusBarHeight: CGFloat = 0
    var isHomeChromeHidden: Bool = false
    var activePageTitle: String? = nil

    var isTopBarMode: Bool { isPadRegular && !isSidebarShown }
    var hidesPageTitleBar: Bool { isTopBarMode }
}

struct StatusBarBlurOverlay: View {
    let height: CGFloat

    var body: some View {
        if height > 0 {
            Rectangle()
                .fill(.ultraThinMaterial)
                .frame(height: height)
                .mask {
                    LinearGradient(
                        stops: [
                            .init(color: .black, location: 0),
                            .init(color: .black, location: max(height - 4, 0) / height),
                            .init(color: .clear, location: 1)
                        ],
                        startPoint: .top, endPoint: .bottom
                    )
                }
                // Align the fixed-height strip to the top of the expanded overlay.
                .frame(maxHeight: .infinity, alignment: .top)
                .ignoresSafeArea(edges: .top)
                .allowsHitTesting(false)
                .accessibilityHidden(true)
        }
    }
}

extension View {
    func padNavigationChromeHost(_ chrome: PadNavigationChromeState) -> some View {
        modifier(PadNavigationChromeHost(chrome: chrome))
    }

    func padTransparentNavigationChrome(suppressesTitle: Bool = false) -> some View {
        modifier(PadTransparentNavigationChrome(suppressesTitle: suppressesTitle))
    }
}

private struct PadNavigationChromeHost: ViewModifier {
    let chrome: PadNavigationChromeState
    @Environment(\.horizontalSizeClass) private var sizeClass

    func body(content: Content) -> some View {
        content
            .environment(chrome)
            .appOnChange(of: sizeClass, initial: true) { _, sizeClass in
                chrome.isPadRegular = UIDevice.current.userInterfaceIdiom == .pad && sizeClass == .regular
            }
            .onGeometryChange(for: CGFloat.self, of: { $0.safeAreaInsets.top }) {
                chrome.windowStatusBarHeight = $0
            }
            .overlay(alignment: .top) {
                WithPerceptionTracking {
                    if chrome.isPadRegular && chrome.windowStatusBarHeight > 0 {
                        StatusBarBlurOverlay(height: chrome.windowStatusBarHeight)
                    }
                }
            }
    }
}

private struct PadTransparentNavigationChrome: ViewModifier {
    let suppressesTitle: Bool
    @Environment(PadNavigationChromeState.self) private var chrome: PadNavigationChromeState?

    func body(content: Content) -> some View {
        WithPerceptionTracking {
            if chrome?.isPadRegular == true {
                let transparent = content
                    .appHideScrollEdgeEffects(for: .top)
                    .appHideNavigationBarBackground()
                if suppressesTitle {
                    transparent
                        .navigationBarTitleDisplayMode(.inline)
                        .appHideNavigationTitle()
                } else {
                    transparent
                }
            } else {
                content
            }
        }
    }
}
