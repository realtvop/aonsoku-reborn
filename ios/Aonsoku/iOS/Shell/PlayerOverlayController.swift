import AonsokuKit
import Perception
import SwiftUI
import UIKit

/// Phase 4: the SwiftUI Now Playing, hosted above the shell until it is
/// rewritten. It covers the window and draws the mini player or the iPad bar
/// where the shell's slots report them (`PlayerPresentationState.accessory`:
/// the `UITabAccessory` marker, the iPad bar slot of the stack on screen, or
/// the mini player's slot before iOS 26), and Now Playing over everything
/// once the router presents it. Touches reach it only there; elsewhere they
/// pass through to the shell.
final class PlayerOverlayController: UIViewController {
    private let environment: ShellEnvironment
    private var host: UIViewController?

    init(environment: ShellEnvironment) {
        self.environment = environment
        super.init(nibName: nil, bundle: nil)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    override func loadView() {
        let view = PassThroughView()
        view.environment = environment
        self.view = view
    }

    override func viewDidLoad() {
        super.viewDidLoad()
        view.backgroundColor = .clear
        let host = hostedPage(PlayerOverlayRoot(environment: environment), context: environment.context)
        addChild(host)
        host.view.frame = view.bounds
        host.view.autoresizingMask = [.flexibleWidth, .flexibleHeight]
        host.view.backgroundColor = .clear
        view.addSubview(host.view)
        host.didMove(toParent: self)
        self.host = host
    }

    /// Lets touches through to the shell outside the player.
    private final class PassThroughView: UIView {
        weak var environment: ShellEnvironment?

        override func hitTest(_ point: CGPoint, with event: UIEvent?) -> UIView? {
            guard let hit = super.hitTest(point, with: event), let environment else { return nil }
            let (isPresented, accessory) = peek {
                (environment.router.isNowPlayingPresented, environment.presentation.accessory)
            }
            if isPresented { return hit }
            guard let accessory, !accessory.isCovered else { return nil }
            // The mini player's glass is a little taller than its slot, and
            // grows while pressed.
            let reach = PlayerAccessoryPress.pressGrowth + 6
            let frame = convert(accessory.frame, from: nil).insetBy(dx: -reach, dy: -reach)
            return frame.contains(point) ? hit : nil
        }
    }
}

/// The player over a clear page as big as the window, on the shell's
/// environment, as `MainTabView` drew it over the tabs.
private struct PlayerOverlayRoot: View {
    let environment: ShellEnvironment

    var body: some View {
        Color.clear
            .ignoresSafeArea()
            .allowsHitTesting(false)
            .nowPlayingPresentation(environment.presentation)
            .environment(environment.presentation)
            .environment(environment.padChrome)
            .environment(environment.windowState)
    }
}
