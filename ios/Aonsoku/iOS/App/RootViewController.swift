import AonsokuKit
import SwiftUI
import UIKit

/// The window's content: the theme's page while the session restores, then
/// sign-in or the signed-in shell, crossfading as the session changes. It
/// asks about the library on the device when a sign-in finds another one,
/// opens the player debug panel, and keeps the system volume view alive.
final class RootViewController: UIViewController {
    private let context: AppContext
    private var screen: Screen?
    private var content: UIViewController?
    private let volumeHost = UIView(frame: CGRect(x: 0, y: 0, width: 1, height: 1))
    private var wasSignedIn = false
    /// The request the account alert shows, kept while it dismisses.
    private weak var accountAlert: UIAlertController?
    private var accountAlertRequest: AccountSwitchRequest?
    private weak var debugPanel: UIViewController?
    /// Presents the account sheet, global sheets and alerts while signed in.
    private var presenter: GlobalPresenter?
    private var debugObserver: NSObjectProtocol?

    private enum Screen: Equatable {
        case restoring
        case login
        case main
    }

    init(context: AppContext) {
        self.context = context
        super.init(nibName: nil, bundle: nil)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    deinit {
        if let debugObserver { NotificationCenter.default.removeObserver(debugObserver) }
        MainActor.assumeIsolated {
            AppServices.shared.audio.setVolumeHUDEnabled(true)
        }
    }

    override func viewDidLoad() {
        super.viewDidLoad()
        view.backgroundColor = .theme(.page)

        // `AudioService` keeps its private `MPVolumeView` here, in a live
        // window: iOS only exposes output-volume writes through that view,
        // and its presence hides the system HUD while Now Playing shows
        // Aonsoku's own control.
        volumeHost.backgroundColor = .clear
        volumeHost.isUserInteractionEnabled = false
        volumeHost.accessibilityElementsHidden = true
        view.addSubview(volumeHost)
        AppServices.shared.audio.start(volumeHostView: volumeHost)
        observe { [weak self] in
            guard let self else { return }
            AppServices.shared.audio.setVolumeHUDEnabled(!context.router.isNowPlayingPresented)
        }

        observe { [weak self] in self?.followSession() }
        observe { [weak self] in self?.followAccountSwitch() }
        debugObserver = NotificationCenter.default.addObserver(
            forName: .openDebugPanel, object: nil, queue: .main
        ) { [weak self] _ in
            MainActor.assumeIsolated { self?.presentDebugPanel() }
        }
    }

    // MARK: Screens

    private func followSession() {
        let session = context.session
        let isSignedIn = session.isSignedIn
        if wasSignedIn, !isSignedIn {
            context.router.reset()
        }
        wasSignedIn = isSignedIn
        // A sign-in waiting for the user to decide about the library already
        // on this device keeps the sign-in screen, and its fields, up.
        let next: Screen = switch session.state {
        case .restoring: .restoring
        case .signedOut: .login
        case .signedIn: context.app.isAwaitingAccountDecision ? .login : .main
        }
        guard next != screen else { return }
        if screen == nil { return show(next) }
        // The new screen starts observers of its own: start them outside
        // this one, which would otherwise follow what they read too.
        DispatchQueue.main.async { [weak self] in self?.show(next) }
    }

    private func show(_ next: Screen) {
        guard next != screen else { return }
        let isFirst = screen == nil
        screen = next
        // The player leaves with the shell it was open over.
        if next != .main { (view.window?.windowScene?.delegate as? SceneDelegate)?.allowsLandscape = false }
        let controller = makeController(for: next)
        let previous = content
        content = controller
        addChild(controller)
        controller.view.frame = view.bounds
        controller.view.autoresizingMask = [.flexibleWidth, .flexibleHeight]
        view.insertSubview(controller.view, belowSubview: volumeHost)
        controller.didMove(toParent: self)
        setNeedsStatusBarAppearanceUpdate()
        presenter?.stop()
        presenter = next == .main ? GlobalPresenter(context: context, host: self) : nil
        guard let previous else { return }
        previous.willMove(toParent: nil)
        let finish = {
            previous.view.removeFromSuperview()
            previous.removeFromParent()
        }
        guard !isFirst else { return finish() }
        controller.view.alpha = 0
        Self.smooth {
            controller.view.alpha = 1
            previous.view.alpha = 0
        } completion: {
            finish()
        }
    }

    private func makeController(for screen: Screen) -> UIViewController {
        switch screen {
        case .restoring:
            let controller = UIViewController()
            controller.view.backgroundColor = .theme(.page)
            return controller
        case .login:
            return hostedPage(LoginView(), context: context)
        case .main:
            return MainShellController(context: context)
        }
    }

    /// SwiftUI's `.smooth`: a half-second spring without bounce.
    static func smooth(_ animations: @escaping () -> Void, completion: (() -> Void)? = nil) {
        if #available(iOS 17, *) {
            UIView.animate(springDuration: 0.5, bounce: 0, options: [.allowUserInteraction]) {
                animations()
            } completion: { _ in
                completion?()
            }
        } else {
            UIView.animate(
                withDuration: 0.5, delay: 0, usingSpringWithDamping: 1, initialSpringVelocity: 0,
                options: [.allowUserInteraction], animations: animations
            ) { _ in
                completion?()
            }
        }
    }

    override var childForStatusBarStyle: UIViewController? { content }
    override var childForStatusBarHidden: UIViewController? { content }
    override var childForHomeIndicatorAutoHidden: UIViewController? { content }

