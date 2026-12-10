import SwiftUI
import UIKit

/// A SwiftUI page in a UIKit stack, on the app environment and theme
/// (`HostedRoot`). Its background is clear: the page paints its own.
final class HostedPage<Content: View>: UIHostingController<HostedRoot<Content>> {
    init(_ content: Content, context: AppContext) {
        super.init(rootView: HostedRoot(content: content, context: context))
    }

    @available(*, unavailable)
    required init?(coder aDecoder: NSCoder) {
        fatalError("init(coder:) is not supported")
    }

    override func viewDidLoad() {
        super.viewDidLoad()
        view.backgroundColor = .clear
    }
}
