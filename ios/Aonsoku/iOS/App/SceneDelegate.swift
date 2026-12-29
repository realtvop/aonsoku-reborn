import AonsokuKit
import OSLog
import UIKit

/// One app window: its root controller, its toasts and its activation.
final class SceneDelegate: UIResponder, UIWindowSceneDelegate {
    var window: UIWindow?
    private var toasts: ToastWindowController?
    private let handoffLogger = Logger(subsystem: "github.realtvop.aonsoku", category: "iOSHandoff")

    /// The full player covers the window: an iPhone may turn. Taken back, a
    /// turned iPhone's window returns upright.
    var allowsLandscape = false {
        didSet {
            guard allowsLandscape != oldValue else { return }
            var controller = window?.rootViewController
            while let current = controller {
                current.setNeedsUpdateOfSupportedInterfaceOrientations()
                controller = current.presentedViewController
            }
        }
    }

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
        if let userActivity = connectionOptions.userActivities.first {
            handoffLogger.info("scene willConnect activity type=\(userActivity.activityType, privacy: .public)")
            Task { @MainActor in
                let accepted = await delegate.app.appleHandoff.receive(userActivity, opensPlayer: true)
                self.handoffLogger.info("scene willConnect receive accepted=\(accepted, privacy: .public)")
            }
        }
    }

    func scene(_ scene: UIScene, willContinueUserActivityWithType userActivityType: String) {
        handoffLogger.info("scene willContinue type=\(userActivityType, privacy: .public)")
    }

    func scene(_ scene: UIScene, continue userActivity: NSUserActivity) {
        handoffLogger.info("scene continue type=\(userActivity.activityType, privacy: .public)")
        Task { @MainActor in
            let accepted = await AppDelegate.shared.app.appleHandoff.receive(userActivity, opensPlayer: true)
            self.handoffLogger.info("scene continue receive accepted=\(accepted, privacy: .public)")
        }
    }

    func scene(
        _ scene: UIScene,
        didFailToContinueUserActivityWithType userActivityType: String,
        error: Error
    ) {
        handoffLogger.error("scene didFail type=\(userActivityType, privacy: .public) error=\(String(describing: error), privacy: .public)")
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

/// The app's window. A shake opens the native player debug panel, and the
/// artwork zoom learns where links are tapped and sends the touches that
/// land on a page the Back button is zooming away to the page beneath.
final class AppWindow: UIWindow {
    override func hitTest(_ point: CGPoint, with event: UIEvent?) -> UIView? {
        let hit = super.hitTest(point, with: event)
        if #available(iOS 18, *) {
            return DetailZoomTransitions.shared.hit(hit, at: point, in: self, with: event)
        }
        return hit
    }

    override func sendEvent(_ event: UIEvent) {
        if #available(iOS 18, *), event.type == .touches, let touches = event.allTouches {
            for touch in touches where touch.phase == .began || touch.phase == .ended {
                NavigationSignposts.event(touch.phase == .began ? "Touch down" : "Touch up")
                DetailZoomTransitions.shared.noteTouch(at: touch.location(in: self), in: self)
            }
        }
        super.sendEvent(event)
    }

    override func motionEnded(_ motion: UIEvent.EventSubtype, with event: UIEvent?) {
        if motion == .motionShake,
           AppDelegate.shared.app?.settings.settings.shakeToOpenDebug == true {
            NotificationCenter.default.post(name: .openDebugPanel, object: nil)
        }
        super.motionEnded(motion, with: event)
    }
}