    /// The window became active, inactive or went to the background, or is
    /// about to stop being active (`resigning`).
    func sceneActivationDidChange(resigning: Bool) {
        guard let shell = content as? MainShellController else { return }
        let phase: ScenePhase = if resigning {
            .inactive
        } else {
            switch view.window?.windowScene?.activationState {
            case .foregroundActive: .active
            case .background: .background
            default: .inactive
            }
        }
        shell.sceneDidChange(to: phase)
    }

    // MARK: Presentations

    /// The controller new alerts and sheets present from: the topmost one
    /// still on screen.
    var topmostPresenter: UIViewController {
        var top: UIViewController = self
        while let presented = top.presentedViewController, !presented.isBeingDismissed {
            top = presented
        }
        return top
    }

    private func followAccountSwitch() {
        let pending = context.app.pendingAccountSwitch
        if let pending {
            accountAlertRequest = pending
            presentAccountAlert(for: pending)
        } else if let accountAlert, accountAlert.presentingViewController != nil {
            accountAlert.dismiss(animated: true)
        }
    }

    private func presentAccountAlert(for request: AccountSwitchRequest) {
        guard accountAlert == nil, isViewLoaded, view.window != nil else {
            if accountAlert == nil {
                // Not on screen yet: ask once the window shows this controller.
                DispatchQueue.main.async { [weak self] in
                    guard let self, let request = context.app.pendingAccountSwitch else { return }
                    presentAccountAlert(for: request)
                }
            }
            return
        }
        let t = context.t
        let alert = UIAlertController(
            title: accountAlertTitle(for: request), message: accountAlertMessage(for: request),
            preferredStyle: .alert
        )
        if request.canKeepLibrary {
            alert.addAction(UIAlertAction(title: t("native.accountSwitch.keep"), style: .default) { [weak self] _ in
                self?.decide { try self?.context.app.keepLibraryData() }
            })
        }
        alert.addAction(UIAlertAction(title: t("native.accountSwitch.erase"), style: .destructive) { [weak self] _ in
            self?.decide { try self?.context.app.confirmAccountSwitch() }
        })
        alert.addAction(UIAlertAction(title: t("generic.cancel"), style: .cancel) { [weak self] _ in
            self?.context.app.cancelAccountSwitch()
        })
        accountAlert = alert
        present(alert, from: topmostPresenter)
    }

    /// Presents once the presenter is done with any transition under way.
    private func present(_ controller: UIViewController, from presenter: UIViewController) {
        if let coordinator = presenter.transitionCoordinator {
            coordinator.animate(alongsideTransition: nil) { [weak self, weak controller] _ in
                guard let self, let controller, controller.presentingViewController == nil else { return }
                present(controller, from: topmostPresenter)
            }
            return
        }
        presenter.present(controller, animated: true)
    }

    private func accountAlertTitle(for request: AccountSwitchRequest) -> String {
        let t = context.t
        return switch request.reason {
        case .differentAccount: t("native.accountSwitch.different.title")
        case .differentServer: t("native.accountSwitch.server.title")
        case .unknownOwner: t("native.accountSwitch.unknown.title")
        }
    }

    private func accountAlertMessage(for request: AccountSwitchRequest) -> String {
        let t = context.t
        let user = request.username
        let server = Formatters.server(request.serverUrl)
        switch request.reason {
        case let .differentAccount(previousServer, previousUsername):
            return t("native.accountSwitch.different.message", [
                "user": user,
                "server": server,
                "previousUser": previousUsername,
                "previousServer": Formatters.server(previousServer),
            ])
        case let .differentServer(previousServer):
            return t("native.accountSwitch.server.message", [
                "user": user,
                "server": server,
                "previousServer": Formatters.server(previousServer),
            ])
        case .unknownOwner:
            return t("native.accountSwitch.unknown.message", [
                "user": user,
                "server": server,
            ])
        }
    }

    /// Runs the user's choice. When erasing or keeping fails, the request
    /// stays pending: the error shows above the alert, which comes back so
    /// the user can try again or cancel.
    private func decide(_ decision: () throws -> Void) {
        let app = context.app
        let toasts = context.toasts
        do {
            try decision()
            Task { [weak self] in
                do {
                    try await app.waitForAccountTransition()
                    toasts.success("toast.server.success")
                } catch {
                    self?.showDecisionError(error)
                }
            }
        } catch {
            showDecisionError(error)
        }
    }

    private func showDecisionError(_ error: Error) {
        context.toasts.show(error: error)
        Task { [weak self] in
            try? await Task.sleep(for: .seconds(1))
            guard let self, let request = context.app.pendingAccountSwitch,
                  context.app.isAwaitingAccountDecision else { return }
            presentAccountAlert(for: request)
        }
    }

    // MARK: Debug panel

    private func presentDebugPanel() {
        guard debugPanel?.presentingViewController == nil else { return }
        let app = context.app
        let panel = UINavigationController(rootViewController: DebugViewController(
            audioService: app.player.audio,
            player: app.player,
            session: app.session,
            localizer: app.localizer
        ))
        debugPanel = panel
        present(panel, from: topmostPresenter)
    }
}

private extension AccountSwitchRequest {
    /// Another user's library is never adopted, so keeping it is offered
    /// only when the library could be this account's.
    var canKeepLibrary: Bool {
        switch reason {
        case .differentAccount: false
        case .differentServer, .unknownOwner: true
        }
    }
}
