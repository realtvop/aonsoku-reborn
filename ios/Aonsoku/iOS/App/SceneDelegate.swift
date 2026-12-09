import AonsokuKit
import UIKit

/// One app window: its root controller, its toasts and its activation.
final class SceneDelegate: UIResponder, UIWindowSceneDelegate {
    var window: UIWindow?
    private var toasts: ToastWindowController?

    func scene(
        _ scene: UIScene,
        willConnectTo session: UISceneSession,
        options connectionOptions: UIScene.ConnectionOptions
    ) {
        guard let scene = scene as? UIWindowScene else { return }
        let delegate = AppDelegate.shared
        let context = AppContext(app: delegate.app, router: delegate.router)
        let window = AppWindow(windowScene: scene)
        ThemeRuntime.shared.apply(to: window)
        window.rootViewController = RootViewController(context: context)
        self.window = window
        window.makeKeyAndVisible()
        toasts = ToastWindowController(scene: scene, context: context)
    }

    func sceneDidDisconnect(_ scene: UIScene) {
        toasts = nil
        window = nil
        AppDelegate.shared.sceneActivationDidChange()
    }

    func sceneWillEnterForeground(_ scene: UIScene) {
        activationDidChange()
    }

    func sceneDidBecomeActive(_ scene: UIScene) {
        activationDidChange()
    }

    func sceneWillResignActive(_ scene: UIScene) {
        activationDidChange(resigning: true)
    }

    func sceneDidEnterBackground(_ scene: UIScene) {
        activationDidChange()
    }

    private func activationDidChange(resigning: Bool = false) {
        (window?.rootViewController as? RootViewController)?.sceneActivationDidChange(resigning: resigning)
        AppDelegate.shared.sceneActivationDidChange()
    }
}

/// The app's window. A shake opens the native player debug panel.
final class AppWindow: UIWindow {
    override func motionEnded(_ motion: UIEvent.EventSubtype, with event: UIEvent?) {
        if motion == .motionShake {
            NotificationCenter.default.post(name: .openDebugPanel, object: nil)
        }
        super.motionEnded(motion, with: event)
    }
}
