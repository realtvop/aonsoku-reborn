import AppKit
import SwiftUI

/// A SwiftUI page in an AppKit stack, on the app environment and theme
/// (`HostedRoot`). A hosting view draws no background: the page paints its
/// own.
final class MacHostedPage<Content: View>: NSHostingController<HostedRoot<Content>> {
    init(_ content: Content, context: AppContext) {
        super.init(rootView: HostedRoot(content: content, context: context))
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) is not supported")
    }
}
