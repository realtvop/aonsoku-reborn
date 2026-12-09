import AonsokuKit
import Perception
import SwiftUI

/// A SwiftUI page for a UIKit or AppKit stack, until the page is rewritten:
/// `HostedPage` on iOS, `MacHostedPage` on the Mac.
func hostedPage<V: View>(_ view: V, context: AppContext) -> PlatformViewController {
    #if canImport(UIKit)
    HostedPage(view, context: context)
    #else
    MacHostedPage(view, context: context)
    #endif
}

/// The root of a hosted page: the app environment and, for the window's
/// style, the theme `ThemeRuntime` selects and its primary color as the
/// tint. The window sets the style (`ThemeRuntime.apply(to:)`), so unlike
/// `themeRoot()` it prefers no color scheme.
struct HostedRoot<Content: View>: View {
    let content: Content
    let context: AppContext

    @Environment(\.colorScheme) private var colorScheme

    var body: some View {
        #if os(macOS)
        // SwiftUI tracks `@Perceptible` stores itself from macOS 14.
        root
        #else
        WithPerceptionTracking { root }
        #endif
    }

    private var root: some View {
        let theme = ThemeContext(
            theme: ThemeRuntime.shared.selection.theme(dark: colorScheme == .dark)
        )
        return content
            .environment(\.themeContext, theme)
            .tint(theme.palette.primary)
            .appEnvironment(context.app, router: context.router)
    }
}
