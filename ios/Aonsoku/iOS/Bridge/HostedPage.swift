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

    /// The swipe back of a page the artwork zoom opened arrives here and
    /// pops the page (`DetailZoomTransitions.stackForSwipeBack(of:)`).
    override func dismiss(animated flag: Bool, completion: (() -> Void)? = nil) {
        if #available(iOS 18, *), let stack = DetailZoomTransitions.shared.stackForSwipeBack(of: self) {
            stack.popViewController(animated: flag)
            completion?()
        } else {
            super.dismiss(animated: flag, completion: completion)
        }
    }
}
